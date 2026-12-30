import CoreServices
import Foundation
import ToolKit

/// Keeps the index of a project's files up to date while nobody asks the language server, for programs that read that
/// index and start no server of their own. It is a language server without a client, told of each change on disk. One
/// process keeps a checkout; the next takes over when that one ends. What another program may rely on stands in the
/// record: `format`, `project`, `indexStorePath`, `keeper` and `owed` (docs/swift-language-server.md).
public final class Keeper: @unchecked Sendable {
    /// Raised when one of those keys comes to mean something else.
    static let format = 1

    private let app: AppFiles, settings: Settings, argv: [String], program: String, rest: TimeInterval, run: Runner, log: @Sendable (String) -> Void
    private let state = NSCondition()
    // Guarded by `state`.
    private var changed = false, keeps = false, stopped = false

    /// Nil where there is nothing to keep: no project, app files not switched on, or changes not watched. After `rest`
    /// seconds without a change the server is ended, and started again at the next one.
    public init?(_ directory: String, settings: Settings, server: [String] = ["/usr/bin/xcrun", "sourcekit-lsp"], program: String = buildServerProgram, rest: TimeInterval = 300,
                 run: @escaping Runner = SystemCommand.run, log: @escaping @Sendable (String) -> Void) {
        guard settings.watch, let app = AppFiles(roots: [real(directory)], settings: settings) else { return nil }
        (self.app, self.settings, argv, self.program, self.rest, self.run, self.log) = (app, settings, server, program, rest, run, log)
    }

    public func start() { Thread.detachNewThread { [self] in keep() } }

    /// Ends the server, and gives the checkout to the next. A server that does not end is stopped.
    public func stop() {
        state.withLock {
            stopped = true
            state.broadcast()
            while keeps, state.wait(until: Date().addingTimeInterval(10)) {}
        }
    }

    private func keep() {
        do { try app.prepare(program: program) } catch { return log("\(error), so nobody keeps the index") }
        let lock = open(app.folder + "/keeper", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { return log("cannot open \(app.folder)/keeper: \(String(cString: strerror(errno))), so nobody keeps the index") }
        defer { close(lock) } // which lets the next one in
        while flock(lock, LOCK_EX) != 0 { guard errno == EINTR else { return log("cannot lock \(app.folder)/keeper: \(String(cString: strerror(errno)))") } }
        guard state.withLock({ keeps = !stopped; return keeps }) else { return }
        defer { state.withLock { keeps = false; state.broadcast() } }

        Record.update(app) { [app] record in
            record["format"] = Self.format
            record["project"] = app.project
            record["indexStorePath"] = app.store
            record["keeper"] = ["pid": Int(getpid()), "since": processStart(getpid()) ?? 0] as [String: Any]
            record["owed"] = nil // of one that did not end by itself
        }
        defer { Record.update(app) { $0["keeper"] = nil; $0["owed"] = nil } }
        while !state.withLock({ stopped }) {
            do { try serve() } catch { log("\(error), so the index is not kept until the next change") }
        }
    }

    /// Runs one language server until nothing has changed for a while, and waits for the next change.
    private func serve() throws {
        let asked = frame(["method": "initialize", "params": ["workspaceFolders": [["uri": address(of: app.root), "name": ""]], "capabilities": [String: Any]()] as [String: Any]])
        let opening = Opening(asked, settings: settings, program: program, run: run)
        opening.faults.forEach(log)
        // Both before the server reads any file, so that no change is missed between the two.
        let events = Events(opening.watched, also: app.projectFiles) { [self] in state.withLock { changed = true; state.broadcast() } }
        let stale = Stale(app), watch = Watch(opening.watched, also: app.projectFiles, stale: stale)
        defer { withExtendedLifetime(events) { wait(until: .distantFuture) } } // the last of all: the server has ended by then

        let server = try Server(argv, state: NSCondition(), pass: { _ in })
        defer {
            server.ask("shutdown", [:], patience: 2)
            server.send(frame(["jsonrpc": "2.0", "method": "exit"]))
            server.closeInput()
            server.end(within: 5)
        }
        server.clear(nil, hearing: stale)
        guard server.ask("initialize", message(in: opening.frame)["params"] as? [String: Any] ?? [:], patience: 60) != nil else { throw Refusal("the language server did not start") }
        server.send(frame(["jsonrpc": "2.0", "method": "initialized", "params": [String: Any]()]))

        var last = Date()
        while !state.withLock({ stopped }) {
            state.withLock { changed = false }
            let told = watch.tell(server) { [app] files in
                Record.update(app) { $0["owed"] = ($0["owed"] as? [String: Double] ?? [:]).merging(files) { $1 } }
            }
            if told { last = Date() }
            guard server.isIdle() else {
                if server.hasEnded { throw Refusal("the language server ended") }
                continue
            }
            // Once more after each change: only now is it known which files have to be read again for it.
            if told { continue }
            if Record.read(app)["owed"] != nil { Record.update(app) { $0["owed"] = nil } }
            guard case let end = last.addingTimeInterval(rest), Date() < end else { return }
            // Another session's readings are no change on disk, so a look is due now and then.
            wait(until: min(end, Date().addingTimeInterval(10)))
        }
    }

    private func wait(until end: Date) {
        state.withLock { while !changed, !stopped, state.wait(until: end) {} }
    }
}

/// When a process began, in seconds since 1970, as the kernel has it: a number that is used again is then not taken for the
/// process that had it before.
func processStart(_ pid: pid_t) -> Double? {
    var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
    let start = info.kp_proc.p_starttime
    return Double(start.tv_sec) + Double(start.tv_usec) / 1e6
}

/// Calls `heard` when a file that `Watch` looks at may have changed below one of the folders.
private final class Events {
    private final class Ear {
        let folders: [String], others: Set<String>, heard: () -> Void
        init(_ folders: [String], _ others: Set<String>, _ heard: @escaping () -> Void) { (self.folders, self.others, self.heard) = (folders, others, heard) }

        func hear(_ paths: [String], _ flags: UnsafePointer<FSEventStreamEventFlags>) {
            // Of a folder that is moved, only the folder is told. A lost event is told as one of a folder, too.
            let whole = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagMustScanSubDirs)
            let due = paths.enumerated().contains { number, path in
                if others.contains(path) { return true }
                guard flags[number] & whole != 0 || path.hasSuffix(".swift") || path.hasSuffix(".xcconfig") else { return false }
                return folders.contains { $0 == path || path.hasPrefix($0 + "/") && !path.dropFirst($0.count + 1).split(separator: "/").contains(where: isLeftOut) }
            }
            if due { heard() }
        }
    }
    private var stream: FSEventStreamRef?

    init(_ folders: [String], also others: [String], _ heard: @escaping () -> Void) {
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passRetained(Ear(folders, Set(others), heard)).toOpaque(), retain: nil,
                                           release: { Unmanaged<Ear>.fromOpaque($0!).release() }, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, _, paths, flags, _ in
            Unmanaged<Ear>.fromOpaque(info!).takeUnretainedValue().hear(unsafeBitCast(paths, to: NSArray.self) as? [String] ?? [], flags)
        }, &context, folders as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.05,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "ios-lsp.events"))
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

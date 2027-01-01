import CoreServices
import Foundation
import ToolKit

/// Keeps the index of a project's files up to date while nobody asks the language server, for programs that read that
/// index and start no server of their own. It is a language server without a client, told of each change on disk. One
/// process keeps a checkout; the next takes over when that one ends. What another program may rely on stands in the
/// record: `format`, `project`, `indexStorePath`, `keeper` and `owed` (docs/design/swift-language-server.md).
public final class Keeper: @unchecked Sendable {
    /// Raised when one of those keys comes to mean something else.
    static let format = 1

    private let app: AppFiles, argv: [String], program: String, rest: TimeInterval, run: Runner?, log: @Sendable (String) -> Void
    private let state = NSCondition()
    // Guarded by `state`. `changed`: a file that is watched may have. `moved`: a folder came, went or was renamed, and nothing is said of its files.
    private var changed = false, moved = false, keeps = false, stopped = false
    // Of the keeper's own thread. `quiet`: until then no look is taken for a folder's sake alone.
    private var events: Events?, quiet = Date.distantPast, pause: TimeInterval = 0

    /// Nil where there is nothing to keep: no project, app files not switched on, or changes not watched. After `rest`
    /// seconds without a change the server is ended, and started again at the next one. `run` stands in for Apple's commands in a test.
    public init?(_ directory: String, settings: Settings, server: [String] = ["/usr/bin/xcrun", "sourcekit-lsp"], program: String = buildServerProgram, rest: TimeInterval = 300,
                 run: Runner? = nil, log: @escaping @Sendable (String) -> Void) {
        guard settings.watch, let app = AppFiles(roots: [real(directory)], settings: settings) else { return nil }
        (self.app, argv, self.program, self.rest, self.run, self.log) = (app, server, program, rest, run, log)
    }

    public func start() { Thread.detachNewThread { [self] in keep() } }

    /// Ends the server or what else is running, and gives the checkout to the next. A server that does not end is stopped.
    public func stop() {
        state.withLock {
            stopped = true
            state.broadcast()
            while keeps, state.wait(until: Date().addingTimeInterval(10)) {}
        }
    }
    private var isStopped: Bool { state.withLock { stopped } }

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
            record["owed"] = nil // of one that did not end by itself
        }
        claim(true)
        defer { events = nil; Record.update(app) { $0["keeper"] = nil; $0["owed"] = nil } }
        while !isStopped {
            let before = stamp(of: app.projectFiles)
            do { try serve() } catch {
                guard !isStopped else { return }
                claim(false)
                // By itself, for a file may wait to be read; and ever later, for it may go on like this.
                pause = min(max(1, pause * 2), 300)
                log("\(error), so nobody keeps the index now. Tried again in \(Int(pause)) s, and once the project changes")
                let end = Date().addingTimeInterval(pause)
                while !isStopped, Date() < end, stamp(of: app.projectFiles) == before { wait(until: end); listen() }
            }
        }
    }

    /// Whether other programs may count on this one.
    private func claim(_ keeps: Bool) {
        Record.update(app) { $0["keeper"] = keeps ? ["pid": Int(getpid()), "since": processStart(getpid()) ?? 0] as [String: Any] : nil }
    }

    /// Runs one language server until nothing has changed for a while, and waits for the next change.
    private func serve() throws {
        listen(to: events == nil ? [app.root] : nil)
        try there()
        try app.prepare(program: program)
        // The server is named no package, not even one that the project does not use: it would keep that one's index in the package's own folder.
        let folders = try app.watched(with: app.localPackages(asking: true, run: run ?? { [self] in try SystemCommand.run($0, timeout: $1) { self.isStopped } }))
        // Before the server reads any file, so that no change is missed between the two.
        listen(to: folders)
        let stale = Stale(app), watch = Watch(folders, also: app.projectFiles, stale: stale)
        try serve(watch, stale)
        // A folder of what a build makes may come and go all the time: only a file that changed is worth a server.
        repeat { wait(until: .distantFuture); listen() } while !isStopped && !looks(watch) { !$0.look().isEmpty }
    }

    private func serve(_ watch: Watch, _ stale: Stale) throws {
        let server = try Server(argv, state: NSCondition(), pass: { _ in })
        defer {
            server.ask("shutdown", [:], patience: 2)
            server.send(frame(["jsonrpc": "2.0", "method": "exit"]))
            server.closeInput()
            server.end(within: 5)
        }
        server.clear(nil, hearing: stale)
        let first: [String: Any] = ["workspaceFolders": [["uri": address(of: app.workspace), "name": "ios-lsp"]], "capabilities": [String: Any]()]
        guard server.ask("initialize", first, patience: 60) != nil else { throw Refusal("the language server did not start") }
        server.send(frame(["jsonrpc": "2.0", "method": "initialized", "params": [String: Any]()]))
        claim(true)

        var last = Date()
        while !isStopped {
            try there()
            listen()
            let told = looks(watch) { watch in
                watch.tell(server) { [app] files in Record.update(app) { $0["owed"] = ($0["owed"] as? [String: Double] ?? [:]).merging(files) { $1 } } }
            }
            if told { last = Date() }
            guard server.isIdle() else {
                if server.hasEnded { throw Refusal("the language server ended") }
                continue
            }
            // Once more after each change, and after a reading that ended only now: which files have to be read again is not known before.
            if told || watch.isDue { continue }
            pause = 0
            if Record.read(app)["owed"] != nil { Record.update(app) { $0["owed"] = nil } }
            guard case let end = last.addingTimeInterval(rest), Date() < end else { return }
            // Another session's readings are no change on disk, so a look is due now and then.
            wait(until: min(end, Date().addingTimeInterval(10)))
        }
    }

    private func there() throws {
        guard FileManager.default.fileExists(atPath: app.project) else { throw Refusal("\(app.project) is not there") }
    }

    // MARK: Waiting for a change

    /// From now on a change is a new one. With `folders` they are listened to from here on; the old ears go only once the new ones are there.
    private func listen(to folders: [String]? = nil) {
        if let folders {
            events = Events(folders, also: app.projectFiles) { [self] file in
                state.withLock { if file { changed = true } else { moved = true }; state.broadcast() }
            }
        }
        state.withLock { (changed, moved) = (false, false) }
    }

    private func looks<T>(_ watch: Watch, _ look: (Watch) -> T) -> T {
        defer { quiet = Date().addingTimeInterval(watch.interval) }
        return look(watch)
    }

    private func wait(until end: Date) {
        state.withLock { while !changed, !stopped, state.wait(until: moved ? min(end, quiet) : end) {} }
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

/// Calls `heard` when something that `Watch` looks at may have changed below one of the folders: with true for a file, with false for a folder,
/// of whose files nothing is said.
private final class Events {
    private final class Ear {
        let folders: [String], others: Set<String>, heard: (Bool) -> Void
        init(_ folders: [String], _ others: Set<String>, _ heard: @escaping (Bool) -> Void) { (self.folders, self.others, self.heard) = (folders, others, heard) }

        func hear(_ paths: [String], _ flags: UnsafePointer<FSEventStreamEventFlags>) {
            // Of a folder that is moved, only the folder is told. A lost event is told as one of a folder, too.
            let whole = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagMustScanSubDirs)
            var folder = false
            for (number, path) in paths.enumerated() {
                let isFile = flags[number] & whole == 0
                if others.contains(path) { return heard(true) }
                guard !isFile || path.hasSuffix(".swift") || path.hasSuffix(".xcconfig"),
                      folders.contains(where: { $0 == path || path.hasPrefix($0 + "/") && !path.dropFirst($0.count + 1).split(separator: "/").contains(where: isLeftOut) }) else { continue }
                if isFile { return heard(true) }
                folder = true
            }
            if folder { heard(false) }
        }
    }
    private var stream: FSEventStreamRef?

    init(_ folders: [String], also others: [String], _ heard: @escaping (Bool) -> Void) {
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

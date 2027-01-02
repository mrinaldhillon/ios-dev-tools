import CoreServices
public import Foundation
public import ToolKit

/// Keeps the index of a project's files up to date while nobody asks the language server, for programs that read that
/// index and start no server of their own. It is a language server without a client, told of each change on disk. One
/// process keeps a checkout; the next takes over when that one ends. What another program may rely on stands in the
/// record (`KeptRecord`).
public final class Keeper: @unchecked Sendable {
    private let app: AppFiles, argv: [String], program: String, rest: TimeInterval, run: Runner?, log: @Sendable (String) -> Void
    /// What it keeps, for this process's own tools.
    public let here = KeptHere()
    private let state = NSCondition()
    // Guarded by `state`. `changed`: a file that is watched may have. `moved`: a folder came, went or was renamed, and nothing is said of its files.
    private var changed = false, moved = false, keeps = false, stopped = false
    // Guarded too: whether a server runs, and the files that it is asked about for `issues`.
    private var serves = false, questions: [Question] = []
    // Of the keeper's own thread. `quiet`: until then no look is taken for a folder's sake alone.
    private var events: Events?, quiet = Date.distantPast, pause: TimeInterval = 0, kept: KeptRecord

    /// Nil where there is nothing to keep: no project, app files not switched on, or changes not watched. After `rest`
    /// seconds without a change the server is ended, and started again at the next one. `run` stands in for Apple's commands in a test.
    public init?(_ directory: String, settings: Settings, server: [String] = ["/usr/bin/xcrun", "sourcekit-lsp"], program: String = buildServerProgram, rest: TimeInterval = 300,
                 run: Runner? = nil, log: @escaping @Sendable (String) -> Void) {
        guard settings.watch, let app = AppFiles(roots: [real(directory)], settings: settings) else { return nil }
        (self.app, argv, self.program, self.rest, self.run, self.log) = (app, server, program, rest, run, log)
        kept = KeptRecord(project: app.project, indexStorePath: app.store)
    }

    /// Whether a session in this folder keeps an index, or leaves it to another that does already.
    public static func keeps(_ directory: String, settings: Settings) -> Bool { settings.watch && AppFiles(roots: [real(directory)], settings: settings) != nil }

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

    /// A file whose issues another thread waits for.
    private final class Question {
        let file: Asked, place: Place, patience: TimeInterval
        /// Nil until it is answered; then nil inside where the server ended before.
        var answer: Result<String?, any Error>?
        init(_ file: Asked, _ place: Place, _ patience: TimeInterval) { (self.file, self.place, self.patience) = (file, place, patience) }
    }

    /// The compiler's issues in one file, from the server that keeps the index, once that has read what changed. Nil where it
    /// does not run, or keeps another project: then a server has to be started for the question.
    func issues(of file: Asked, in place: Place, of app: AppFiles, patience: TimeInterval) throws -> String? {
        let question = Question(file, place, patience), end = Date().addingTimeInterval(patience)
        return try state.withLock {
            guard app == self.app, serves, !stopped else { return nil }
            questions.append(question)
            state.broadcast()
            while question.answer == nil {
                let waits = questions.contains { $0 === question }, isCancelled = Call.isCancelled()
                if isCancelled || waits && Date() >= end {
                    questions.removeAll { $0 === question }
                    throw Refusal(isCancelled ? "the question was taken back" : "the index was not ready after \(Int(patience)) seconds in \(place.name). Ask again")
                }
                state.wait(until: Date().addingTimeInterval(0.2))
            }
            return try question.answer?.get()
        }
    }

    /// Answers the next question, on the keeper's own thread: so the server hears of changes between two files, and nothing else
    /// speaks to it meanwhile. False when there is none.
    private func answerNext(from server: Server) -> Bool {
        guard let question = state.withLock({ questions.isEmpty ? nil : questions.removeFirst() }) else { return false }
        let answer = Result<String?, any Error> {
            try server.working(unless: { [self] in isStopped }) { try server.issues(of: question.file, in: question.place, patience: question.patience) }
        }
        state.withLock {
            // A server that ended says nothing of the file.
            question.answer = server.hasEnded ? .success(nil) : answer
            state.broadcast()
        }
        return true
    }

    private func keep() {
        do { try app.prepare(program: program) } catch { return log("\(error), so nobody keeps the index") }
        let lock = open(app.folder + "/keeper", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { return log("cannot open \(app.folder)/keeper: \(String(cString: strerror(errno))), so nobody keeps the index") }
        defer { close(lock) } // which lets the next one in
        while flock(lock, LOCK_EX) != 0 { guard errno == EINTR else { return log("cannot lock \(app.folder)/keeper: \(String(cString: strerror(errno)))") } }
        guard state.withLock({ keeps = !stopped; return keeps }) else { return }
        defer { state.withLock { keeps = false; state.broadcast() } }

        // What a keeper that did not end by itself left behind goes.
        record { ($0.keeper, $0.owed) = (.thisProcess, [:]) }
        defer { events = nil; record { ($0.keeper, $0.owed) = (nil, [:]) }; here.tell(nil) }
        while !isStopped {
            let before = stamp(of: app.projectFiles)
            do { try serve() } catch {
                guard !isStopped else { return }
                record { $0.keeper = nil }
                // By itself, for a file may wait to be read; and ever later, for it may go on like this.
                pause = min(max(1, pause * 2), 300)
                log("\(error), so nobody keeps the index now. Tried again in \(Int(pause)) s, and once the project changes")
                let end = Date().addingTimeInterval(pause)
                while !isStopped, Date() < end, stamp(of: app.projectFiles) == before { wait(until: end); listen() }
            }
        }
    }

    /// Changes what may be relied on of the index: for other processes in `state.json`, and for this one.
    private func record(_ change: (inout KeptRecord) -> Void) {
        change(&kept)
        here.tell(kept)
        Record.update(app) { kept.write(into: &$0) }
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
        guard server.ask("initialize", opening([app.workspace]), patience: 60) != nil else { throw Refusal("the language server did not start") }
        server.send(frame(["jsonrpc": "2.0", "method": "initialized", "params": [String: Any]()]))
        record { $0.keeper = .thisProcess }
        state.withLock { serves = true }
        defer {
            state.withLock {
                serves = false
                for question in questions { question.answer = .success(nil) }
                questions = []
                state.broadcast()
            }
        }

        var last = Date()
        while !isStopped {
            try there()
            listen()
            let told = looks(watch) { watch in
                watch.tell(server) { files in record { $0.owed.merge(files) { $1 } } }
            }
            if told { last = Date() }
            guard server.isIdle() else {
                if server.hasEnded { throw Refusal("the language server ended") }
                continue
            }
            // Once more after each change, and after a reading that ended only now: which files have to be read again is not known before.
            if told || watch.isDue { continue }
            pause = 0
            if !kept.owed.isEmpty { record { $0.owed = [:] } }
            if answerNext(from: server) { continue }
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
        state.withLock { while !changed, !stopped, questions.isEmpty, state.wait(until: moved ? min(end, quiet) : end) {} }
    }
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
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "xcsym.events"))
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

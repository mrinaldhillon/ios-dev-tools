import CoreServices
public import Foundation
public import ToolKit

/// Keeps the index up to date of the Xcode project in a session's folder or, where there is none, of the folder's Swift packages, while nobody
/// asks the language server, for programs that read that index and start no server of their own. It is a language server without a client,
/// told of each change on disk. One process keeps a project or a package; the next takes over when that one ends. What another program may
/// rely on stands in the records (`KeptRecord`), one for the project or for each package.
///
/// A project is kept from the start, and so is a package whose index is there already. The first index of a package, which can take minutes
/// and gigabytes for its dependencies, is made once somebody asks (`KeptHere.ask`).
public final class Keeper: @unchecked Sendable {
    /// What a server runs on: the folders it was named, and what it builds packages for when that is not this Mac.
    private struct Served { let folders: [String], target: [String: String]? }

    /// `app`: nil for packages.
    private let root: String, app: AppFiles?, platform: Platform, settings: Settings
    private let argv: [String], program: String, rest: TimeInterval, given: Runner?, log: @Sendable (String) -> Void
    /// What it keeps, for this process's own tools.
    public let here = KeptHere()
    private let state = NSCondition()
    // Guarded by `state`. `changed`: a file that is watched may have. `moved`: a folder came, went or was renamed, and nothing is said of its files.
    private var changed = false, moved = false, keeps = false, stopped = false
    // Guarded too: what a server runs on now, and the files that it is asked about for `get_diagnostics`.
    private var served: Served?, questions: [Question] = []
    // Guarded too: the packages that are this process's to keep, each with the open file whose lock says so; those it waits for, which another
    // process keeps; and whether one came or was asked about.
    private var held: [String: Int32] = [:], awaited: Set<String> = [], grown = false
    // Of the keeper's own thread. `quiet`: until then no look is taken for a folder's sake alone.
    private var events: Events?, quiet = Date.distantPast, pause: TimeInterval = 0
    /// What is told of each index, by the file it is told in, and why a package has none.
    private var kept: [String: KeptRecord] = [:], fault: String?
    /// The files that say what the project or the packages are: when one changes, what failed is tried again.
    private var manifests: [String]
    /// The packages whose dependencies were resolved, each with its manifests' stamp then.
    private var resolved: [String: String] = [:]
    /// The session's packages and what they are built for, and the folders asked about that `take` has seen.
    private var listed: [String] = [], target: [String: String]?, asked: Set<String> = []

    /// Nil where changes are not watched. After `rest` seconds without a change the server is ended, and started again at the next one.
    /// `run` stands in for Apple's commands in a test.
    public init?(_ directory: String, settings: Settings, server: [String] = ["/usr/bin/xcrun", "sourcekit-lsp"], program: String = buildServerProgram, rest: TimeInterval = 300,
                 run: Runner? = nil, log: @escaping @Sendable (String) -> Void) {
        guard settings.watch else { return nil }
        (root, self.settings, argv, self.program, self.rest, given, self.log) = (real(directory), settings, server, program, rest, run, log)
        app = AppFiles(roots: [root], settings: settings)
        platform = app?.platform ?? usualPlatform(of: root, settings)
        manifests = app?.projectFiles ?? []
        if let app { kept[app.state] = KeptRecord(project: app.project, indexStorePath: app.store) }
    }

    /// Whether a session in this folder keeps an index, of packages once they are asked about, or leaves it to another that does already.
    public static func keeps(_ directory: String, settings: Settings) -> Bool {
        settings.watch && (AppFiles(roots: [real(directory)], settings: settings) != nil || !sessionPackages(in: directory, settings: settings).isEmpty)
    }

    public func start() {
        // Before the first question can come.
        if app == nil { here.begin(in: root) { [weak self] in self?.state.withLock { self?.grow() } } }
        Thread.detachNewThread { [self] in keep() }
    }

    /// Ends the server or what else is running, and gives the folder to the next. A server that does not end is stopped.
    public func stop() {
        state.withLock {
            stopped = true
            state.broadcast()
            while keeps, state.wait(until: Date().addingTimeInterval(10)) {}
        }
    }
    private var isStopped: Bool { state.withLock { stopped } }
    private var run: Runner { given ?? { [self] in try SystemCommand.run($0, timeout: $1) { self.isStopped } } }

    /// A file whose issues another thread waits for.
    private final class Question {
        let file: Asked, place: Place, patience: TimeInterval
        /// Nil until it is answered; then nil inside where the server ended before.
        var answer: Result<String?, any Error>?
        init(_ file: Asked, _ place: Place, _ patience: TimeInterval) { (self.file, self.place, self.patience) = (file, place, patience) }
    }

    /// The compiler's issues in one file, from the server that keeps the index, once that has read what changed. Nil where it
    /// does not run, or not on this folder for this platform: then a server has to be started for the question.
    func diagnostics(of file: Asked, in place: Place, patience: TimeInterval) throws -> String? {
        let question = Question(file, place, patience), end = Date().addingTimeInterval(patience)
        return try state.withLock {
            guard let served, served.folders.contains(place.folder), served.target == place.target, !stopped else { return nil }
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
            try server.working(unless: { [self] in isStopped }) { try server.diagnostics(of: question.file, in: question.place, patience: question.patience) }
        }
        state.withLock {
            // A server that ended says nothing of the file.
            question.answer = server.hasEnded ? .success(nil) : answer
            state.broadcast()
        }
        return true
    }

    private func keep() {
        defer { here.end() }
        if let app {
            do {
                try app.prepare(program: program)
                guard let lock = try lock(app.folder, waits: true) else { return }
                state.withLock { held[app.project] = lock }
            } catch { return log("\(error), so nobody keeps the index") }
        } else if sessionPackages(in: root, settings: settings, run: run).isEmpty {
            return // No project and no package: nothing to keep, and nothing of it is written anywhere.
        }
        defer {
            state.withLock {
                for lock in held.values { close(lock) } // which lets the next one in
                (held, keeps) = ([:], false)
                state.broadcast()
            }
        }
        guard state.withLock({ keeps = !stopped; return keeps }) else { return }

        // What a keeper that did not end by itself left behind goes.
        record { ($0.keeper, $0.owed) = (.thisProcess, [:]) }
        defer { events = nil; record { ($0.keeper, $0.owed) = (nil, [:]) }; here.tell([]) }
        while !isStopped {
            var before = stamp(of: manifests)
            do { try serve { before = stamp(of: manifests) } } catch {
                guard !isStopped else { return }
                if app == nil { fault = "\(error)" }
                record { $0.keeper = nil }
                here.settle(here.asked)
                // By itself, for a file may wait to be read; and ever later, for it may go on like this.
                pause = min(max(1, pause * 2), 300)
                log("\(error), so nobody keeps the index now. Tried again in \(Int(pause)) s, and once the project changes")
                let end = Date().addingTimeInterval(pause)
                while !isStopped, Date() < end, stamp(of: manifests) == before, !state.withLock({ grown }) { wait(until: end); listen() }
            }
        }
    }

    /// Takes the lock of this program's own folder for a project or a package, whose holder keeps it. Where another process has it, `waits` for that
    /// one to end, else gives nil.
    private func lock(_ folder: String, waits: Bool) throws -> Int32? {
        try makeFolder(folder)
        let lock = open(folder + "/keeper", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw Refusal("cannot open \(folder)/keeper: \(String(cString: strerror(errno)))") }
        while flock(lock, waits ? LOCK_EX : LOCK_EX | LOCK_NB) != 0 {
            let why = errno
            if why == EINTR { continue }
            close(lock)
            guard why == EWOULDBLOCK else { throw Refusal("cannot lock \(folder)/keeper: \(String(cString: strerror(why)))") }
            return nil
        }
        return lock
    }

    /// Changes what may be relied on of each index: for other processes in its `state.json`, and for this one. A package that another
    /// process keeps too, from a folder above or below, stays that one's to tell of while it lives.
    private func record(_ change: (inout KeptRecord) -> Void) {
        for file in kept.keys { change(&kept[file]!) }
        here.tell(kept.values.sorted { $0.project < $1.project }, fault: fault)
        for (file, mine) in kept {
            Record.update(file) { record in
                if let other = KeptRecord(record)?.keeper, other != .thisProcess, other.lives { return }
                mine.write(into: &record)
            }
        }
    }

    /// The files of a package stand in its own record.
    private func owe(_ files: [String: Double]) {
        record { record in
            let folder = (record.project as NSString).deletingLastPathComponent + "/"
            record.owed.merge(app == nil ? files.filter { $0.key.hasPrefix(folder) } : files) { $1 }
        }
    }

    /// Runs one language server until nothing has changed for a while, and waits for the next change. `begun`: it is known what there is to serve.
    private func serve(_ begun: () -> Void) throws {
        try there()
        let served: Served, folders: [String], stale: Stale?
        if let app {
            listen(to: events == nil ? [root] : nil)
            try app.prepare(program: program)
            // The server is named no package, not even one that the project does not use: it would keep that one's index in the package's own folder.
            (served, folders, stale) = (Served(folders: [app.workspace], target: nil), try app.watched(with: app.localPackages(asking: true, run: run)), Stale(app))
            begun()
            // Before the server reads any file, so that no change is missed between the two.
            listen(to: folders)
        } else {
            (listed, target) = (sessionPackages(in: root, settings: settings, run: run), LanguageServerKit.target(for: platform, run: run))
            try take()
            let packages = kept(of: listed)
            manifests = packages.flatMap(manifests(of:))
            begun()
            guard !packages.isEmpty else {
                // Nothing is asked about, or another session keeps it.
                here.settle(asked)
                return wait(until: .distantFuture)
            }
            // A package inside another is watched with that one.
            (folders, stale) = (packages.filter { one in !packages.contains { one.hasPrefix($0 + "/") } }, nil)
            listen(to: folders)
            served = Served(folders: try ready(packages), target: target)
        }
        let watch = Watch(folders, also: manifests, stale: stale)
        guard try serve(served, watch, stale) else { return }
        // A folder of what a build makes may come and go all the time: only a file that changed is worth a server.
        repeat {
            wait(until: .distantFuture)
            listen()
            if try hasMore() { return }
            here.settle(asked)
        } while !isStopped && !looks(watch) { !$0.look().isEmpty }
    }

    /// Serves until it rests, or until there is another package to serve: then false.
    private func serve(_ what: Served, _ watch: Watch, _ stale: Stale?) throws -> Bool {
        let server = try Server(argv, settings: settings, state: NSCondition(), pass: { _ in })
        defer {
            server.ask("shutdown", [:], patience: 2)
            server.send(frame(["jsonrpc": "2.0", "method": "exit"]))
            server.closeInput()
            server.end(within: 5)
        }
        server.clear(nil, hearing: stale)
        guard server.ask("initialize", opening(what.folders, target: what.target), patience: 60) != nil else { throw Refusal("the language server did not start") }
        server.send(frame(["jsonrpc": "2.0", "method": "initialized", "params": [String: Any]()]))
        record { $0.keeper = .thisProcess }
        state.withLock { served = what }
        defer {
            state.withLock {
                served = nil
                for question in questions { question.answer = .success(nil) }
                questions = []
                state.broadcast()
            }
        }

        var last = Date()
        let before = stamp(of: manifests)
        while !isStopped {
            try there()
            listen()
            findStores(of: what)
            let told = looks(watch) { watch in
                watch.tell(server) { files in owe(files) }
            }
            if told { last = Date() }
            if try hasMore() || fault != nil && stamp(of: manifests) != before { return false }
            guard server.isIdle() else {
                if server.hasEnded { throw Refusal("the language server ended") }
                continue
            }
            findStores(of: what)
            // Once more after each change, and after a reading that ended only now: which files have to be read again is not known before.
            if told || watch.isDue { continue }
            pause = 0
            here.settle(asked)
            if kept.values.contains(where: { !$0.owed.isEmpty }) { record { $0.owed = [:] } }
            if answerNext(from: server) { continue }
            guard case let end = last.addingTimeInterval(rest), Date() < end else { return true }
            // Another session's readings are no change on disk, so a look is due now and then.
            wait(until: min(end, Date().addingTimeInterval(10)))
        }
        return true
    }

    private func there() throws {
        guard FileManager.default.fileExists(atPath: app?.project ?? root) else { throw Refusal("\(app?.project ?? root) is not there") }
    }

    // MARK: Packages

    /// Something came that may have to be kept. With `state` locked.
    private func grow() {
        grown = true
        state.broadcast()
    }

    /// Takes the packages that were asked about or have an index. One that another process keeps is taken once that one ends.
    private func take() throws {
        state.withLock { grown = false }
        asked = here.asked
        for package in listed where state.withLock({ held[package] == nil && !awaited.contains(package) }) {
            guard asked.contains(where: { isIn(package, $0) }) || hasIndex(package) else { continue }
            let folder = (state(of: package) as NSString).deletingLastPathComponent
            if let lock = try lock(folder, waits: false) { state.withLock { held[package] = lock }; continue }
            state.withLock { _ = awaited.insert(package) }
            Thread.detachNewThread { [self] in
                let lock = try? lock(folder, waits: true)
                state.withLock {
                    awaited.remove(package)
                    guard let lock else { return }
                    if stopped { close(lock) } else { held[package] = lock; grow() }
                }
            }
        }
    }

    private func kept(of packages: [String]) -> [String] { state.withLock { packages.filter { held[$0] != nil } } }

    /// Whether there is a package to keep that there was not when the server was started.
    private func hasMore() throws -> Bool {
        guard state.withLock({ grown }) else { return false }
        let before = manifests
        try take()
        return kept(of: listed).flatMap(manifests(of:)) != before
    }

    private func hasIndex(_ package: String) -> Bool { access(indexStore(of: package, for: target) + "/v5/units", F_OK) == 0 }

    private func manifests(of package: String) -> [String] { [package + "/Package.swift", package + "/Package.resolved"] }
    private func state(of package: String) -> String { AppFiles.folder(for: package + "/Package.swift", platform, settings) + "/state.json" }

    /// Those of the packages that can be served. Of one whose dependencies are not resolved Apple's server would write the versions it
    /// picks into the package, unasked, so it is left out, and why is told.
    private func ready(_ packages: [String]) throws -> [String] {
        var faults: [String] = []
        let ready = try packages.filter { package in
            let now = stamp(of: manifests(of: package)), file = state(of: package)
            if resolved[package] == now { return true }
            let why = try unresolved(package, run: run)
            try makeFolder((file as NSString).deletingLastPathComponent)
            Record.update(file) { ($0["project"], $0["fault"]) = (package + "/Package.swift", why) }
            if let why { faults.append("\(package): \(why)") } else { resolved[package] = stamp(of: manifests(of: package)) }
            return why == nil
        }
        fault = faults.isEmpty ? nil : faults.joined(separator: "\n")
        guard !ready.isEmpty else { throw Refusal(fault ?? "\(root) holds no Swift package") }
        return ready
    }

    /// Apple's server makes a package's index once it reads a first file, and it is told of from then on.
    private func findStores(of served: Served) {
        guard app == nil, case let new = served.folders.filter({ kept[state(of: $0)] == nil && hasIndex($0) }), !new.isEmpty else { return }
        for package in new { kept[state(of: package)] = KeptRecord(project: package + "/Package.swift", indexStorePath: indexStore(of: package, for: served.target)) }
        record { $0.keeper = .thisProcess }
    }

    // MARK: Waiting for a change

    /// From now on a change is a new one. With `folders` they are listened to from here on; the old ears go only once the new ones are there.
    private func listen(to folders: [String]? = nil) {
        if let folders {
            events = Events(folders, also: manifests) { [self] file in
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
        state.withLock { while !changed, !stopped, !grown, questions.isEmpty, state.wait(until: moved ? min(end, quiet) : end) {} }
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

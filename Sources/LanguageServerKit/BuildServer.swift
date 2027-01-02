import Foundation
import ToolKit

/// The build server's own number, and not the suite's: its program is large, and stays the same file from release to
/// release until its sources change.
public let buildServerVersion = "3"

/// Apple's language server asks a build server which targets a project has, which files each holds and how each file is
/// compiled, and has it build the modules a file imports before the file is read. This is one for an Xcode project: it
/// answers from what Xcode's own index is told, so the files of an app target are known as a package's are.
/// The language server starts it, from the file `AppFiles.prepare` writes, and speaks the Build Server Protocol to it.
final class BuildServer: @unchecked Sendable {
    private static let languages = ["c", "cpp", "objective-c", "objective-cpp", "swift"]
    private let app: AppFiles, build: any BuildSystem
    private let send: @Sendable ([String: Any]) -> Void
    /// Guards all below.
    private let state = NSLock()
    private var described: Described?
    private var first: Task<Void, Never>?
    /// The last of what is done one after the other: reading the project, and building modules.
    private var last: Task<Void, Never>?
    /// What changed and was not looked at yet: that waits for what is under way, so that several changes cost one reading.
    private var pending: [[String: Any]] = []
    /// The targets whose modules were not built, with why.
    private var failures: [String: String] = [:]
    /// Each source file as it was when it was last heard of.
    private var stamps: [String: String] = [:]
    /// How often a file was to be read into the index again without a change of its own. The number stands in the name of
    /// its entry there: the language server passes over a file whose entry is newer than the file, and an entry of another
    /// name it does not have yet. Counted in the record: no two sessions use a number twice, and a later one uses the last.
    private var again: [String: Int]
    /// Xcode has been asked what the project holds, with or without an answer.
    private var asked = false

    init(_ app: AppFiles, with build: any BuildSystem, send: @escaping @Sendable ([String: Any]) -> Void) {
        self.app = app
        self.build = build
        self.send = send
        again = Record.read(app)["again"] as? [String: Int] ?? [:]
        queue { [self] in await describe() }
        first = last
    }

    /// Runs `body` once all that was asked before it is done, and no other session does the like in this folder.
    @discardableResult private func queue<T: Sendable>(_ body: @escaping @Sendable () async -> T) -> Task<T, Never> {
        state.withLock {
            let before = last
            let task = Task {
                await before?.value
                return await body()
            }
            last = Task { _ = await task.value }
            return task
        }
    }

    // MARK: What the project holds

    /// Reads the project, and tells the language server when that was not the first time: files may be compiled otherwise now,
    /// also where the targets hold the same, and after a first time without an answer it goes by no targets at all. Only in the queue.
    private func describe() async {
        let (before, first) = state.withLock { defer { asked = true }; return (described, !asked) }
        var found: Described?, fault: String?
        do { found = try await locked { try await self.build.describe() } } catch { fault = "\(error)" }
        Record.update(app) { record in
            record["project"] = app.project
            record["indexStorePath"] = app.store
            record["described"] = ["at": Record.now(), "configuration": found?.configuration ?? "", "platform": app.platform.rawValue, "targets": found?.targets.count ?? 0,
                                   "files": found?.targets.reduce(0) { $0 + $1.files.count } ?? 0, "faults": fault.map { [$0] } ?? []] as [String: Any]
        }
        guard let found else { return log((fault ?? "") + (before == nil ? "" : ". The targets are answered as they were before"), error: true) }
        if first { clear(found.targets) }
        renew(backdated(in: found.targets))
        state.withLock {
            described = found
            for path in found.targets.flatMap(\.files.keys) where stamps[path] == nil { stamps[path] = stamp(of: [path]) }
        }
        if !first { send(["jsonrpc": "2.0", "method": "buildTarget/didChange", "params": [String: Any]()]) }
    }

    /// What Xcode said last, once it has been asked; nil when it never answered.
    private func current() async -> Described? {
        await first?.value
        return state.withLock { described }
    }

    /// Among the sessions that share this folder, one at a time.
    private func locked<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        let descriptor = open(app.lock, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Refusal("cannot open \(app.lock): \(String(cString: strerror(errno)))") }
        defer { close(descriptor) } // which gives the lock back
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { throw Refusal("cannot lock \(app.lock): \(String(cString: strerror(errno)))") }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try await body()
    }

    /// Files changed. They are looked at in the queue: the first may be told of before the project has been read.
    private func changed(_ events: [[String: Any]]) {
        guard state.withLock({ defer { pending += events }; return pending.isEmpty }), !events.isEmpty else { return }
        queue { [self] in await look(at: state.withLock { defer { pending = [] }; return pending }) }
    }

    /// A file was made or removed, or one changed that is no source file of a target: the targets may hold other files now.
    /// A source file told as changed that is as it was is to be read into the index again (`Stale`).
    private func look(at events: [[String: Any]]) async {
        var reshapes = false, same: Set<String> = [], other: Set<String> = []
        state.withLock {
            let known = Set(described?.targets.flatMap(\.files.keys) ?? [])
            for event in events {
                guard let path = path(at: event["uri"]) else { continue }
                guard event["type"] as? Int == 2, known.contains(path) else { reshapes = true; continue }
                let now = stamp(of: [path])
                if stamps.updateValue(now, forKey: path) == now { same.insert(path) } else { other.insert(path) }
            }
        }
        let targets = state.withLock { described?.targets ?? [] }
        same.formUnion(backdated(among: other, in: targets))
        if !same.isEmpty {
            renew(same)
            let parts = targets.flatMap(Self.parts(of:))
            let changes = parts.filter { part in part.files.contains { same.contains($0.key) } }.map { ["target": ["uri": $0.uri], "kind": 2] as [String: Any] }
            send(["jsonrpc": "2.0", "method": "buildTarget/didChange", "params": ["changes": changes]])
        }
        if reshapes { await describe() }
    }

    /// Gives these files a new entry in the index, so that the language server reads them again. The one they had stays as it is,
    /// with its date: another session may answer from it, and once it looked out of date that session's server would read the
    /// file for it, and not for the new entry that session gives the file next.
    private func renew(_ files: Set<String>) {
        guard !files.isEmpty else { return }
        Record.update(app) { record in
            var all = record["again"] as? [String: Int] ?? [:]
            for path in files { all[path, default: 0] += 1 }
            record["again"] = all
            state.withLock { for path in files { again[path] = all[path] } }
        }
    }

    /// Removes the entries that a file had before its present one and that are more than a week old: no session still answers from them.
    private func clear(_ targets: [Described.Target]) {
        let again = state.withLock { self.again }
        for (path, output) in targets.flatMap(\.files) {
            guard let count = again[path], count > 0 else { continue }
            let old = units(of: Set([output] + (1..<count).map { numbered(output, $0) }))
            for unit in old.values {
                var state = stat()
                if stat(unit, &state) == 0, seconds(state.st_mtimespec) < Date().timeIntervalSince1970 - 7 * 86400 { unlink(unit) }
            }
        }
    }

    /// The files of all entries in the index.
    private func units() -> [String] {
        func inside(_ folder: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).map { folder + "/" + $0 } }
        return inside(app.store).flatMap { inside($0 + "/units") }
    }

    /// The files of these outputs' entries. Each is named as its output is, with a dash and a word of the compiler's behind
    /// it, and holds the output's path: two targets can have an output of one name.
    private func units(of outputs: Set<String>) -> [String: String] {
        let named = Dictionary(grouping: outputs) { ($0 as NSString).lastPathComponent }
        var found: [String: String] = [:]
        for unit in units() {
            let name = (unit as NSString).lastPathComponent
            guard let end = name.lastIndex(of: "-"), let possible = named[String(name[..<end])], let data = FileManager.default.contents(atPath: unit) else { continue }
            for output in possible where data.range(of: Data(output.utf8)) != nil { found[output] = unit }
        }
        return found
    }

    /// The files that came to their place after the index had read them, with a date from before that, as `mv` and `cp -p`
    /// leave them. The language server goes by the date, and takes the entry for a good one. `paths`: nil for all files.
    private func backdated(among paths: Set<String>? = nil, in targets: [Described.Target]) -> Set<String> {
        var files: [(path: String, output: String, dated: Double, there: Double)] = []
        for (path, output) in targets.flatMap(\.files) where paths?.contains(path) ?? true {
            var state = stat()
            if stat(path, &state) == 0, case let (dated, there) = (seconds(state.st_mtimespec), seconds(state.st_ctimespec)), dated < there { files.append((path, output, dated, there)) }
        }
        guard !files.isEmpty else { return [] }
        let units = units(of: Set(files.map { entry($0.output, of: $0.path) }))
        return Set(files.filter { file in
            var state = stat()
            guard let unit = units[entry(file.output, of: file.path)], stat(unit, &state) == 0 else { return false }
            return file.dated <= seconds(state.st_mtimespec) && seconds(state.st_mtimespec) < file.there
        }.map(\.path))
    }

    /// The name of a file's entry in the index, from the one Xcode gives it.
    private func entry(_ output: String, of path: String) -> String {
        state.withLock({ again[path] }).map { numbered(output, $0) } ?? output
    }
    private func numbered(_ output: String, _ count: Int) -> String {
        (output as NSString).deletingPathExtension + "~\(count)." + (output as NSString).pathExtension
    }

    // MARK: The modules

    /// Builds the modules that the targets' files import. Nil when it did; else why not. Apple's server reads a file also
    /// after a refusal, so the outcome is written down for those who ask later.
    private func prepare(_ targets: [String]) async -> String? {
        await queue { [self] in
            let begun = Date()
            var failure: String?
            do { failure = try await locked { try await self.build.prepare(targets) } } catch { failure = "\(error)" }
            let failures = state.withLock {
                for target in targets { self.failures[target] = failure }
                return self.failures
            }
            Record.update(app) { record in
                record["prepared"] = ["at": Record.now(), "ok": failures.isEmpty, "seconds": (Date().timeIntervalSince(begun) * 10).rounded() / 10,
                                      "said": Set(failures.values).sorted().joined(separator: "\n")] as [String: Any]
            }
            if let failure { log("modules of \(app.project) were not built, so files are answered from what was built before:\n\(failure)", error: true) }
            return failure
        }.value
    }

    private func log(_ message: String, error: Bool) {
        send(["jsonrpc": "2.0", "method": "build/logMessage", "params": ["type": error ? 1 : 3, "message": "xcsym: " + message] as [String: Any]])
    }

    // MARK: The protocol

    /// The language server indexes up to 25 files of one target in one run of the compiler, on one core: a package's 33 test
    /// files took it 21 seconds while all else was done after 8. So a target is told in parts of this many files, each
    /// as a target that is built as the whole one is.
    static let share = 8
    private static func parts(of target: Described.Target) -> [(uri: String, files: ArraySlice<(key: String, value: String)>)] {
        let files = target.files.sorted { $0.key < $1.key }
        return stride(from: 0, to: files.count, by: share).map { (address(of: target.id, part: $0 / share), files[$0..<min($0 + share, files.count)]) }
    }
    private static let scheme = "xcsym://target/"
    private static func address(of target: String, part: Int) -> String {
        scheme + (target.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._"))) ?? target) + "/\(part)"
    }
    private static func target(at address: Any?) -> String? {
        guard let uri = (address as? [String: Any])?["uri"] as? String, uri.hasPrefix(scheme), let slash = uri.lastIndex(of: "/") else { return nil }
        return String(uri[..<slash].dropFirst(scheme.count)).removingPercentEncoding
    }

    /// The answer to a request: its result, or the message of an error.
    func answer(_ method: String, _ params: [String: Any]) async -> Result<Any, Refusal> {
        switch method.hasPrefix("sourcekit/") ? String(method.dropFirst(10)) : method {
        case "build/initialize":
            return .success([
                "displayName": "xcsym", "version": buildServerVersion, "bspVersion": "2.2.0", "capabilities": ["languageIds": Self.languages], "dataKind": "sourceKit",
                "data": ["indexStorePath": app.store, "indexDatabasePath": app.database, "sourceKitOptionsProvider": true, "prepareProvider": true, "outputPathsProvider": true,
                         "watchers": ["**/*.swift", "**/*.xcodeproj/project.*", "**/*.xcconfig", "**/Package.resolved"].map { ["globPattern": $0] }] as [String: Any],
            ] as [String: Any])
        case "workspace/buildTargets":
            let targets = await current()?.targets ?? []
            let addresses = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, Self.parts(of: $0).map { ["uri": $0.uri] }) })
            return .success(["targets": targets.flatMap { target in
                (addresses[target.id] ?? []).map { id in
                    ["id": id, "displayName": target.name, "tags": [String](), "languageIds": Self.languages, "capabilities": [String: Any](),
                     "dependencies": target.dependencies.flatMap { addresses[$0] ?? [] }] as [String: Any]
                }
            }])
        case "buildTarget/sources":
            let asked = Set((params["targets"] as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["uri"] as? String })
            return .success(["items": (await current()?.targets ?? []).flatMap(Self.parts(of:)).filter { asked.contains($0.uri) }.map { part in
                ["target": ["uri": part.uri], "sources": part.files.map { path, output in
                    ["uri": LanguageServerKit.address(of: path), "kind": 1, "generated": false, "dataKind": "sourceKit", "data": ["outputPath": entry(output, of: path)]] as [String: Any]
                }] as [String: Any]
            }])
        case "textDocument/sourceKitOptions":
            guard let target = Self.target(at: params["target"]), let path = path(at: (params["textDocument"] as? [String: Any])?["uri"]) else { return .success(NSNull()) }
            _ = await current()
            do {
                guard var arguments = try await build.arguments(of: path, in: target) else { return .success(NSNull()) }
                // Reading several files at once from a target with a bridging header for Objective-C, the compiler's driver of
                // Xcode 27.3 crashes where it is to compile that header beforehand: none of the files were in the index.
                if arguments.contains("-import-objc-header") { arguments.append("-disable-bridging-pch") }
                if let at = arguments.lastIndex(of: "-index-unit-output-path"), at + 1 < arguments.count { arguments[at + 1] = entry(arguments[at + 1], of: path) }
                return .success(["compilerArguments": arguments, "workingDirectory": app.root])
            } catch {
                return .failure(Refusal("\(error)"))
            }
        case "buildTarget/prepare":
            let failure = await prepare((params["targets"] as? [Any] ?? []).compactMap(Self.target(at:)))
            return failure.map { .failure(Refusal($0)) } ?? .success([String: Any]())
        case "workspace/waitForBuildSystemUpdates":
            await queue {}.value
            return .success([String: Any]())
        case "build/shutdown":
            return .success(NSNull())
        default:
            return .failure(Refusal("xcsym's build server does not answer \(method)"))
        }
    }

    /// Waits for what is under way, and ends the build service: left behind, it would build in this folder beside a later session's.
    func finish() async {
        await queue { await self.build.close() }.value
    }

    /// Takes one message of the language server's. False once it has said that this program is to end.
    func take(_ bytes: Data) -> Bool {
        let message = message(in: bytes)
        guard let method = message["method"] as? String else { return true } // an answer: nothing is asked of the language server
        guard message["id"] != nil else {
            if method == "build/exit" { return false }
            if method.hasSuffix("workspace/didChangeWatchedFiles") { changed((message["params"] as? [String: Any])?["changes"] as? [[String: Any]] ?? []) }
            return true
        }
        // Each by itself: the language server asks for a file's arguments while modules are built.
        Task { [self] in
            let message = LanguageServerKit.message(in: bytes)
            switch await answer(method, message["params"] as? [String: Any] ?? [:]) {
            case .success(let result): send(["jsonrpc": "2.0", "id": message["id"]!, "result": result])
            case .failure(let refusal): send(["jsonrpc": "2.0", "id": message["id"]!, "error": ["code": -32603, "message": refusal.message] as [String: Any]])
            }
        }
        return true
    }
}

/// What the build server last did in a folder, for `status`, and what a reader of the index may rely on (`KeptRecord`).
enum Record {
    static func now() -> String { ISO8601DateFormatter().string(from: Date()) }

    static func read(_ app: AppFiles) -> [String: Any] { read(app.state) }
    static func read(_ file: String) -> [String: Any] {
        FileManager.default.contents(atPath: file).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    /// Changes the record. Sessions that share the folder write it, one at a time and each the whole file at once.
    static func update(_ app: AppFiles, _ change: (inout [String: Any]) -> Void) { update(app.state, change) }
    static func update(_ file: String, _ change: (inout [String: Any]) -> Void) {
        let descriptor = open(file + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        defer { if descriptor >= 0 { close(descriptor) } }
        while descriptor >= 0, flock(descriptor, LOCK_EX) != 0, errno == EINTR {}
        var record = read(file)
        change(&record)
        guard let data = try? JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return }
        try? data.write(to: URL(fileURLWithPath: file), options: .atomic)
    }
}

/// Runs the build server between the language server's two streams until it is told to end, or the language server has gone.
public func serveBuild(_ app: AppFiles, with build: any BuildSystem, input: Int32 = 0, output: Int32 = 1) -> Int32 {
    _ = fcntl(output, F_SETNOSIGPIPE, 1)
    let writing = NSLock()
    let server = BuildServer(app, with: build) { message in writing.withLock { _ = write(frame(message), to: output) } }
    var frames = Frames(), ended = false
    while !ended, case let chunk = read(from: input), !chunk.isEmpty {
        frames.add(chunk)
        while !ended, let piece = frames.next() {
            if case .frame(let bytes) = piece { ended = !server.take(bytes) }
        }
    }
    let done = DispatchSemaphore(value: 0)
    Task {
        await server.finish()
        done.signal()
    }
    done.wait()
    return 0
}

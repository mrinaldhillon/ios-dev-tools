import Foundation
import ToolKit

/// Apple's language server asks a build server which targets a project has, which files each holds and how each file is
/// compiled, and has it build the modules a file imports before the file is read. This is one for an Xcode project: it
/// answers from what Xcode's own index is told, so the files of an app target are known as a package's are.
/// The language server starts it, from the file `AppFiles.prepare` writes, and speaks the Build Server Protocol to it.
final class BuildServer: @unchecked Sendable {
    private static let languages = ["c", "cpp", "objective-c", "objective-cpp", "swift"]
    private let app: AppFiles, tool: XcodeIndexTool, patience: TimeInterval
    private let send: @Sendable ([String: Any]) -> Void
    /// Guards what the threads share, and is signalled when Xcode has been asked.
    private let state = NSCondition()
    private var described: Described?
    private var asking = true
    /// The project's files as they were when Xcode was last asked.
    private var shape = ""
    /// The files as they were when the modules last failed to build, and why: nothing is built again from the same files.
    private var failed: (stamp: String, why: String)?
    /// One run of Xcode's tool at a time, in this process.
    private let work = DispatchQueue(label: "ios-lsp.build-server")

    /// `patience`: how long Xcode may take to build the modules.
    init(_ app: AppFiles, run: @escaping Runner, patience: TimeInterval = 900, send: @escaping @Sendable ([String: Any]) -> Void) {
        self.app = app
        self.patience = patience
        self.send = send
        tool = XcodeIndexTool(app: app, run: run)
        work.async { [self] in describe() }
    }

    // MARK: What the project holds

    /// Asks Xcode, and tells the language server when the answer is another than before. Run on `work`.
    private func describe() {
        state.withLock { asking = true }
        let before = state.withLock { described }
        let shape = stamp(of: app.projectFiles)
        var found: Described?, fault: String?
        do { found = try locked { try tool.describe() } } catch { fault = "\(error)" }
        Record.update(app) { record in
            record["project"] = app.project
            record["indexStorePath"] = app.store
            record["described"] = ["at": Record.now(), "scheme": found?.scheme ?? app.scheme ?? "", "destination": app.platform.destination,
                                   "targets": found?.targets.count ?? 0, "files": found?.targets.reduce(0) { $0 + $1.files.count } ?? 0,
                                   "faults": (found?.faults ?? []) + (fault.map { [$0] } ?? [])] as [String: Any]
        }
        state.withLock {
            if let found { described = found }
            self.shape = shape
            asking = false
        }
        state.broadcast()
        for line in (found?.faults ?? []) + (fault.map { [$0 + (before == nil ? "" : ". The targets are answered as they were before")] } ?? []) { log(line, error: true) }
        if let found, before != nil, found != before { send(["jsonrpc": "2.0", "method": "buildTarget/didChange", "params": [String: Any]()]) }
    }

    /// What Xcode said last, once it has been asked; nil when it never answered.
    private func current() -> Described? {
        state.withLock {
            while asking { state.wait() }
            return described
        }
    }

    /// One run of Xcode's tool at a time in this folder, also among the sessions that share it.
    private func locked<T>(_ body: () throws -> T) throws -> T {
        let descriptor = open(app.lock, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Refusal("cannot open \(app.lock): \(String(cString: strerror(errno)))") }
        defer { close(descriptor) } // which gives the lock back
        while flock(descriptor, LOCK_EX) != 0 { guard errno == EINTR else { throw Refusal("cannot lock \(app.lock): \(String(cString: strerror(errno)))") } }
        return try body()
    }

    /// A file was made or removed, or one changed that is no source file of a target: the targets may hold other files now.
    private func changed(_ events: [[String: Any]]) {
        let known = state.withLock { Set(described?.targets.flatMap(\.files.keys) ?? []) }
        let reshapes = events.contains { event in
            guard let path = path(at: event["uri"]) else { return false }
            return event["type"] as? Int != 2 || !known.contains(path)
        }
        if reshapes { work.async { [self] in describe() } }
    }

    // MARK: The modules

    /// Builds the modules the files import, unless no file has changed since they were last built. Nil when they are
    /// as the files on disk are; else why not. Apple's server reads a file also after a refusal, so the outcome is
    /// written down for those who ask later.
    private func prepare() -> String? {
        work.sync {
            if stamp(of: app.projectFiles) != state.withLock({ shape }) { describe() }
            guard let described = current() else { return "Xcode has not said what \(app.project) holds" }
            // Not the sources Xcode writes while it builds the modules: they are new after each build.
            let sources = described.targets.flatMap(\.files.keys).filter { !$0.hasPrefix(app.folder + "/") } + app.projectFiles
            let before = stamp(of: sources)
            if let record = Record.read(app)["prepared"] as? [String: Any], record["ok"] as? Bool == true, record["stamp"] as? String == before { return nil }
            if let failed, failed.stamp == before { return failed.why }
            let begun = Date()
            var failure: String?
            do { failure = try locked { tool.prepare(scheme: described.scheme, patience: patience) } } catch { failure = "\(error)" }
            Record.update(app) { record in
                record["prepared"] = ["at": Record.now(), "ok": failure == nil, "seconds": (Date().timeIntervalSince(begun) * 10).rounded() / 10,
                                      "stamp": before, "said": failure ?? ""] as [String: Any]
            }
            failed = failure.map { (before, $0) }
            if let failure { log("the modules of \(app.project) were not built, so files are answered from what was built before:\n\(failure)", error: true) }
            return failure
        }
    }

    private func log(_ message: String, error: Bool) {
        send(["jsonrpc": "2.0", "method": "build/logMessage", "params": ["type": error ? 1 : 3, "message": "ios-lsp: " + message] as [String: Any]])
    }

    // MARK: The protocol

    private static func address(of target: String) -> String {
        "ios-lsp://target/" + (target.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._"))) ?? target)
    }
    private static func target(at address: Any?) -> String? {
        ((address as? [String: Any])?["uri"] as? String).flatMap { $0.hasPrefix("ios-lsp://target/") ? String($0.dropFirst(17)).removingPercentEncoding : nil }
    }

    /// The answer to a request: its result, or the message of an error.
    func answer(_ method: String, _ params: [String: Any]) -> Result<Any, Refusal> {
        switch method.hasPrefix("sourcekit/") ? String(method.dropFirst(10)) : method {
        case "build/initialize":
            return .success([
                "displayName": "ios-lsp", "version": suiteVersion, "bspVersion": "2.2.0", "capabilities": ["languageIds": Self.languages], "dataKind": "sourceKit",
                "data": ["indexStorePath": app.store, "indexDatabasePath": app.database, "sourceKitOptionsProvider": true, "prepareProvider": true, "outputPathsProvider": true,
                         "watchers": ["**/*.swift", "**/*.xcodeproj/project.*", "**/Package.swift", "**/Package.resolved"].map { ["globPattern": $0] }] as [String: Any],
            ] as [String: Any])
        case "workspace/buildTargets":
            let targets = current()?.targets ?? []
            return .success(["targets": targets.map { target in
                ["id": ["uri": Self.address(of: target.id)], "displayName": target.name, "tags": [String](), "languageIds": Self.languages,
                 "capabilities": [String: Any](), "dependencies": target.dependencies.map { ["uri": Self.address(of: $0)] }] as [String: Any]
            }])
        case "buildTarget/sources":
            let targets = current()?.targets ?? []
            let asked = (params["targets"] as? [Any] ?? []).compactMap(Self.target(at:))
            return .success(["items": asked.compactMap { id in targets.first { $0.id == id } }.map { target in
                ["target": ["uri": Self.address(of: target.id)], "sources": target.files.sorted { $0.key < $1.key }.map { path, file in
                    ["uri": LanguageServerKit.address(of: path), "kind": 1, "generated": false, "dataKind": "sourceKit", "data": ["outputPath": file.output]] as [String: Any]
                }] as [String: Any]
            }])
        case "textDocument/sourceKitOptions":
            guard let id = Self.target(at: params["target"]), let path = path(at: (params["textDocument"] as? [String: Any])?["uri"]),
                  let file = current()?.targets.first(where: { $0.id == id })?.files[path] else { return .success(NSNull()) }
            return .success(["compilerArguments": file.arguments, "workingDirectory": file.directory])
        case "buildTarget/prepare":
            return prepare().map { .failure(Refusal($0)) } ?? .success([String: Any]())
        case "workspace/waitForBuildSystemUpdates":
            _ = work.sync { current() }
            return .success([String: Any]())
        case "build/shutdown":
            return .success(NSNull())
        default:
            return .failure(Refusal("ios-lsp's build server does not answer \(method)"))
        }
    }

    /// Waits for a run of Xcode's tool that is under way: left behind, it would build in this folder beside a later session's.
    func finish() { work.sync {} }

    /// Takes one message of the language server's. False once it has said that this program is to end.
    func take(_ bytes: Data) -> Bool {
        let message = message(in: bytes)
        guard let method = message["method"] as? String else { return true } // an answer: nothing is asked of the language server
        guard message["id"] != nil else {
            if method == "build/exit" { return false }
            if method.hasSuffix("workspace/didChangeWatchedFiles") { changed((message["params"] as? [String: Any])?["changes"] as? [[String: Any]] ?? []) }
            return true
        }
        // Each on a thread of its own: the language server asks for a file's arguments while the modules are built.
        Thread.detachNewThread { [self] in
            let message = LanguageServerKit.message(in: bytes)
            switch answer(method, message["params"] as? [String: Any] ?? [:]) {
            case .success(let result): send(["jsonrpc": "2.0", "id": message["id"]!, "result": result])
            case .failure(let refusal): send(["jsonrpc": "2.0", "id": message["id"]!, "error": ["code": -32603, "message": refusal.message] as [String: Any]])
            }
        }
        return true
    }
}

/// What the build server last did in a folder, for `status` and for another program that reads this index.
enum Record {
    static func now() -> String { ISO8601DateFormatter().string(from: Date()) }

    static func read(_ app: AppFiles) -> [String: Any] {
        FileManager.default.contents(atPath: app.state).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    /// Changes the record. Two sessions that share the folder write it, each the whole file at once.
    static func update(_ app: AppFiles, _ change: (inout [String: Any]) -> Void) {
        var record = read(app)
        change(&record)
        guard let data = try? JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return }
        try? data.write(to: URL(fileURLWithPath: app.state), options: .atomic)
    }
}

/// Runs the build server between the language server's two streams until it is told to end, or the language server has gone.
public func serveBuild(_ app: AppFiles, input: Int32 = 0, output: Int32 = 1, run: @escaping Runner = SystemCommand.run) -> Int32 {
    _ = fcntl(output, F_SETNOSIGPIPE, 1)
    let writing = NSLock()
    let server = BuildServer(app, run: run) { message in writing.withLock { _ = write(frame(message), to: output) } }
    var frames = Frames()
    while case let chunk = read(from: input), !chunk.isEmpty {
        frames.add(chunk)
        while let piece = frames.next() {
            if case .frame(let bytes) = piece, !server.take(bytes) { server.finish(); return 0 }
        }
    }
    server.finish()
    return 0
}

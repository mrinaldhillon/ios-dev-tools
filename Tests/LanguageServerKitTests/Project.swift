import Foundation
import ToolKit
@testable import LanguageServerKit

/// A made-up project in a folder of its own, removed with it, and a server that stands in for Apple's: it writes down
/// what it is sent, answers this program's own requests, and says what a test gives it to say.
final class Project: @unchecked Sendable {
    let top: String
    var app: String { top + "/app" }
    var core: String { app + "/Packages/Core" }
    /// The stand-in for `xcrun`; git is the Mac's own.
    var sdks = true
    /// Git does not get done with the files that are not added to it.
    var gitIsSlow = false
    /// What `swift package describe` tells: each target's kind, folder and sources; or its errors, for a package that does not load.
    var targets: [(kind: String, path: String, sources: [String])] = [("library", "Sources", ["A.swift"])]
    var packageErrors: String?
    /// What `swift package resolve` says when it may not write `Package.resolved` and would have to.
    var unresolved: String?
    /// Each command that was run.
    var commands: [[String]] = []

    init() {
        top = real(FileManager.default.temporaryDirectory.path) + "/ios-lsp-test-" + UUID().uuidString
        for package in ["Packages/Core", "Packages/UI", ".build/checkouts/dep", "DerivedData/x"] { write("app/\(package)/Package.swift", "// swift-tools-version: 6.0\n") }
        make("app/App.xcodeproj")
        write("server.pl", """
            use IO::Handle; $| = 1; open(my $seen, '>', "\(top)/seen"); $seen->autoflush(1);
            my $said = 0;
            while (sysread(STDIN, my $chunk, 65536)) { print $seen $chunk;
              if (!$said++ && open(my $words, '<', "\(top)/words")) { local $/; my $all = <$words>; my $half = int(length($all) / 2);
                syswrite(STDOUT, substr($all, 0, $half)); select(undef, undef, undef, 0.1); syswrite(STDOUT, substr($all, $half)); }
              while ($chunk =~ /"id":"(ios-lsp-\\d+)","jsonrpc":"2.0","method":"([^"]+)"/g) { my ($id, $name) = ($1, $2); $name =~ s/.*\\///;
                if ($name eq 'synchronize') { exit 1 if unlink("\(top)/dies"); select(undef, undef, undef, 0.02) while -e "\(top)/busy";
                  if (open(my $words, '<', "\(top)/last")) { local $/; syswrite(STDOUT, <$words>); unlink("\(top)/last"); } }
                my $said = '"result":{}'; if (open(my $file, '<', "\(top)/answers/$name")) { local $/; $said = <$file>; }
                my $body = "{\\"id\\":\\"$id\\",$said}"; syswrite(STDOUT, "Content-Length: " . length($body) . "\\r\\n\\r\\n$body"); }
              last if $chunk =~ /"method":"exit"/; }
            exit 3;
            """)
    }

    deinit { try? FileManager.default.removeItem(atPath: top) }

    func make(_ folder: String) { try! FileManager.default.createDirectory(atPath: top + "/" + folder, withIntermediateDirectories: true) }
    func write(_ file: String, _ text: String) {
        make((file as NSString).deletingLastPathComponent)
        try! Data(text.utf8).write(to: URL(fileURLWithPath: top + "/" + file))
    }
    func remove(_ file: String) { try! FileManager.default.removeItem(atPath: top + "/" + file) }
    /// What the server answers to this program's own request of that name: `"result":…` or `"error":…`.
    func answers(_ method: String, _ said: String) { write("answers/" + method, said) }
    func issues(_ files: String..., settings: Settings = packagesOnly(), inside: [String]? = nil) throws -> String {
        try LanguageServerKit.issues(in: files, settings: settings, directory: app, inside: inside, server: ["/usr/bin/perl", top + "/server.pl"], patience: 5, run: run)
    }
    /// What the server says once it has been sent its first message, in two halves a moment apart.
    func says(_ words: Data) { try! words.write(to: URL(fileURLWithPath: top + "/words")) }
    func git(_ words: String..., in folder: String = "app") {
        let done = try! SystemCommand.run(["/usr/bin/git", "-C", top + "/" + folder, "-c", "user.name=T", "-c", "user.email=t@example.com",
                                           "-c", "commit.gpgsign=false", "-c", "protocol.file.allow=always"] + words, timeout: 20)
        precondition(done.status == 0, done.stderr)
    }

    func run(_ argv: [String], _ timeout: TimeInterval) throws -> CommandResult {
        commands.append(argv)
        if gitIsSlow, argv.contains("--others") { throw Refusal("git did not finish in 10 seconds and was stopped") }
        guard argv[0] == "/usr/bin/xcrun" else { return try SystemCommand.run(argv, timeout: timeout) }
        if argv.last == "resolve" { return CommandResult(status: unresolved == nil ? 0 : 1, stderr: unresolved ?? "") }
        if argv[1] == "swift" {
            let told = targets.map { ["type": $0.kind, "path": $0.path, "sources": $0.sources] as [String: Any] }
            return CommandResult(status: packageErrors == nil ? 0 : 1, stdout: try JSONSerialization.data(withJSONObject: ["targets": told]), stderr: packageErrors ?? "")
        }
        guard sdks else { return CommandResult(status: 1) }
        return CommandResult(status: 0, stdout: Data((argv.last == "--show-sdk-path" ? "/made/up/\(argv[2]).sdk\n" : "27.3\n").utf8))
    }

    /// What the server has been sent so far.
    var seen: Data { FileManager.default.contents(atPath: top + "/seen") ?? Data() }
    var messages: [[String: Any]] {
        var frames = Frames(), found: [[String: Any]] = []
        frames.add(seen)
        while case .frame(let bytes)? = frames.next() { found.append(message(in: bytes)) }
        return found
    }

    /// The program running, spoken to over pipes as Claude Code speaks to it.
    func session(_ settings: Settings = packagesOnly()) -> Session { Session(self, settings) }

    /// Sends `bytes` and closes: what the server saw, what the client got, the exit status and the log.
    func whole(_ bytes: Data, _ settings: Settings = packagesOnly()) -> (seen: Data, got: Data, status: Int32, log: [String]) {
        let session = session(settings)
        session.say(bytes)
        session.close()
        let status = session.end()
        return (seen, session.got, status, session.log)
    }
}

final class Session: @unchecked Sendable {
    private let project: Project
    private let toProgram = Pipe(), fromProgram = Pipe()
    private let ended = DispatchSemaphore(value: 0), read = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var status: Int32 = -1, bytes = Data(), lines: [String] = []

    init(_ project: Project, _ settings: Settings) {
        self.project = project
        Thread.detachNewThread { [self] in
            while case let chunk = fromProgram.fileHandleForReading.availableData, !chunk.isEmpty { lock.withLock { bytes += chunk } }
            read.signal()
        }
        Thread.detachNewThread { [self] in
            status = (try? relay(["/usr/bin/perl", project.top + "/server.pl"], settings: settings, input: toProgram.fileHandleForReading.fileDescriptor,
                                 output: fromProgram.fileHandleForWriting.fileDescriptor, run: project.run, log: { line in lock.withLock { lines.append(line) } })) ?? -2
            try? fromProgram.fileHandleForWriting.close()
            ended.signal()
        }
    }

    var got: Data { lock.withLock { bytes } }
    var log: [String] { lock.withLock { lines } }
    func say(_ frames: Data...) { for frame in frames { toProgram.fileHandleForWriting.write(frame) } }
    func close() { try? toProgram.fileHandleForWriting.close() }
    func end() -> Int32 {
        guard ended.wait(timeout: .now() + 20) == .success, read.wait(timeout: .now() + 5) == .success else { return -3 }
        return status
    }

    /// The server's messages from number `first` on, once there are `count` of them; fewer after ten seconds.
    func served(_ count: Int, from first: Int = 0) -> [[String: Any]] {
        let end = Date().addingTimeInterval(10)
        while project.messages.count < first + count, Date() < end { usleep(20_000) }
        return Array(project.messages.dropFirst(first))
    }
}

func note(_ method: String, _ path: String, _ document: [String: Any] = [:], _ more: [String: Any] = [:]) -> Data {
    let params: [String: Any] = ["textDocument": ["uri": address(of: path)].merging(document) { $1 }]
    return frame(["jsonrpc": "2.0", "method": "textDocument/" + method, "params": params.merging(more) { $1 }])
}
func request(_ id: Int, _ method: String, _ params: [String: Any] = [:]) -> Data { frame(["jsonrpc": "2.0", "id": id, "method": method, "params": params]) }
/// A client that says by itself how modules are prepared, so that nothing has to be added for that.
func initialize(_ root: String, _ more: [String: Any] = [:]) -> Data {
    request(1, "initialize", ["workspaceFolders": [["uri": address(of: root), "name": "app"]], "initializationOptions": ["backgroundPreparationMode": "enabled"]].merging(more) { $1 })
}
func errors(_ path: String) -> Data {
    frame(["jsonrpc": "2.0", "method": "textDocument/publishDiagnostics", "params": ["uri": address(of: path), "diagnostics": [["message": "No such module 'Core'"]]] as [String: Any]])
}
func noErrors(_ path: String) -> Data {
    frame(["jsonrpc": "2.0", "method": "textDocument/publishDiagnostics", "params": ["uri": address(of: path), "diagnostics": [Any]()] as [String: Any]])
}
let initialized = frame(["jsonrpc": "2.0", "method": "initialized", "params": [String: Any]()])
func notice(_ path: String, _ kind: Int) -> Data {
    frame(["jsonrpc": "2.0", "method": "workspace/didChangeWatchedFiles", "params": ["changes": [["uri": address(of: path), "type": kind] as [String: Any]]]])
}

/// The settings of a session that answers for Swift packages alone, as with `IOS_LSP_APP_FILES=0`.
func packagesOnly(folders: Bool = true, watch: Bool = true, clear: Bool = true, issues: Bool = true, platform: Platform? = nil) -> Settings {
    var settings = Settings(folders: folders, watch: watch, clear: clear, issues: issues, platform: platform)
    settings.appFiles = false
    return settings
}

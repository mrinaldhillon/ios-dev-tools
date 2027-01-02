import Foundation
import Synchronization
import Testing
import ToolKit
@testable import LanguageServerKit

private func folders(_ message: [String: Any]?) -> [String] {
    ((message?["params"] as? [String: Any])?["workspaceFolders"] as? [[String: Any]] ?? []).compactMap { path(at: $0["uri"]) }
}
private func swiftPM(_ opening: Opening) -> [String: String]? {
    ((message(in: opening.frame)["params"] as? [String: Any])?["initializationOptions"] as? [String: Any])?["swiftPM"] as? [String: String]
}
private func methods(_ messages: [[String: Any]]) -> [String] { messages.map { ($0["method"] as? String ?? "").components(separatedBy: "/").last! } }

@Test func theFirstMessageGainsThePackagesAndTheRestPassesUnchanged() throws {
    let project = Project()
    project.write("library/Package.swift", "// swift-tools-version: 6.0\n")
    project.git("init", "-q", in: "library")
    project.git("add", "-A", in: "library")
    project.git("commit", "-qm", "x", in: "library")
    project.write("app/.gitignore", ".build/\nDerivedData/\n")
    project.git("init", "-q")
    project.git("submodule", "--quiet", "add", project.top + "/library", "Vendor/Library")
    let later = initialized + Data("tail bytes".utf8)
    let done = project.whole(initialize(project.app) + later)
    #expect(folders(project.messages.first) == [project.app, project.core, project.app + "/Packages/UI", project.app + "/Vendor/Library"])
    #expect(done.seen.suffix(later.count) == later)
    #expect(done.status == 3) // the server's own
    #expect(done.log.contains { $0.contains("packages named to the server") })
}

@Test func anIOSProjectsPackagesAreIndexedForAnIPhone() {
    let project = Project()
    let asked = initialize(project.app, ["initializationOptions": ["swiftPM": ["configuration": "debug"]]])
    func opened(_ frame: Data, _ platform: Platform? = nil) -> Opening { Opening(frame, settings: project.settings(platform: platform), program: nil, run: project.run) }
    // No project file says iOS: the server indexes for the Mac, as it does by itself.
    #expect(swiftPM(opened(asked)) == ["configuration": "debug"])
    project.write("app/App.xcodeproj/project.pbxproj", "\t\tIPHONEOS_DEPLOYMENT_TARGET = 27.3;\n")
    let phone = opened(asked)
    #expect(swiftPM(phone) == ["configuration": "debug", "sdk": "/made/up/iphoneos.sdk", "triple": "arm64-apple-ios27.3"])
    #expect(phone.notes.contains { $0.contains("arm64-apple-ios27.3") })
    #expect(swiftPM(opened(asked, .simulator))?["triple"] == "arm64-apple-ios27.3-simulator")
    #expect(swiftPM(opened(asked, .mac)) == ["configuration": "debug"])
    // The client's own choice is kept.
    #expect(swiftPM(opened(initialize(project.app, ["initializationOptions": ["swiftPM": ["triple": "x"]]]))) == ["triple": "x"])
    // The project file's newer format, and an Xcode that names no iPhone SDK.
    project.remove("app/App.xcodeproj/project.pbxproj")
    project.write("app/App.xcodeproj/project.xcproj", #"{"buildSettings": {"SDKROOT": "iphoneos"}}"#)
    #expect(swiftPM(opened(asked))?["triple"] == "arm64-apple-ios27.3")
    project.sdks = false
    #expect(swiftPM(opened(asked)) == ["configuration": "debug"])
}

@Test func whatIsNoFirstMessageOrNoMessageAtAllPassesByteForByte() {
    let project = Project()
    let own = initialize(project.core)
    for bytes in [request(1, "hover"), Data("Content-Length: 5\r\n\r\nhello".utf8), Data("garbage with no header".utf8), Data("Content-Length: 99\r\n\r\ncut short".utf8), own] {
        #expect(project.whole(bytes).seen == bytes)
    }
    let off = initialize(project.app)
    #expect(project.whole(off, project.settings(folders: false)).seen == off)
}

@Test func whatChangedOnDiskIsToldBeforeTheNextRequest() throws {
    let project = Project()
    func at(_ name: String) -> String { project.core + "/Sources/\(name).swift" }
    func write(_ name: String, _ text: String) { project.write("app/Packages/Core/Sources/\(name).swift", text) }
    for name in ["Open", "Edited", "Closed", "Gone"] { write(name, "let a = 1\n") }
    let session = project.session()
    let opened: [String: Any] = ["version": 1, "languageId": "swift", "text": "let a = 1\n"]
    session.say(initialize(project.app), initialized, note("didOpen", at("Open"), opened), note("didOpen", at("Edited"), opened))
    _ = session.served(4)
    for name in ["Open", "Closed", "New"] { write(name, "let é = 22\n") }
    project.remove("app/Packages/Core/Sources/Gone.swift")
    project.write("app/Packages/Core/.build/Made.swift", "let a = 1\n")
    session.say(request(2, "references"), request(3, "references"))
    // The files made and removed first, and the server has read its targets again before it hears of the changed ones:
    // it reads a changed file at once, and would miss what that uses of a file it does not know yet. Then the open
    // file's new text, and the requests once the server has read the files again.
    var told = session.served(7, from: 4)
    #expect(methods(told) == ["didChangeWatchedFiles", "synchronize", "didChangeWatchedFiles", "didChange", "synchronize", "references", "references"])
    func changes(_ message: [String: Any]) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: ((message["params"] as? [String: Any])?["changes"] as? [[String: Any]] ?? []).map { (path(at: $0["uri"])!, $0["type"] as! Int) })
    }
    #expect(changes(told[0]) == [at("New"): 1, at("Gone"): 3])
    #expect(changes(told[2]) == [at("Open"): 2, at("Closed"): 2])
    let change = try #require(told[3]["params"] as? [String: Any])
    #expect((change["textDocument"] as? [String: Any])?["version"] as? Int == 2)
    #expect((change["contentChanges"] as? [[String: Any]])?.first?["text"] as? String == "let é = 22\n")
    #expect(session.got.isEmpty) // the answer the client did not ask for
    // The client's own edit: the server has its text already, so the notice goes alone, at the save.
    write("Edited", "let b = 3\n")
    session.say(note("didChange", at("Edited"), ["version": 2], ["contentChanges": [["text": "let b = 3\n"]]]), note("didSave", at("Edited")))
    told = session.served(3, from: 11)
    #expect(methods(told) == ["didChange", "didSave", "didChangeWatchedFiles"])
    // The same letter written another way is another text: Swift would call the two equal.
    write("Open", "let e\u{301} = 22\n")
    session.say(request(4, "references"))
    #expect(methods(session.served(4, from: 14)) == ["didChangeWatchedFiles", "didChange", "synchronize", "references"])
    session.close()
    #expect(session.end() == 3)
}

@Test func theServersWordsPassUnchangedAndItsEndEndsTheProgram() {
    let project = Project()
    let words = frame(["jsonrpc": "2.0", "method": "textDocument/publishDiagnostics", "params": ["uri": "file:///xcsym-1/A.swift"]]) + Data("loose bytes".utf8)
    project.says(words)
    let session = project.session()
    // The client's bytes come one at a time, and it never closes its side.
    for byte in initialize(project.core) + frame(["jsonrpc": "2.0", "method": "exit"]) { session.say(Data([byte])) }
    #expect(session.end() == 3)
    #expect(session.got == words)
}

@Test func anAppFilesFalseErrorsAreClearedAndTheRestPassesUnchanged() throws {
    let project = Project()
    project.make("app/App.xcworkspace")
    let app = project.app + "/App/View.swift", rest = errors(project.core + "/Sources/X.swift") + frame(["jsonrpc": "2.0", "method": "window/logMessage", "params": ["message": "publishDiagnostics"]])
    let start = initialize(project.app, ["capabilities": ["textDocument": ["diagnostic": ["dynamicRegistration": true], "hover": [String: Any]()]]])
    func abilities() -> [String: Any]? { ((project.messages.first?["params"] as? [String: Any])?["capabilities"] as? [String: Any])?["textDocument"] as? [String: Any] }
    project.says(errors(app) + rest)
    #expect(project.whole(start).got == noErrors(app) + rest)
    #expect(try #require(abilities()).keys.sorted() == ["hover"]) // a client that asks for errors is not sent them, and could not be kept from the false ones
    // Switched off, nothing of either is touched.
    #expect(project.whole(start, project.settings(clear: false)).got == errors(app) + rest)
    #expect(try #require(abilities()).keys.sorted() == ["diagnostic", "hover"])
    #expect(!Settings.read(["XCSYM_DIAGNOSTICS": "all"]).settings.clear)
}

@Test func theNearestProjectOrPackageAboveAFileDecidesWhetherItsErrorsAreFalse() {
    let project = Project() // its repository has no project and no package at the root
    for folder in ["repo/tests/app/App.xcodeproj", "repo/tests/app/Sources", "repo/scripts", "repo/Kit/Demo/Demo.xcodeproj", "elsewhere/Other.xcodeproj"] { project.make(folder) }
    for package in ["repo/tests/app/Packages/Core", "repo/Kit", "elsewhere/Lib"] { project.write("\(package)/Package.swift", "// swift-tools-version: 6.0\n") }
    let files: [(String, isFalse: Bool)] = [
        ("repo/tests/app/Sources/App.swift", true),
        ("repo/tests/app/Packages/Core/Sources/X.swift", false), // a package inside the project
        ("repo/scripts/tool.swift", false), // no marker up to the root
        ("repo/Kit/Demo/App.swift", true), // a project inside a package
        ("repo/Kit/Sources/Kit.swift", false),
        ("elsewhere/F.swift", true), // in no folder the client named
        ("elsewhere/Lib/Sources/L.swift", false),
    ]
    project.says(files.reduce(Data()) { $0 + errors(project.top + "/" + $1.0) })
    #expect(project.whole(initialize(project.top + "/repo")).got == files.reduce(Data()) { $0 + ($1.isFalse ? noErrors : errors)(project.top + "/" + $1.0) })
}

@Test func aFilesIssuesAreToldWithTheirPlaces() throws {
    let project = Project()
    project.make("app/.git")
    project.write("app/App.xcodeproj/project.pbxproj", "IPHONEOS_DEPLOYMENT_TARGET = 27.3;")
    project.write("app/Packages/Core/Sources/A.swift", "let é = 1\n")
    project.answers("_sourceKitOptions", #""result":{"kind":"normal"}"#)
    project.answers("diagnostic", #""result":{"items":[{"severity":1,"message":"Cannot find 'b' in scope","range":{"start":{"line":6,"character":4}}},{"severity":2,"message":"never used","range":{"start":{"line":0,"character":0}}}]}"#)
    #expect(try project.diagnostics("Packages/Core/Sources/A.swift") == """
        Packages/Core/Sources/A.swift: 2 issues
          7:5 error: Cannot find 'b' in scope
          1:1 warning: never used
        Checked for arm64-apple-ios27.3
        Code for another platform inside #if was not checked.
        """)
    // The index is waited for before the question: earlier, other files' types are reported as missing.
    #expect(methods(project.messages) == ["initialize", "initialized", "synchronize", "didOpen", "_sourceKitOptions", "diagnostic", "didClose", "shutdown", "exit"])
    #expect(folders(project.messages.first) == [project.core])
    project.answers("diagnostic", #""result":{"items":[]}"#)
    #expect(try project.diagnostics(project.core + "/Sources/A.swift", settings: project.settings(platform: .mac)).hasPrefix("\(project.core)/Sources/A.swift: no issues\nChecked for this Mac"))
}

/// The compiler's fixes come with an issue, or with its notes where there is a choice, as Apple's server of Xcode 27.3 sends them.
@Test func anIssueIsToldWithTheCompilersFix() throws {
    let project = Project()
    project.write("app/Packages/Core/Sources/A.swift", "let é = old(b)\nswitch p {}\n")
    project.answers("_sourceKitOptions", #""result":{"kind":"normal"}"#)
    func edit(_ line: Int, _ from: Int, _ to: Int, _ text: String) -> [String: Any] {
        ["range": ["start": ["line": line, "character": from], "end": ["line": line, "character": to]], "newText": text]
    }
    func issue(_ message: String, _ fixes: [[[String: Any]]], inNotes: Bool = false) -> [String: Any] {
        let actions = fixes.map { ["title": "Fix", "kind": "quickfix", "edit": ["changes": ["file:///A.swift": $0]]] as [String: Any] }
        return ["severity": 1, "message": message, "range": ["start": ["line": 0, "character": 8]]]
            .merging(inNotes ? ["relatedInformation": actions.map { ["message": "note", "codeActions": [$0]] }] : ["codeActions": actions]) { $1 }
    }
    let items = [
        issue("renamed", [[edit(0, 8, 11, "new"), edit(0, 12, 12, "item: ")]]),
        issue("no try", [[edit(0, 8, 8, "try ")], [edit(0, 8, 8, "try? ")]], inNotes: true),
        issue("unhandled", [[edit(1, 10, 10, "case .a:\n\n")], [edit(1, 10, 10, "case .b:\n\n")], [edit(1, 10, 10, "case .a:\n\n    case .b:\n\n")]], inNotes: true),
        issue("extra", [[edit(0, 11, 14, "")]]), issue("no fix", []),
    ]
    project.answers("diagnostic", "\"result\":" + String(decoding: try JSONSerialization.data(withJSONObject: ["items": items]), as: UTF8.self))
    #expect(try project.diagnostics("Packages/Core/Sources/A.swift").contains("""
        A.swift: 5 issues
          1:9 error: renamed
            fix: replace `old` with `new` at 1:9, insert `item: ` at 1:13
          1:9 error: no try
            fix: insert `try ` at 1:9; or insert `try? ` at 1:9
          1:9 error: unhandled
            fix: insert `case .a: case .b:` at 2:11
          1:9 error: extra
            fix: delete `(b)` at 1:12
          1:9 error: no fix

        """))
}

/// A fix that forces hides the fault until the program runs: told by where its `!` comes to stand, whatever the compiler calls it.
@Test func aFixThatForcesIsNotTold() throws {
    let project = Project()
    project.write("app/Packages/Core/Sources/A.swift", "let a = b as C\nlet d = e?.f\nif g {}\n")
    project.answers("_sourceKitOptions", #""result":{"kind":"normal"}"#)
    func issue(_ message: String, _ fixes: [[(line: Int, from: Int, to: Int, text: String)]]) -> [String: Any] {
        let notes = fixes.map { fix in
            let edits = fix.map { ["range": ["start": ["line": $0.line, "character": $0.from], "end": ["line": $0.line, "character": $0.to]], "newText": $0.text] as [String: Any] }
            return ["message": "note", "codeActions": [["title": "Fix", "edit": ["changes": ["file:///A.swift": edits]]]]] as [String: Any]
        }
        return ["severity": 1, "message": message, "range": ["start": ["line": 0, "character": 8]], "relatedInformation": notes]
    }
    let items = [
        issue("throws", [[(0, 8, 8, "try ")], [(0, 8, 8, "try? ")], [(0, 8, 8, "try! ")]]),
        issue("optional", [[(1, 12, 12, " ?? ")], [(1, 12, 12, "!")]]),
        issue("chain", [[(1, 9, 10, "!")]]),
        issue("cast", [[(0, 10, 12, "as!")]]),
        issue("wrapped", [[(0, 8, 8, "("), (0, 14, 14, ")!")]]),
        issue("no force", [[(2, 3, 3, "!")], [(2, 4, 4, " != nil")], [(2, 4, 4, "!=h")]]),
    ]
    project.answers("diagnostic", "\"result\":" + String(decoding: try JSONSerialization.data(withJSONObject: ["items": items]), as: UTF8.self))
    #expect(try project.diagnostics("Packages/Core/Sources/A.swift").contains("""
        A.swift: 6 issues
          1:9 error: throws
            fix: insert `try ` at 1:9; or insert `try? ` at 1:9
          1:9 error: optional
            fix: insert ` ?? ` at 2:13
          1:9 error: chain
          1:9 error: cast
          1:9 error: wrapped
          1:9 error: no force
            fix: insert `!` at 3:4; or insert ` != nil` at 3:5; or insert `!=h` at 3:5

        """))
}

@Test func aFileThatWasNotCheckedIsNeverCalledClean() throws {
    let project = Project()
    project.write("app/App/View.swift", "")
    // A source file named as a manifest is makes no package of its folder.
    project.write("app/App/Models/Package.swift", "struct Package {}\n")
    for file in ["Sources/A.swift", "Loose.swift", "notes.md"] { project.write("app/Packages/Core/" + file, "") }
    project.answers("diagnostic", #""result":{"items":[]}"#)
    let said = try project.diagnostics("App/View.swift", "App/Models/Package.swift", "Packages/Core/Loose.swift", "Packages/Core/notes.md", "Packages/Core/Gone.swift", "Packages/Core/Sources/A.swift")
        .split(separator: "\n")
    for app in said[...1] { #expect(app.contains("not checked: it is in no Swift package") && app.contains("XcodeRefreshCodeIssuesInFile")) }
    #expect(said[2].contains("not checked: no target of the package"))
    #expect(said[3].contains("not checked: it is no Swift file") && said[4].contains("not checked: there is no such file"))
    #expect(said[5] == "Packages/Core/Sources/A.swift: no issues")
    // The server's own failure is no issue of the file's, and a file it has no settings for was not checked.
    project.answers("diagnostic", #""result":{"items":[{"message":"Internal SourceKit error: Loading the standard library failed"}]}"#)
    #expect(try project.diagnostics("Packages/Core/Sources/A.swift").contains("A.swift: not checked: Internal SourceKit error"))
    project.answers("_sourceKitOptions", #""result":{"kind":"fallback"}"#)
    #expect(try project.diagnostics("Packages/Core/Sources/A.swift").contains("not checked: the language server has no build settings"))
    project.answers("synchronize", #""error":{"message":"method not found"}"#)
    #expect(throws: Refusal.self) { try project.diagnostics("Packages/Core/Sources/A.swift") }
    // Apple's server would write the versions it picks into the project.
    project.unresolved = "Fetching\nerror: a resolved file is required when automatic dependency resolution is disabled"
    let sent = project.seen.count
    #expect { try project.diagnostics("Packages/Core/Sources/A.swift") } throws: {
        "\($0)".contains("not checked: ") && "\($0)".contains("swift package --package-path \(project.core) resolve") && "\($0)".contains("a resolved file is required")
    }
    #expect(project.seen.count == sent)
    project.unresolved = nil
    project.packageErrors = "error: 'core': Invalid manifest (compiled with: [])\n/x/Package.swift:3:29: error: cannot convert\n"
    #expect { try project.diagnostics("Packages/Core/Sources/A.swift") } throws: { "\($0)".contains("does not load\n  /x/Package.swift:3:29: error: cannot convert") }
}

@Test func aFileIsCheckedForThePlatformItsTargetRunsOn() throws {
    let project = Project()
    project.write("app/App.xcodeproj/project.pbxproj", "IPHONEOS_DEPLOYMENT_TARGET = 27.3;")
    project.targets.append(("executable", "Tool", ["main.swift"]))
    for file in ["Sources/A.swift", "Tool/main.swift"] { project.write("app/Packages/Core/" + file, "") }
    project.answers("diagnostic", #""result":{"items":[]}"#)
    // In no repository, and as a submodule of the project's.
    for submodule in [false, true] {
        if submodule {
            project.make("app/.git")
            project.write("app/Packages/Core/.git", "gitdir: ../../.git/modules/Packages/Core\n")
        }
        let said = try project.diagnostics("Packages/Core/Sources/A.swift", "Packages/Core/Tool/main.swift")
        #expect(said.contains("Checked for arm64-apple-ios27.3: Packages/Core/Sources/A.swift\n") && said.contains("Checked for this Mac: Packages/Core/Tool/main.swift\n"))
    }
    // A worktree of its own is the root of what it belongs to.
    project.write("app/Packages/Core/.git", "gitdir: /elsewhere/.git/worktrees/core\n")
    #expect(try project.diagnostics("Packages/Core/Sources/A.swift").contains("Checked for this Mac"))
}

@Test func aSessionAsksOnlyAboutItsProjectAndItsWorktrees() throws {
    let project = Project()
    project.write("app/Packages/Core/Sources/A.swift", "")
    project.git("init", "-q")
    project.git("add", "-A")
    project.git("commit", "-qm", "x")
    project.git("worktree", "add", "-q", project.top + "/tree")
    let inside = folders(ofSessionIn: project.app + "/Packages", run: project.run)
    #expect(Set(inside) == [project.app + "/Packages", project.app, project.top + "/tree"])
    project.write("other/Package.swift", "// swift-tools-version: 6.0\n")
    project.write("other/Sources/A.swift", "")
    project.commands = []
    // Nothing of the other package is run or read.
    #expect { try project.diagnostics(project.top + "/other/Sources/A.swift", inside: inside) } throws: { "\($0)".contains("outside this session's project") }
    #expect(project.commands.isEmpty && project.seen.isEmpty)
    project.answers("diagnostic", #""result":{"items":[]}"#)
    #expect(try project.diagnostics(project.top + "/tree/Packages/Core/Sources/A.swift", inside: inside).contains("no issues"))
}

@Test func aServerThatReadsNoMoreDoesNotHoldUpTheQuestion() throws {
    let project = Project()
    project.write("app/Packages/Core/Sources/A.swift", String(repeating: "// a long file\n", count: 40_000))
    // It answers until the index is ready, and then reads nothing.
    project.write("server.pl", """
        $| = 1;
        while (sysread(STDIN, my $chunk, 65536)) {
          while ($chunk =~ /"id":"(xcsym-\\d+)"/g) { my $body = "{\\"id\\":\\"$1\\",\\"result\\":{}}"; syswrite(STDOUT, "Content-Length: " . length($body) . "\\r\\n\\r\\n$body"); }
          sleep 60 if $chunk =~ /synchronize/; }
        """)
    let begun = Date()
    #expect(throws: Refusal.self) { try project.diagnostics("Packages/Core/Sources/A.swift") }
    #expect(Date().timeIntervalSince(begun) < 15)
}

@Test func aQuestionThatTheClientTakesBackEndsItsServer() throws {
    let project = Project(), asked = Mutex<Date?>(nil)
    project.write("app/Packages/Core/Sources/A.swift", "")
    project.write("busy", "") // the index is not ready
    // The time counts from the first look at whether the call is taken back: what comes before the server takes long in a full temporary folder.
    @Sendable func sinceAsked() -> TimeInterval { asked.withLock { $0 = $0 ?? Date(); return Date().timeIntervalSince($0!) } }
    #expect(throws: Refusal.self) { try Call.$isCancelled.withValue({ sinceAsked() > 0.5 }) { try project.diagnostics("Packages/Core/Sources/A.swift") } }
    #expect(sinceAsked() < 4)
}

@Test func aServerThatDoesNotEndIsStoppedOnceTheClientHasGone() throws {
    let null = open("/dev/null", O_WRONLY), client = Pipe()
    defer { close(null) }
    // It reads nothing either, and what the client sends is more than a pipe holds.
    Thread.detachNewThread {
        client.fileHandleForWriting.write(note("didOpen", "/A.swift", ["text": String(repeating: "a", count: 300_000)]))
        try? client.fileHandleForWriting.close()
    }
    let status = try relay(["/bin/sleep", "60"], settings: Project().settings(), input: client.fileHandleForReading.fileDescriptor, output: null, patience: 0.2, log: { _ in })
    #expect(status == 128 + SIGTERM)
}

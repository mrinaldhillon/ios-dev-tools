import Foundation
import Testing
@testable import LanguageServerKit
@testable import SymbolKit

/// Runs a program as Claude Code runs a hook: the event's JSON on standard input, what it prints and its exit status out.
func run(_ program: URL, _ arguments: [String], input: String = "", environment: [String: String] = [:]) throws -> (status: Int32, output: String) {
    let process = Process(), given = Pipe(), said = Pipe()
    process.executableURL = program
    process.arguments = arguments
    process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
    (process.standardInput, process.standardOutput, process.standardError) = (given, said, FileHandle.nullDevice)
    try process.run()
    try? given.fileHandleForWriting.write(contentsOf: Data(input.utf8)) // it may end before it has read all
    try? given.fileHandleForWriting.close()
    let output = said.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: output, as: UTF8.self))
}

/// What a hook adds to the conversation, and for which event; nil where it says nothing.
private func added(_ output: String) throws -> (event: String, text: String)? {
    guard !output.isEmpty else { return nil }
    let answer = try #require(try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: [String: String]])
    return try (#require(answer["hookSpecificOutput"]?["hookEventName"]), #require(answer["hookSpecificOutput"]?["additionalContext"]))
}

@Suite("The note at a session's and a subagent's start")
struct StartNoteTests {
    /// A folder of projects, with the indexes that are kept for them and the marks the search hook uses up.
    final class Lab {
        let top: URL

        init() throws {
            top = FixtureBuilder.temporaryRoot.resolvingSymlinksInPath().appendingPathComponent("xcsym-start-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: top.appendingPathComponent("temporary"), withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: top) }

        func make(_ paths: String...) throws {
            for path in paths {
                let place = top.appendingPathComponent(path)
                let isFolder = path.hasSuffix("/")
                try FileManager.default.createDirectory(at: isFolder ? place : place.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !isFolder { try Data("let one = 1\n".utf8).write(to: place) }
            }
        }

        /// An index of `project`, last written in the year `written`, or now.
        func index(_ project: String, written year: Int? = nil) throws {
            let folder = top.appendingPathComponent("home/" + project.replacing("/", with: "_"))
            let units = folder.appendingPathComponent("index-store/v5/units")
            try FileManager.default.createDirectory(at: units, withIntermediateDirectories: true)
            if let year {
                let date = try #require(Calendar.current.date(from: DateComponents(year: year, month: 2, day: 3, hour: 4, minute: 5)))
                for place in [units, units.deletingLastPathComponent(), units.deletingLastPathComponent().deletingLastPathComponent()] {
                    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: place.path)
                }
            }
            let state: [String: Any] = ["format": 1, "project": top.appendingPathComponent(project).path, "indexStorePath": folder.path + "/index-store"]
            try JSONSerialization.data(withJSONObject: state).write(to: folder.appendingPathComponent("state.json"))
        }

        func start(_ project: String, in folder: String? = nil, agent: String? = nil, session: String = "s-1", settings: [String: String] = [:]) throws -> (event: String, text: String)? {
            var input = ["session_id": session, "cwd": top.appendingPathComponent(folder ?? project).path, "hook_event_name": agent == nil ? "SessionStart" : "SubagentStart"]
            input["agent_id"] = agent
            let environment = ["CLAUDE_PROJECT_DIR": top.appendingPathComponent(project).path, "XCSYM_HOME": top.path + "/home", "TMPDIR": top.path + "/temporary"]
            let (status, output) = try run(builtProgram, ["hook", "start"], input: String(decoding: JSONSerialization.data(withJSONObject: input), as: UTF8.self),
                                           environment: environment.merging(settings) { $1 })
            #expect(status == 0)
            return try added(output)
        }

        var marks: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: top.path + "/temporary/xcsym-reminders")) ?? []).sorted() }
    }

    static let purpose = "[xcsym] The xcsym MCP tools answer from the project's index where a Swift or Objective-C symbol is declared (find_symbol) "
        + "and who uses it (find_references, with its usr). "

    @Test("it says what the tools are for and which files are newer than the index, at most five by name")
    func countsNewerFiles() throws {
        let lab = try Lab()
        try lab.make("App/App.xcodeproj/project.xcworkspace/", "App/.build/checkouts/Else/Else.swift")
        for number in 1...7 { try lab.make("App/Sources/File\(number).swift") }
        try lab.index("App/App.xcodeproj", written: 2001)
        let note = try #require(try lab.start("App"))
        #expect(note.event == "SessionStart")
        #expect(note.text == Self.purpose + "7 Swift file(s) newer than the index for App (last written 2001-02-03 04:05): "
            + "File1.swift, File2.swift, File3.swift, File4.swift, File5.swift, .... An answer names each such file, and what re-indexes it.")
    }

    @Test("an index that is up to date is said to be so, to a subagent too, and both are marked for the search hook")
    func saysThatNothingIsNewer() throws {
        let lab = try Lab()
        try lab.make("App/App.xcworkspace/", "App/App.xcodeproj/", "App/Sources/One.swift")
        try lab.index("App/App.xcodeproj")
        let session = try #require(try lab.start("App")), subagent = try #require(try lab.start("App", agent: "a1"))
        #expect(session.text.hasPrefix(Self.purpose + "Index for App: no Swift file is newer than its last write ("))
        #expect(subagent.event == "SubagentStart" && subagent.text == session.text)
        #expect(lab.marks == ["s-1", "s-1.a1"])
        _ = try lab.start("App", session: "../../s-2")
        #expect(lab.marks == ["s-1", "s-1.a1"])
    }

    @Test("without an index it names no tool, says whether one is being made, and takes the mark away")
    func saysThatThereIsNone() throws {
        let lab = try Lab()
        try lab.make("App/App.xcodeproj/project.xcworkspace/", "App/Sources/", "temporary/xcsym-reminders/s-1/")
        let made = try #require(try lab.start("App")).text
        #expect(made == "[xcsym] No index of App yet, which the xcsym MCP tools need. This session's server is making one, which takes minutes the first time.")
        let none = "[xcsym] No Xcode index found for App, which the xcsym MCP tools need. Xcode writes one while the project is open there, and on a build."
        // The server keeps the index of the folder the session started in, where there is no project.
        #expect(try lab.start("App/Sources")?.text == none)
        #expect(lab.marks.isEmpty)
    }

    @Test("a package is told of as a project is, also several in a repository")
    func speaksOfPackages() throws {
        let lab = try Lab()
        try lab.make("Kit/Package.swift", "Kit/Sources/One.swift", "repo/Packages/Core/Package.swift", "repo/Packages/Core/Sources/Two.swift")
        try "// swift-tools-version: 6.0\n".write(to: lab.top.appendingPathComponent("Kit/Package.swift"), atomically: true, encoding: .utf8)
        try "// swift-tools-version: 6.0\n".write(to: lab.top.appendingPathComponent("repo/Packages/Core/Package.swift"), atomically: true, encoding: .utf8)
        #expect(runCommand("/usr/bin/git", args: ["init", "-q", lab.top.path + "/repo"]) != nil)
        for name in ["Kit", "repo"] {
            #expect(try lab.start(name)?.text == "[xcsym] The xcsym MCP tools answer from an index where a Swift or Objective-C symbol is declared (find_symbol) "
                + "and who uses it (find_references, with its usr). \(name) is not indexed yet: the first question starts that, and its answer says when to ask again.")
        }
        #expect(lab.marks.isEmpty)
        try lab.make("Kit/.build/index-build/arm64-apple-macosx/debug/index/store/v5/units/")
        #expect(try lab.start("Kit")?.text.hasPrefix(Self.purpose) == true)
        #expect(lab.marks == ["s-1"])
    }

    @Test("it says nothing of a folder beside the project, and what lies above the repository")
    func staysSilent() throws {
        let lab = try Lab()
        try lab.make("Kit/Package.swift", "App/App.xcodeproj/", "Tool/Main.swift", "Other.xcworkspace/", "Kit/.git/", "Own/.git/", "Own/Main.swift")
        try lab.index("App/App.xcodeproj", written: 2001)
        #expect(try lab.start("Own") == nil)
        try FileManager.default.removeItem(at: lab.top.appendingPathComponent("Other.xcworkspace"))
        #expect(try lab.start("Tool") == nil)
    }

    @Test("an agent in a git worktree is told of that worktree's index")
    func followsAWorktree() throws {
        let lab = try Lab()
        try lab.make("repo/ios/App.xcodeproj/project.pbxproj", "repo/ios/Sources/One.swift")
        let repository = lab.top.path + "/repo", tree = "repo/.claude/worktrees/agent-1"
        for words in [["init", "-q"], ["add", "ios"], ["commit", "-q", "-m", "start"], ["worktree", "add", "-q", lab.top.path + "/" + tree, "-b", "agent-1"]] {
            let git = ["-C", repository, "-c", "user.name=test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false"]
            #expect(try run(URL(filePath: "/usr/bin/git"), git + words).status == 0)
        }
        try lab.index("repo/ios/App.xcodeproj", written: 2001)
        try lab.index(tree + "/ios/App.xcodeproj", written: 2002)
        for (folder, year) in [(tree, "2002"), (tree + "/ios/Sources", "2002"), ("repo/ios/Sources", "2001"), ("temporary", "2001")] {
            let text = try #require(try lab.start("repo/ios", in: folder, agent: "a1")).text
            #expect(text.contains("1 Swift file(s) newer than the index for App (last written \(year)-"), "in \(folder)")
        }
    }
}

@Suite("xcsym status")
struct StatusCommandTests {
    @Test("it says which program runs, and of a project's index what the MCP tool says")
    func saysWhatTheToolSays() async throws {
        let package = try FixtureBuilder.copyCanaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        try FileManager.default.createDirectory(at: package.appendingPathComponent("App.xcodeproj"), withIntermediateDirectories: true)
        let built = try FixtureBuilder.buildSPMIndex(packagePath: package, sourceDir: package, reuseScratch: nil)
        let home = package.path + "/home"
        try FileManager.default.createDirectory(atPath: home + "/App-1-mac", withIntermediateDirectories: true)
        let project = package.resolvingSymlinksInPath().path + "/App.xcodeproj"
        try JSONSerialization.data(withJSONObject: ["format": 1, "project": project, "indexStorePath": built.storePath] as [String: Any])
            .write(to: URL(filePath: home + "/App-1-mac/state.json"))

        let (status, output) = try run(builtProgram, ["status", package.path], environment: ["XCSYM_HOME": home])
        #expect(status == 0)
        #expect(output.hasPrefix("program: xcsym "))
        let asked = await Dispatcher.handle(name: "status", arguments: ["projectPath": project], processor: RequestProcessor(keptFolder: home))
        #expect(!asked.isError && asked.text.contains(built.storePath))
        #expect(output.contains("\n\nindex of \(project)\n" + asked.text))
    }

    @Test("a project without an index is told why")
    func saysWhyThereIsNone() throws {
        let lab = try StartNoteTests.Lab()
        try lab.make("App/App.xcodeproj/")
        let output = try run(builtProgram, ["status", lab.top.path + "/App"], environment: ["XCSYM_HOME": lab.top.path + "/home"]).output
        #expect(output.contains("/App.xcodeproj\nError: No DerivedData folder found for 'App' under "))
    }
}

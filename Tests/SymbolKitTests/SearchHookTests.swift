import Foundation
import Testing

/// hooks/pre-grep.sh names the symbol tools when Claude is about to search a project's Swift or Objective-C source for a symbol, and
/// stays silent for every other search.
@Suite("The hook before a text search")
struct SearchHookTests {
    private static let hook = repository.appending(path: "plugins/xcsym/hooks/pre-grep.sh").path

    /// What the hook adds before a tool's call, "" for nothing. `marked`: the start hook found an index for this session.
    private func asked(_ tool: [String: Any], argument: String?, marked: Bool = true, folder: URL? = nil, session: String = "s1", agent: String? = nil) throws -> String {
        let own = FixtureBuilder.temporaryRoot.appendingPathComponent("xcsym-search-\(UUID().uuidString)")
        let place = folder ?? own
        defer { try? FileManager.default.removeItem(at: own) }
        if marked { try FileManager.default.createDirectory(at: place.appendingPathComponent("xcsym-reminders/s1"), withIntermediateDirectories: true) }
        var input: [String: Any] = ["session_id": session, "hook_event_name": "PreToolUse", "tool_name": argument == nil ? "Grep" : "Bash", "tool_input": tool]
        input["agent_id"] = agent
        let (status, output) = try run(URL(filePath: "/bin/bash"), [Self.hook] + (argument.map { [$0] } ?? []),
                                       input: String(decoding: JSONSerialization.data(withJSONObject: input), as: UTF8.self), environment: ["TMPDIR": place.path])
        #expect(status == 0)
        guard !output.isEmpty else { return "" }
        let answer = try #require(try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: [String: String]])
        #expect(answer["hookSpecificOutput"]?["hookEventName"] == "PreToolUse")
        return try #require(answer["hookSpecificOutput"]?["additionalContext"])
    }

    @Test("a shell search for a symbol across the project's Swift gets the note with its name", arguments: [
        ("grep", "grep -rn 'func refresh' --include='*.swift' .", "refresh"),
        ("grep", #"grep -rn "struct UnitTable" Sources"#, "UnitTable"),
        ("grep", #"grep -rnE "(class|struct|actor)\s+SessionStore\b" --include=*.swift App"#, "SessionStore"),
        ("grep", #"grep -rn "UnitReader" Packages/Core/Sources App"#, "UnitReader"),
        ("grep", #"grep -rn "\.fetchUser(" --include="*.swift" ."#, "fetchUser"),
        ("grep", #"grep -n "UnitReader\|UnitTable" Sources/Index/*.swift"#, "UnitReader, UnitTable"),
        ("grep", "cd /made/up && LC_ALL=C grep -rn -A 3 -e fetchUser --include=*.swift . 2>/dev/null | head -20", "fetchUser"),
        ("grep", #"grep -rn "Session\.current" Tests"#, "Session.current"),
        ("grep", #"grep -rn "fetchUserWithID" --include="*.m" ."#, "fetchUserWithID"),
        ("grep", #"grep -rn "public func remove\|func remove(" Sources"#, "remove"),
        ("rg", "rg -n 'UnitReader|UnitTable|unitNames|reload' -g '*.swift' App Packages", "UnitReader, UnitTable, unitNames"),
        ("rg", #"rg --type swift "extension SessionStore""#, "SessionStore"),
        ("rg", "rg -tswift SessionStore", "SessionStore"),
        ("git-grep", "git grep -n 'protocol Loading' -- '*.swift'", "Loading"),
        ("grep", "grep -rn -e UnitReader -e 'could not' Sources", "UnitReader"),
        ("grep", "grep -rnE '(delete|remove)User' Sources", "deleteUser, removeUser"),
        ("grep", #"grep -rn 'fetch\(User\|Account\)' Sources"#, "fetchUser, fetchAccount"),
        ("rg", #"rg -n '(func|var) (refresh|reload)\b' -g '*.swift'"#, "refresh, reload"),
        ("grep", "grep -rnE '(public |private )?static func (load|save)' Sources", "load, save"),
        ("grep", "grep -rn 'fetchUser(id:' --include='*.swift' .", "fetchUser"),
        ("grep", "grep -rn 'let user = ' Sources", "user"),
        ("rg", "rg --color never -n UnitReader -g '*.swift'", "UnitReader"),
        ("grep", "# where's UnitReader used\ngrep -rn UnitReader Sources # it's here", "UnitReader"),
        ("grep", "grep -rn UnitReader Sources; rg TODO Sources", "UnitReader"),
        ("grep", "python3 - <<'EOF'\nprint(\"don't grep -rn UnitTable Sources\")\nEOF\ngrep -rn 'func refresh' Sources", "refresh"),
        ("grep", "read -r a <<<\"$line\"; read -r b <<<word\ngrep -rn UnitReader Sources", "UnitReader"),
    ])
    func speaks(tool: String, command: String, names: String) throws {
        #expect(try asked(["command": command], argument: tool).contains("looks for a symbol (\(names))."))
    }

    @Test("any other shell search gets nothing", arguments: [
        // No symbol by its form.
        ("grep", #"grep -rn "TODO: SessionStore" --include=*.swift ."#), ("grep", #"grep -rn "could not be read" --include="*.swift" ."#),
        ("grep", #"grep -rn "@Test" Tests"#), ("grep", #"grep -rn "^import SwiftUI" --include=*.swift ."#), ("grep", #"grep -rn "refresh" --include=*.swift ."#),
        ("rg", "rg -n 'Session.swift' -g '*.swift' ."), ("rg", "rg --files -g '*.swift' UnitReader"), ("grep", "grep -rn 'let the user' Sources"),
        ("grep", "grep -rn 'class name' Sources"), ("grep", "grep -rnE '(delete|remove) button' Sources"), ("grep", #"grep -rn '\w*Reader' Sources"#),
        // Code of the past, which the index does not hold.
        ("git-grep", "git grep -n UnitReader 92415245a70e -- Sources"), ("git-grep", "git grep -n UnitReader HEAD~3 Sources"),
        // Not across the project's Swift.
        ("grep", #"grep -n "func refresh" Sources/Index/Queries.swift"#), ("grep", #"swift build 2>&1 | grep -E "UnitReader|Sources/.*\.swift:[0-9]+: error""#),
        ("grep", #"grep -rn "UnitReader" docs README.md"#), ("grep", #"grep -rn "UnitReader" --include="*.md" Sources"#),
        ("rg", "rg UnitReader -g '!*.swift'"), ("grep", #"grep -rn "UnitReader" --include="*.h" ."#), ("grep", "grep -v UnitReader Sources/*.swift"),
        // Another command's, which has a start of its own, and text that is no command.
        ("rg", "grep -rn UnitReader Sources; rg TODO Sources"), ("grep", "echo 'grep -rn UnitReader Sources'"),
        ("grep", "cat > search.sh <<'EOF'\ngrep -rn UnitReader Sources\nEOF"),
    ])
    func staysSilent(tool: String, command: String) throws {
        #expect(try asked(["command": command], argument: tool) == "")
    }

    @Test("the Grep tool's own fields are read", arguments: [
        (["pattern": "UnitReader", "glob": "*.swift"], true), (["pattern": "func refresh", "type": "swift"], true), (["pattern": "UnitReader", "path": "Sources/App"], true),
        (["pattern": "UnitReader", "glob": "*.{h,m,swift}"], true), (["pattern": "UnitReader", "glob": "**/*.SWIFT"], true),
        (["pattern": "TODO", "glob": "*.swift"], false), (["pattern": "UnitReader", "glob": "*.{md,json}", "path": "Sources"], false),
        (["pattern": "UnitReader", "glob": "*.h"], false), (["pattern": "UnitReader", "path": "Sources/App/View.swift"], false),
    ] as [([String: String], Bool)])
    func readsTheGrepTool(fields: [String: String], speaks: Bool) throws {
        #expect(try asked(fields, argument: nil).isEmpty != speaks)
    }

    @Test("it speaks once for each session and each subagent, and only where the start hook found an index")
    func speaksOnce() throws {
        let folder = FixtureBuilder.temporaryRoot.appendingPathComponent("xcsym-search-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let search = ["command": "grep -rn UnitReader Sources"]
        func ask(session: String = "s1", agent: String? = nil, _ tool: [String: Any]? = nil) throws -> Bool {
            try !asked(tool ?? search, argument: "grep", marked: false, folder: folder, session: session, agent: agent).isEmpty
        }
        #expect(try !ask())
        for mark in ["s1", "s1.a1"] { try FileManager.default.createDirectory(at: folder.appendingPathComponent("xcsym-reminders/" + mark), withIntermediateDirectories: true) }
        #expect(try !ask(["command": "grep -rn TODO Sources"])) // which does not use up the note
        #expect(try ask())
        #expect(try !ask())
        #expect(try ask(agent: "a1"))
        #expect(try !ask(agent: "a1"))
        #expect(try !ask(agent: "a2"))
        #expect(try !ask(session: "../s1"))
    }

    @Test("input that is no JSON is passed over", arguments: ["", "{not valid json, Sources UnitReader *.swift"])
    func passesOver(input: String) throws {
        let (status, output) = try run(URL(filePath: "/bin/bash"), [Self.hook], input: input)
        #expect(status == 0 && output.isEmpty)
    }
}

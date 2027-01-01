import Foundation
import Testing
import ToolKit
@testable import XcodeKit

private func refusal(_ body: () throws -> Any) -> String {
    do { return "no refusal: \(try body())" } catch { return "\(error)" }
}

// MARK: which workspace is this project's

@Test func theRootsOneWorkspaceIsChosenBeforeItsProject() {
    let mac = Mac()
    mac.make("app/.git"); mac.make("app/App.xcodeproj"); mac.make("app/App.xcworkspace")
    #expect(findWorkspace(from: mac.top + "/app", environment: [:]) == mac.top + "/app/App.xcworkspace")
    #expect(findWorkspace(from: mac.make("app/Sources/Deep"), environment: [:]) == mac.top + "/app/App.xcworkspace")
}

@Test func twoProjectsAtTheRootChooseNone() {
    let mac = Mac()
    mac.make("app/.git"); mac.make("app/One.xcodeproj"); mac.make("app/Two.xcodeproj"); mac.write("app/Package.swift")
    #expect(findWorkspace(from: mac.top + "/app", environment: [:]) == nil)
}

// MARK: the guard

private func call(_ tool: String, in folder: String, _ input: [String: Any] = [:]) -> [String: Any] {
    ["tool_name": tool, "cwd": folder, "tool_input": input]
}

@Test func aCallThatNamesNoWorkspaceGetsThisProjects() throws {
    let mac = Mac()
    let project = mac.project()
    try FileManager.default.createSymbolicLink(atPath: mac.top + "/alias", withDestinationPath: mac.top + "/app")
    mac.spelling = { $0.replacingOccurrences(of: mac.top + "/app", with: mac.top + "/alias") }
    mac.serviceOpens(project)
    let decision = mac.tools.guardDecision(call("mcp__plugin_xcode-bridge_xcode__BuildProject", in: mac.top + "/app/Sources", ["scheme": "App"]))
    #expect(decision?["updatedInput"] as? [String: String] == ["scheme": "App", "workspaceIdentifier": "workspace-1"])
    #expect(decision?["permissionDecision"] == nil)
    // The server may be named by a user as well as by a plugin.
    #expect(mac.tools.guardDecision(call("mcp__xcode__XcodeListSchemes", in: mac.top + "/app"))?["updatedInput"] != nil)
}

@Test func aToolThatOnlyReadsIsAllowedOnThePluginsOwnServer() {
    let mac = Mac()
    mac.serviceOpens(mac.project())
    func asked(_ tool: String, in folder: String = "app") -> [String: Any]? { mac.tools.guardDecision(call(tool, in: mac.make(folder))) }
    let schemes = asked("mcp__plugin_xcode-bridge_xcode__XcodeListSchemes")
    #expect(schemes?["permissionDecision"] as? String == "allow" && schemes?["updatedInput"] != nil)
    #expect(asked("mcp__plugin_xcode-bridge_xcode__DocumentationSearch", in: "notes/.git")?["permissionDecision"] as? String == "allow")
    // Another server of that name is the user's own, and a tool that changes something is asked about.
    #expect(asked("mcp__xcode__XcodeListSchemes")?["permissionDecision"] == nil)
    #expect(asked("mcp__plugin_xcode-bridge_xcode__BuildProject")?["permissionDecision"] == nil)
    // What the guard refuses stays refused.
    #expect(mac.tools.guardDecision(call("mcp__plugin_xcode-bridge_xcode__XcodeListSchemes", in: mac.top + "/app", ["workspaceIdentifier": "windowtab-1"]))?["permissionDecision"] as? String == "deny")
}

@Test func aCallTheGuardHasNoBusinessWithIsLeftAlone() {
    let mac = Mac()
    let project = mac.project()
    let own = mac.serviceOpens(project)
    let tools = mac.tools
    #expect(tools.guardDecision(call("mcp__xcode__DocumentationSearch", in: mac.top + "/app", ["query": "x"])) == nil)
    #expect(tools.guardDecision(call("mcp__other__BuildProject", in: mac.top + "/app")) == nil)
    #expect(tools.guardDecision(call("mcp__xcode__XcodeCloseWorkspace", in: mac.top + "/app")) == nil)
    #expect(tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app", ["workspaceIdentifier": own])) == nil)
    #expect(tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app", ["workspaceIdentifier": mac.top + "/app/Other.xcodeproj"])) == nil)
    // A folder with no workspace is not an Xcode project: nothing is touched.
    #expect(tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.make("notes/.git"))) == nil)
}

@Test func aCallThatNamesAnotherProjectsWorkspaceIsRefused() {
    let mac = Mac()
    mac.serviceOpens(mac.project())
    let other = mac.serviceOpens(mac.project("other"))
    for value in [other, mac.top + "/other/App.xcodeproj"] {
        let decision = mac.tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app", ["workspaceIdentifier": value]))
        #expect(decision?["permissionDecision"] as? String == "deny")
        #expect(decision?["permissionDecisionReason"] as? String == "workspaceIdentifier names \(mac.top)/other/App.xcodeproj, which is "
            + "outside this project (\(mac.top)/app). This project's workspace is \(mac.top)/app/App.xcodeproj. Leave "
            + "workspaceIdentifier out, and this project's workspace is filled in.")
    }
}

@Test func aWorkspaceTheServiceHasNotOpenedIsOpenedAndTheCallRefusedMeanwhile() {
    let mac = Mac()
    let project = mac.project()
    let decision = mac.tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app"))
    #expect(decision?["permissionDecision"] as? String == "deny")
    #expect((decision?["permissionDecisionReason"] as? String)?.hasSuffix(
        "Repeat this exact call in about 40 seconds, leaving workspaceIdentifier out; the result of the open is in \(mac.top)/state/opening.last.") == true)
    #expect(mac.opening == [project])
}

@Test func aGuardThatFailsItselfNeverBlocksTheCall() throws {
    let mac = Mac()
    let project = mac.project()
    mac.bridgeWorks = false
    // It cannot learn which tools take a workspace: no opinion, and the reason is in its log.
    #expect(mac.tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app")) == nil)
    #expect(try String(contentsOfFile: mac.top + "/state/guard.log", encoding: .utf8).contains("error: the bridge is down"))
    // It knows the tools and cannot ask what is open: the session's own spelling is filled in.
    mac.bridgeWorks = true
    mac.serviceOpens(mac.project("other"))
    _ = mac.tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/other"))
    mac.bridgeWorks = false
    #expect(mac.tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app"))?["updatedInput"] as? [String: String]
        == ["workspaceIdentifier": project])
    mac.environment["IOS_XCODE_GUARD"] = "0"
    #expect(mac.tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app")) == nil)
}

// MARK: opening a workspace

@Test func openWaitsUntilTheWorkspaceAnswersAndRemembersIt() throws {
    let mac = Mac()
    let project = mac.project()
    mac.coldCalls = 2
    var told: [String] = []
    let opened = try mac.tools.open(project) { told.append($0) }
    #expect(opened.identifier == "workspace-1" && opened.path == project)
    #expect(told.count == 2)  // listed, then what the calls that came too early were told, once
    #expect(mac.tools.remembered() == ["workspace-1": project])
    #expect(mac.tools.rememberedScopedTools() == ["BuildProject", "XcodeListSchemes", "XcodeCloseWorkspace"])
}

@Test func closeTakesAWorkspaceOutOfTheService() throws {
    let mac = Mac()
    let project = mac.project()
    mac.serviceOpens(project)
    mac.serviceOpens(mac.project("other"))
    #expect(try mac.tools.close(project) == "closed \(project) in Xcode's service")
    #expect(mac.open.values.sorted() == [mac.top + "/other/App.xcodeproj"])
    #expect(try mac.tools.close(project) == "\(project) is not open in Xcode's service")
}

@Test func aWorkspaceOpenInXcodeIsLeftToXcode() throws {
    let mac = Mac()
    let project = mac.project()
    let held = mac.serviceOpens(project)  // a copy from before Xcode.app opened it, which no longer works
    mac.tools.remember([held: project, "windowtab-2": mac.project("other")])
    mac.windows = ["windowtab-1": project]
    #expect(refusal { try mac.tools.open(project, timeout: 5) }.hasPrefix("\(project) is open in Xcode.app"))
    // However the call names it, and whichever project's window it names.
    for value in ["", project, held, "windowtab-1", "windowtab-2"] {
        let decision = mac.tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app", ["workspaceIdentifier": value]))
        #expect(decision?["permissionDecision"] as? String == "deny", "\(value)")
    }
    #expect(mac.opening.isEmpty)
    #expect(mac.tools.status(in: mac.top + "/app").contains("open in Xcode.app: yes"))
    // Closing takes the workspace out of the service only: the window is the user's.
    _ = try mac.tools.close(project)
    #expect(mac.windows.count == 1 && mac.open.isEmpty)
    mac.windows = [:]
    #expect(try mac.tools.open(project, timeout: 5).identifier == "workspace-1")
}

@Test func thisProjectsPathOrAnIdentifierThatNamesNothingIsExchangedForTheCurrentOne() {
    let mac = Mac()
    let project = mac.project()
    let current = mac.serviceOpens(project)
    mac.tools.remember(["workspace-9": project])  // the service has been started again since
    // Apple's description of the argument says "e.g. workspace1", and a session that has asked for no list passes that.
    for value in [project, "workspace-9", "workspace1"] {
        let decision = mac.tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app", ["workspaceIdentifier": value]))
        #expect((decision?["updatedInput"] as? [String: Any])?["workspaceIdentifier"] as? String == current)
    }
    #expect(mac.tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app", ["workspaceIdentifier": current])) == nil)
}

@Test func anotherProjectIsRefusedHoweverItsPathIsWritten() {
    let mac = Mac()
    mac.serviceOpens(mac.project())
    let other = mac.project("other")
    for value in [other, "file://" + other, "../other/" + other.split(separator: "/").last!] {
        #expect(mac.tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app", ["workspaceIdentifier": value]))?["permissionDecision"] as? String == "deny", "\(value)")
    }
    // An invented name goes to this project, and the agent is told so.
    let invented = mac.tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app", ["workspaceIdentifier": "workspace1"]))
    #expect((invented?["additionalContext"] as? String)?.contains("went to this project's workspace") == true)
}

@Test func restartNamesTheOtherProjectsItClosed() throws {
    let mac = Mac()
    let project = mac.project(), other = mac.project("other")
    mac.serviceOpens(project)
    mac.serviceOpens(other)
    #expect(try mac.tools.restart(project, timeout: 5).closed == [other])
    #expect(Array(mac.open.values) == [project])
    // Nothing is stopped for a workspace the service cannot open afterwards.
    mac.windows = ["windowtab-1": project]
    #expect(refusal { try mac.tools.restart(project, timeout: 5) }.contains("is open in Xcode.app"))
    #expect(mac.open.count == 1)
    // Its own open failing does not hide what it closed.
    mac.windows = [:]
    mac.serviceOpens(other)
    mac.slowOpens = 1000
    #expect(refusal { try mac.tools.restart(project, timeout: 0) }.contains(other))
}

@Test func openingWhatWouldBreakTheWorkspaceIsRefused() {
    let mac = Mac()
    let workspace = mac.packageWorkspace(), folder = mac.top + "/kit"
    func decision(_ path: String) -> String? {
        mac.tools.guardDecision(call("mcp__xcode__XcodeOpenWorkspace", in: folder, ["path": path]))?["permissionDecision"] as? String
    }
    #expect(decision(folder) == "deny")
    #expect(decision(folder + "/.swiftpm/xcode/package.xcworkspace") == "deny")
    #expect(decision(workspace) == nil)
    #expect(decision(mac.project("other")) == nil)
    mac.windows = ["windowtab-1": workspace]
    #expect(decision(workspace) == "deny")
}

// MARK: Apple's skills

/// A made-up Xcode's skills, and the Mac that has them.
private func macWithSkills() -> Mac {
    let mac = Mac()
    mac.write("payload/skills/alpha/SKILL.md", "alpha, first")
    mac.write("payload/skills/alpha/notes/more.md", "more")
    mac.write("payload/skills/beta/SKILL.md", "beta")
    mac.payload = mac.top + "/payload\n"
    return mac
}

@Test func aSkillIsCopiedWithTheBuildItCameFrom() throws {
    let mac = macWithSkills()
    #expect(try mac.tools.skillsInstall(["alpha"]) == "installed 1 from Xcode 99A1 in \(mac.top)/home/.claude/skills: alpha\nA new session loads them by name.")
    #expect(mac.exists("home/.claude/skills/alpha/notes/more.md"))
    #expect(try mac.tools.skillsList() == """
        Xcode 99A1 has these skills (installed ones name the build they were copied from):
          alpha  installed (99A1)
          beta
        """)
    #expect(try mac.tools.skillPath("beta") == mac.top + "/payload/skills/beta/SKILL.md")
    #expect(try mac.tools.skillsInstallAll().hasPrefix("installed 2 from Xcode 99A1"))
}

@Test func aSkillOfTheUsersOwnIsNeverTouched() throws {
    let mac = macWithSkills()
    mac.write("home/.claude/skills/beta/SKILL.md", "my own beta")
    #expect(refusal { try mac.tools.skillsInstall(["alpha", "beta"]) }.hasSuffix("it is left alone, and nothing was installed"))
    #expect(!mac.exists("home/.claude/skills/alpha"))
    #expect(refusal { try mac.tools.skillsRemove(["beta"]) }.hasSuffix("it is left alone, and nothing was removed"))
    #expect(try String(contentsOfFile: mac.top + "/home/.claude/skills/beta/SKILL.md", encoding: .utf8) == "my own beta")
    #expect(refusal { try mac.tools.skillsInstall(["../alpha"]) } == "\"../alpha\" is not a skill's name")
    #expect(refusal { try mac.tools.skillsInstall(["gamma"]) } == "Xcode has no skill \"gamma\": `ios-xcode skills list` names them")
}

@Test func refreshCopiesAgainAndKeepsWhatXcodeNoLongerHas() throws {
    let mac = macWithSkills()
    _ = try mac.tools.skillsInstallAll()
    mac.write("payload/skills/alpha/SKILL.md", "alpha, second")
    try FileManager.default.removeItem(atPath: mac.top + "/payload/skills/beta")
    #expect(try mac.tools.skillsRefresh() == "refreshed 1 from Xcode 99A1 in \(mac.top)/home/.claude/skills\nXcode 99A1 no longer has, and these were kept: beta")
    #expect(try String(contentsOfFile: mac.top + "/home/.claude/skills/alpha/SKILL.md", encoding: .utf8) == "alpha, second")
    #expect(try mac.tools.skillsRemove(["beta", "gamma"]) == "beta: removed\ngamma: not installed")
    #expect(!mac.exists("home/.claude/skills/beta"))
}

@Test func skillsNeedXcodesPayloadAndStayOutOfXcodesOwnAgent() throws {
    let mac = macWithSkills()
    mac.environment["CLAUDE_CONFIG_DIR"] = mac.top + "/home/Library/Developer/Xcode/CodingAssistant/ClaudeAgentConfig/"
    #expect(refusal { try mac.tools.skillsInstall(["alpha"]) } == "this is the home of Xcode's own agent, where Xcode's skills are always available")
    mac.environment["CLAUDE_CONFIG_DIR"] = mac.top + "/elsewhere"
    #expect(try mac.tools.skillsInstall(["alpha"]).hasPrefix("installed 1 from Xcode 99A1 in \(mac.top)/elsewhere/skills"))
    #expect(mac.exists("elsewhere/skills/alpha/SKILL.md"))
    mac.payload = nil
    #expect(refusal { try mac.tools.skillsList() }.hasPrefix("Xcode gave no skills: `xcrun agent plugin path --plugin-format claude` needs"))
}

// MARK: one screen of status

@Test func statusNamesEachFaultWithItsFix() {
    let mac = Mac()
    let project = mac.project()
    mac.enabled = false
    mac.pids = []
    #expect(mac.tools.status(in: mac.top + "/app") == """
        Xcode: build 99A1, at \(mac.top)/Xcode.app/Contents/Developer
        headless mode: off. Fix, once, in a terminal: sudo xcrun mcp-server enable
        service: not running. It starts with the first session, or with: ios-xcode open
        this project's workspace: \(project)
        open in the service: no. Fix: ios-xcode open
        guard: on; it asks the bridge which tools take a workspace at its first call
        Xcode's skills installed: 0
        state: \(mac.top)/state
        """)
    #expect(mac.tools.status(in: mac.make("notes/.git")).contains("this project's workspace: none found at \(mac.top)/notes, nor"))
}

// MARK: what a review found (2026-12-27)

@Test func aLinkOfTheUsersOwnIsNotReplacedBySkillsInstall() throws {
    let mac = Mac()
    mac.write("payload/skills/alpha/SKILL.md", "alpha")
    mac.payload = mac.top + "/payload\n"
    mac.make("home/.claude/skills")
    try FileManager.default.createSymbolicLink(atPath: mac.top + "/home/.claude/skills/alpha", withDestinationPath: "/Volumes/Gone/alpha")
    #expect(refusal { try mac.tools.skillsInstall(["alpha"]) }.hasSuffix("it is left alone, and nothing was installed"))
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: mac.top + "/home/.claude/skills/alpha") == "/Volumes/Gone/alpha")
}

@Test func aWorktreeInsideTheCheckoutIsAnotherProject() {
    let mac = Mac()
    mac.serviceOpens(mac.project())
    mac.write("app/trees/one/.git", "gitdir: \(mac.top)/app/.git/worktrees/one\n")
    let tree = mac.make("app/trees/one/App.xcodeproj")
    mac.write("app/Vendor/lib/.git", "gitdir: ../../.git/modules/lib\n")
    let module = mac.make("app/Vendor/lib/Lib.xcodeproj")
    #expect(mac.tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app", ["workspaceIdentifier": tree]))?["permissionDecision"] as? String == "deny")
    // A submodule is part of its checkout: naming its project from there is legitimate.
    #expect(mac.tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app", ["workspaceIdentifier": module])) == nil)
}

// MARK: what the plugin adds to the bridge's introduction

@Test func theBridgesReadingToolsAreMarkedAndItsInstructionsSayWhatThePluginDoes() throws {
    let apples = [
        #"{"id":1,"jsonrpc":"2.0","result":{"serverInfo":{"name":"xcode-tools"},"instructions":"Projects must be opened first."}}"#,
        #"{"id":2,"jsonrpc":"2.0","result":{"tools":[{"name":"DocumentationSearch","inputSchema":{},"_meta":{"anthropic/alwaysLoad":true}},{"name":"XcodeRM","inputSchema":{}},{"name":"XcodeOpenWorkspace","inputSchema":{},"_meta":{"anthropic/alwaysLoad":true}},{"name":"GetBuildLog","inputSchema":{},"description":"you MUST activate the `xcode-integration:log` skill","annotations":{"readOnlyHint":false,"title":"Log"}}]}}"#,
        #"{"id":3,"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"a page on \"inputSchema\" and a/b"}]}}"#,
        "no JSON, \"inputSchema\"",
    ]
    let from = Pipe(), to = Pipe()
    // In two pieces, cut inside a message, and with no line end after the last.
    let sent = Data(apples.joined(separator: "\n").utf8)
    Thread.detachNewThread {
        from.fileHandleForWriting.write(sent.prefix(200)); usleep(50_000); from.fileHandleForWriting.write(sent.dropFirst(200))
        try? from.fileHandleForWriting.close()
    }
    relay(from: from.fileHandleForReading, to: to.fileHandleForWriting, adding: bridgeInstructions(opens: true), opens: true)
    try to.fileHandleForWriting.close()
    let got = String(decoding: to.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).components(separatedBy: "\n")
    func result(_ line: String) throws -> [String: Any] {
        try #require((try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?["result"] as? [String: Any])
    }
    #expect(got.count == 4)
    #expect((try result(got[0])["instructions"] as? String)?.hasPrefix("Projects must be opened first. This plugin opens the project for you") == true)
    let marks = try #require(try result(got[1])["tools"] as? [[String: Any]]).map { $0["annotations"] as? [String: Any] }
    #expect(marks[0]?["readOnlyHint"] as? Bool == true)
    #expect(marks[1] == nil)
    #expect(marks[3]?["readOnlyHint"] as? Bool == false && marks[3]?["title"] as? String == "Log")
    // The plugin opens the project, so the tool that opens one is found on request and not sent with every session.
    let loaded = try #require(try result(got[1])["tools"] as? [[String: Any]]).map { ($0["_meta"] as? [String: Any])?["anthropic/alwaysLoad"] as? Bool }
    #expect(loaded[0] == true && loaded[2] == nil)
    #expect(got[1].contains("you MUST activate the `log` skill"))
    // Every other message comes through untouched, to the byte.
    #expect(Array(got[2...]) == Array(apples[2...]))
    // Where nothing opens a project and fills it in, Apple's sentence is the one that holds.
    #expect(!bridgeInstructions(opens: false).contains("workspace"))
    let bare = try result(String(decoding: introduced(Data(apples[0].utf8), adding: nil), as: UTF8.self))
    #expect(bare["instructions"] as? String == "Projects must be opened first.")
}

// MARK: Apple's prompt at the start of a session

private let template = """
    ## Xcode

    You are currently being called from inside Xcode. Prefer tools from the "xcode-tools" MCP server.

    {% if MCPTool_DocumentationSearch %}
    ## Apple Developer Documentation

    Use the `DocumentationSearch` MCP command from "xcode-tools".

    {% endif %}
    ## Build Commands

    Use the `BuildProject` MCP command from "xcode-tools" to build the project.

    ## Markdown Tables

    Use pipes.

    ## Validating your work

    {% if MCPTool_BuildProject %}
    - `BuildProject` - Build the project in Xcode.
    {% endif %}{% if MCPTool_XcodeRead %}
    - `XcodeRead` - Read a file.
    {% endif %}
    """

private func start(_ mac: Mac, _ event: String = "SessionStart", source: String = "startup", agent: String? = nil, in folder: String? = nil) -> String? {
    var call: [String: Any] = ["hook_event_name": event, "cwd": folder ?? mac.top + "/app", "source": source]
    call["agent_type"] = agent
    return mac.tools.promptAtStart(call)?["additionalContext"] as? String
}

@Test func aSessionInAnXcodeProjectIsGivenApplesSectionsThatHoldInATerminal() throws {
    let mac = Mac()
    _ = mac.project()
    mac.write("Xcode.app/Contents/PlugIns/IDEIntelligenceChat.framework/Resources/AgentSystemPromptAddition.idechatprompttemplate", template)
    try JSONSerialization.data(withJSONObject: ["BuildProject"]).write(to: URL(fileURLWithPath: mac.make("state") + "/tools-99A1.json"))
    let given = try #require(start(mac))
    #expect(given.contains("### Apple Developer Documentation") && given.contains("### Build Commands") && given.contains("### Validating your work"))
    #expect(!given.contains("called from inside Xcode") && !given.contains("Markdown Tables"))
    // The server has another name in a terminal, and a tool that is not served there is not named.
    #expect(given.contains("from \"xcode\" to build") && !given.contains("xcode-tools") && !given.contains("{%"))
    #expect(given.contains("- `BuildProject`") && !given.contains("XcodeRead"))
    #expect(start(mac, "SubagentStart", agent: "general-purpose") == given)
}

@Test func applesPromptIsNotGivenTwiceNorWhereItDoesNotHold() {
    let mac = Mac()
    _ = mac.project()
    mac.write("Xcode.app/Contents/PlugIns/IDEIntelligenceChat.framework/Resources/AgentSystemPromptAddition.idechatprompttemplate", template)
    #expect(start(mac, source: "compact") != nil)
    #expect(start(mac, source: "resume") == nil)  // the session holds it from its first start
    #expect(start(mac, "SubagentStart", agent: "Explore") == nil)
    #expect(start(mac, in: mac.make("notes/.git")) == nil)  // no Xcode project
    mac.environment["CLAUDE_CONFIG_DIR"] = mac.top + "/home/Library/Developer/Xcode/CodingAssistant/ClaudeAgentConfig"
    #expect(start(mac) == nil)  // Xcode's own agent has Apple's prompt from Xcode
}

@Test func aTemplateThisProgramCannotReadGivesNothing() {
    let mac = Mac()
    _ = mac.project()
    #expect(start(mac) == nil)  // no such file in this Xcode
    mac.write("Xcode.app/Contents/PlugIns/IDEIntelligenceChat.framework/Resources/AgentSystemPromptAddition.idechatprompttemplate",
              template + "\n{% for tool in tools %}x{% endfor %}\n")
    #expect(start(mac) == nil)
    #expect((try? String(contentsOfFile: mac.top + "/state/guard.log", encoding: .utf8))?.contains("Apple's prompt") == true)
}

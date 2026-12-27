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

@Test func aProjectBelowTheRootIsFoundOnlyFromInsideItsFolder() {
    let mac = Mac()
    mac.make("app/.git"); mac.make("app/ios/App.xcodeproj"); mac.make("app/ios/Sources")
    #expect(findWorkspace(from: mac.top + "/app/ios/Sources", environment: [:]) == mac.top + "/app/ios/App.xcodeproj")
    #expect(findWorkspace(from: mac.top + "/app", environment: [:]) == nil)
}

@Test func aSwiftPackagesFolderIsItsWorkspace() {
    let mac = Mac()
    mac.make("kit/.git"); mac.write("kit/Package.swift"); mac.make("kit/Sources/Kit")
    #expect(findWorkspace(from: mac.top + "/kit/Sources/Kit", environment: [:]) == mac.top + "/kit")
    #expect(findWorkspace(from: mac.make("empty/.git"), environment: [:]) == nil)
}

@Test func aNamedWorkspaceWinsAndAWorktreeIsARoot() {
    let mac = Mac()
    _ = mac.project()
    #expect(findWorkspace(from: mac.top + "/app", environment: ["IOS_XCODE_WORKSPACE": "/else/Other.xcodeproj"]) == "/else/Other.xcodeproj")
    #expect(findWorkspace(from: mac.top + "/app", environment: ["IOS_XCODE_WORKSPACE": "ios/Other.xcodeproj"]) == mac.top + "/app/ios/Other.xcodeproj")
    // A worktree's `.git` is a file, and the worktree is a root of its own inside another repository.
    mac.write("app/trees/one/.git", "gitdir: elsewhere"); mac.make("app/trees/one/Tree.xcodeproj")
    #expect(findWorkspace(from: mac.top + "/app/trees/one", environment: [:]) == mac.top + "/app/trees/one/Tree.xcodeproj")
    #expect(repositoryRoot(of: mac.make("loose/folder")) == mac.top + "/loose/folder")
}

// MARK: the guard

private func call(_ tool: String, in folder: String, _ input: [String: Any] = [:]) -> [String: Any] {
    ["tool_name": tool, "cwd": folder, "tool_input": input]
}

@Test func aCallThatNamesNoWorkspaceGetsThisProjectsAsTheServiceSpellsIt() throws {
    let mac = Mac()
    let project = mac.project()
    try FileManager.default.createSymbolicLink(atPath: mac.top + "/alias", withDestinationPath: mac.top + "/app")
    mac.spelling = { $0.replacingOccurrences(of: mac.top + "/app", with: mac.top + "/alias") }
    mac.serviceOpens(project)
    let decision = mac.tools.guardDecision(call("mcp__plugin_xcode-bridge_xcode__BuildProject", in: mac.top + "/app/Sources", ["scheme": "App"]))
    #expect(decision?["updatedInput"] as? [String: String] == ["scheme": "App", "workspaceIdentifier": mac.top + "/alias/App.xcodeproj"])
    #expect(decision?["permissionDecision"] == nil)
    // The server may be named by a user as well as by a plugin.
    #expect(mac.tools.guardDecision(call("mcp__xcode__XcodeListSchemes", in: mac.top + "/app"))?["updatedInput"] != nil)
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
    #expect(tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app", ["workspaceIdentifier": project])) == nil)
    #expect(tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app", ["workspaceIdentifier": mac.top + "/app/Other.xcodeproj"])) == nil)
    // An identifier the service never listed is the service's to refuse.
    #expect(tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app", ["workspaceIdentifier": "workspace-none"])) == nil)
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
            + "outside this project (\(mac.top)/app). This project's workspace is \(mac.top)/app/App.xcodeproj: pass that path, or leave "
            + "workspaceIdentifier out and it is filled in.")
    }
}

@Test func aWorkspaceTheServiceHasNotOpenedIsOpenedAndTheCallRefusedMeanwhile() {
    let mac = Mac()
    let project = mac.project()
    let decision = mac.tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app"))
    #expect(decision?["permissionDecision"] as? String == "deny")
    #expect((decision?["permissionDecisionReason"] as? String)?.hasSuffix(
        "Repeat this exact call in about 15 seconds, leaving workspaceIdentifier out; the result of the open is in \(mac.top)/state/opening.last.") == true)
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
    mac.statusWorks = false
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

@Test func openRefusesWithWhatToDo() {
    let mac = Mac()
    let project = mac.project()
    #expect(refusal { try mac.tools.open(mac.top + "/app/None.xcodeproj") } == "there is no workspace at \(mac.top)/app/None.xcodeproj")
    mac.enabled = false
    #expect(refusal { try mac.tools.open(project) } == "Xcode's headless mode is off. Turn it on once, in a terminal: sudo xcrun mcp-server enable")
    mac.enabled = true
    mac.approved = false
    #expect(refusal { try mac.tools.open(project) }.hasPrefix("Xcode has not approved this program to use its tools. Approve the request in Xcode's dialog"))
    mac.approved = true
    mac.coldCalls = .max
    #expect(refusal { try mac.tools.open(project, timeout: 0) }.hasPrefix("\(project) is open, and did not answer for Sources/Main.swift "
        + "within 0 seconds. Xcode's service last said: Failed to retrieve diagnostics."))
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

@Test func aBackgroundOpenLeavesItsResultInAFile() throws {
    let mac = Mac()
    let project = mac.project()
    let file = mac.tools.resultFile(for: project)
    mac.tools.openInBackground(project, timeout: 5, result: file)
    #expect(try String(contentsOfFile: file, encoding: .utf8).hasSuffix("workspaceIdentifier: workspace-1\nworkspacePath: \(project)\nready after 0 seconds\nexit=0\n"))
    mac.enabled = false
    mac.tools.openInBackground(project, timeout: 5, result: file)
    #expect(try String(contentsOfFile: file, encoding: .utf8) == "Xcode's headless mode is off. Turn it on once, in a terminal: sudo xcrun mcp-server enable\nexit=1\n")
}

@Test func theBridgeIsPinnedToTheOneServiceProcess() throws {
    let mac = Mac()
    let project = mac.project()
    #expect(try mac.tools.pinnedService(launching: nil) == "100")
    mac.pids = []
    #expect(refusal { try mac.tools.pinnedService(launching: nil) }.hasPrefix("Xcode's headless service is not running, and there is no workspace to start it with"))
    #expect(try mac.tools.pinnedService(launching: project) == "100")
    mac.pids = ["100", "200"]
    #expect(refusal { try mac.tools.pinnedService(launching: project) } == "expected one process of Xcode's headless service, and found 2")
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

@Test func copiesFromAnotherXcodeBuildAreCaughtUpAndCurrentOnesAreLeft() throws {
    let mac = macWithSkills()
    #expect(try mac.tools.skillsCatchUp() == nil)
    _ = try mac.tools.skillsInstallAll()
    mac.write("payload/skills/alpha/SKILL.md", "alpha, second")
    mac.write("payload/skills/beta/SKILL.md", "beta, second")
    #expect(!mac.tools.skillsAreBehind())
    #expect(try mac.tools.skillsCatchUp() == nil)
    #expect(try String(contentsOfFile: mac.top + "/home/.claude/skills/alpha/SKILL.md", encoding: .utf8) == "alpha, first")
    // One copy was made under an older Xcode.
    mac.write("home/.claude/skills/alpha/.xcode-skills", "98Z9")
    #expect(mac.tools.skillsAreBehind())
    #expect(try mac.tools.skillsCatchUp() == "refreshed 1 from Xcode 99A1 in \(mac.top)/home/.claude/skills: alpha")
    #expect(try String(contentsOfFile: mac.top + "/home/.claude/skills/alpha/SKILL.md", encoding: .utf8) == "alpha, second")
    #expect(try String(contentsOfFile: mac.top + "/home/.claude/skills/beta/SKILL.md", encoding: .utf8) == "beta")
    #expect(!mac.tools.skillsAreBehind())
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

@Test func aNamedWorkspaceThatIsNotThereIsNoWorkspaceToTheGuard() {
    let mac = Mac()
    _ = mac.project()
    mac.environment["IOS_XCODE_WORKSPACE"] = "ios/App.xcodeproj"
    #expect(mac.tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app")) == nil)
    #expect(mac.opening == [])
    #expect(mac.tools.status(in: mac.top + "/app").contains(
        "this project's workspace: IOS_XCODE_WORKSPACE names \(mac.top)/app/ios/App.xcodeproj, which is not there. Fix: correct it or unset it"))
}

@Test func aPathWithATrailingSlashIsTheSameWorkspace() throws {
    let mac = Mac()
    let project = mac.project()
    #expect(findWorkspace(from: mac.top, environment: ["IOS_XCODE_WORKSPACE": project + "/"]) == project)
    mac.coldCalls = 2
    #expect(try mac.tools.open(project + "/").path == project)
    #expect(mac.coldCalls < 0)  // it waited for the project's file to answer
}

@Test func openWaitsOnAFileTheProjectHasAndNotOnOneBesideIt() throws {
    let mac = Mac()
    let project = mac.project()
    mac.write("app/Dangerfile.swift")
    mac.outsideProject = ["Dangerfile.swift"]
    mac.coldCalls = 1
    #expect(try mac.tools.open(project, timeout: 5).identifier == "workspace-1")
    #expect(mac.coldCalls < 0)
    // A project none of whose Swift files the service knows is open all the same.
    mac.outsideProject = ["Dangerfile.swift", "Sources/Main.swift"]
    #expect(try mac.tools.open(project, timeout: 5).identifier == "workspace-1")
}

@Test func aWorkspaceClosedSinceItWasRememberedIsOpenedAgain() throws {
    let mac = Mac()
    let project = mac.project()
    _ = try mac.tools.open(project)
    _ = try mac.tools.close(project)
    #expect(mac.tools.guardDecision(call("mcp__xcode__BuildProject", in: mac.top + "/app"))?["permissionDecision"] as? String == "deny")
    #expect(mac.opening == [project])
}

@Test func anXcodeNamedByItsApplicationOrWithOddLettersIsFound() throws {
    let mac = Mac(xcode: "Xcode (beta).app")
    #expect(try mac.tools.pinnedService(launching: nil) == "100")
    mac.environment["DEVELOPER_DIR"] = mac.top + "/Xcode (beta).app/"
    #expect(try mac.tools.developerDirectory() == mac.top + "/Xcode (beta).app/Contents/Developer")
    #expect(try mac.tools.pinnedService(launching: nil) == "100")
}

@Test func anUnansweredApprovalIsSaidToBeOne() {
    let mac = Mac()
    let project = mac.project()
    mac.dialogUnanswered = true
    #expect(refusal { try mac.tools.open(project) }.contains("Xcode may be waiting for you to approve this program"))
    mac.dialogUnanswered = false
    mac.serviceOpens(project)
    mac.approved = false
    #expect(refusal { try mac.tools.close(project) }.hasPrefix("Xcode has not approved this program to use its tools."))
}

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

@Test func statusSaysWhereItLookedForAWorkspace() {
    let mac = Mac()
    mac.make("app/.git"); mac.make("app/ios/App.xcodeproj")
    #expect(mac.tools.status(in: mac.top + "/app").contains("this project's workspace: none found at \(mac.top)/app, nor in the folders from there down to this one."))
}

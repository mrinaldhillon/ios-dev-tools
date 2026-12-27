import Foundation
import ToolKit

/// Closing a workspace is asked for by name: it is never filled in.
private let neverFilled: Set<String> = ["XcodeCloseWorkspace"]

extension XcodeTools {
    /// The hook before each call to one of Xcode's tools. It keeps the call on this project: the
    /// service holds every project open at once, a call that names none is refused, and one that
    /// names another project's workspace answers for that project and looks right.
    ///
    /// Takes the hook's input and returns its `hookSpecificOutput`, or nil for no opinion.
    /// It never blocks a call because it failed itself: that is logged, and the call goes through.
    public func guardDecision(_ call: [String: Any]) -> [String: Any]? {
        guard environment["IOS_XCODE_GUARD"] != "0" else { return nil }
        do { return try decide(call) } catch {
            note("error: \(error)")
            return nil
        }
    }

    private func decide(_ call: [String: Any]) throws -> [String: Any]? {
        // mcp__<server>__<tool>, where the server is named xcode by a user or by a plugin.
        let parts = (call["tool_name"] as? String ?? "").components(separatedBy: "__")
        guard parts.count == 3, parts[0] == "mcp", parts[1] == "xcode" || parts[1].hasSuffix("_xcode") else { return nil }
        let tool = parts[2]
        let directory = call["cwd"] as? String ?? FileManager.default.currentDirectoryPath
        guard let workspace = findWorkspace(from: directory, environment: environment) else { return nil }
        guard isFolder(workspace) else {
            note("error: this project's workspace is named as \(workspace), which is not there")
            return nil
        }
        guard try scopedTools().contains(tool) else { return nil }
        let root = repositoryRoot(of: directory)
        let arguments = call["tool_input"] as? [String: Any] ?? [:]
        let value = (arguments["workspaceIdentifier"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        if value.isEmpty { return neverFilled.contains(tool) ? nil : filledIn(tool, arguments, workspace) }

        // The workspace a value names: itself when it is a path, else what the service said.
        var named: String? = value
        if !value.hasPrefix("/") {
            named = try remembered()[value] ?? lookedUp("\(value) is not remembered")[value]
        }
        guard let named, real(named) != real(workspace) else { return nil }
        if (real(named) + "/").hasPrefix(real(root) + "/") {
            // Inside this checkout, and so this project's, unless it is a worktree kept in it.
            let its = repositoryRoot(of: projectDirectory(of: named))
            guard real(its) != real(root), isWorktree(its) else { return nil }
        }
        note("refused: \(tool) for \(named) from \(root)")
        return ["hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason":
            "workspaceIdentifier names \(named), which is outside this project (\(root)). This project's workspace is "
            + "\((try? listedAs(workspace)).flatMap { $0 } ?? workspace): pass that path, or leave workspaceIdentifier out and it is filled in."]
    }

    private func scopedTools() throws -> Set<String> {
        if let known = rememberedScopedTools() { return known }
        let session = try connect()
        defer { session.close() }
        try session.start(as: "ios-xcode guard", timeout: lookupTimeout)
        note("lookup: which tools take a workspace")
        return try learnScopedTools(from: session)
    }

    /// What is remembered, after asking the service once and remembering its answer.
    private func lookedUp(_ why: String) throws -> [String: String] {
        let session = try connect()
        defer { session.close() }
        try session.start(as: "ios-xcode guard", timeout: lookupTimeout)
        let answer = try session.call("XcodeListWorkspaces", timeout: lookupTimeout)
        if refusedByXcode(answer) { throw Refusal("Xcode has not approved this program: run `ios-xcode open`, which asks") }
        let found = workspaces(listedIn: words(of: answer))
        note("lookup: \(why); the service lists \(found.count) open")
        if !found.isEmpty { remember(found) }
        return remembered().merging(found) { $1 }
    }

    /// The workspace's path as the service lists it, or nil when the service has not opened it.
    /// The service matches a path letter for letter against its own spelling, which is not always
    /// the session's (a project opened as /private/tmp/… is listed, and only answers, as /tmp/…).
    /// Asked of the service each time, and not remembered: a workspace is closed by a command, by
    /// an agent, or by the service starting again.
    private func listedAs(_ workspace: String) throws -> String? {
        try serviceStatus().open.first { real($0) == real(workspace) }
    }

    /// The call with this project's workspace filled in, as its path: the service gives a workspace a
    /// new identifier each time it is opened, and the path stays. When the service has not opened the
    /// workspace, the call is refused while it is opened, since the service would refuse it anyway.
    private func filledIn(_ tool: String, _ arguments: [String: Any], _ workspace: String) -> [String: Any] {
        var found: String?
        do { found = try listedAs(workspace) } catch {
            note("error: \(error)")
            found = workspace
        }
        if found == nil, let file = startOpening(workspace) {
            note("refused: \(tool) for \(workspace), which is not open; opening it")
            return ["hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason":
                "\(workspace) is this project's workspace, and Xcode's headless service has not opened it. It is being opened now. "
                + "Repeat this exact call in about 15 seconds, leaving workspaceIdentifier out; the result of the open is in \(file)."]
        }
        return ["hookEventName": "PreToolUse",
                "updatedInput": arguments.merging(["workspaceIdentifier": found ?? workspace]) { $1 }]
    }
}

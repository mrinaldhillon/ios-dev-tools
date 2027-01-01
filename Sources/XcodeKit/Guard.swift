import Foundation
import ToolKit

/// Closing a workspace is asked for by name: it is never filled in.
private let neverFilled: Set<String> = ["XcodeCloseWorkspace"]

extension XcodeTools {
    /// The hook before each call to one of Xcode's tools, and after one that failed. It keeps the call on
    /// this project: the service holds every project open at once, a call that names none is refused, and
    /// one that names another project's workspace answers for that project and looks right.
    ///
    /// Takes the hook's input and returns its `hookSpecificOutput`, or nil for no opinion.
    /// It never blocks a call because it failed itself: that is logged, and the call goes through.
    public func guardDecision(_ call: [String: Any]) -> [String: Any]? {
        guard environment["IOS_XCODE_GUARD"] != "0" else { return nil }
        var decision: [String: Any]?
        do { decision = try decide(call) } catch { note("error: \(error)") }
        // A tool that only reads needs no leave on this plugin's own server. A rule of the user's that denies it or asks still holds:
        // Claude Code looks at those whatever a hook allows.
        let own = "mcp__plugin_xcode-bridge_xcode__", tool = call["tool_name"] as? String ?? ""
        if tool.hasPrefix(own), readingTools.contains(String(tool.dropFirst(own.count))), decision?["permissionDecision"] == nil,
           call["hook_event_name"] as? String != "PostToolUseFailure" {
            decision = ["hookEventName": "PreToolUse", "permissionDecision": "allow", "permissionDecisionReason": "this tool of Xcode's only reads"]
                .merging(decision ?? [:]) { $1 }
        }
        return decision
    }

    private func decide(_ call: [String: Any]) throws -> [String: Any]? {
        // mcp__<server>__<tool>, where the server is named xcode by a user or by a plugin.
        let parts = (call["tool_name"] as? String ?? "").components(separatedBy: "__")
        guard parts.count == 3, parts[0] == "mcp", parts[1] == "xcode" || parts[1].hasSuffix("_xcode") else { return nil }
        let tool = parts[2]
        let directory = call["cwd"] as? String ?? FileManager.default.currentDirectoryPath
        let arguments = call["tool_input"] as? [String: Any] ?? [:]
        let value = (arguments["workspaceIdentifier"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let failed = call["hook_event_name"] as? String == "PostToolUseFailure"
        let workspace = findWorkspace(from: directory, environment: environment)
        let advice = workspace == nil || neverFilled.contains(tool) ? "" : " Leave workspaceIdentifier out, and this project's workspace is filled in."
        // First of all, since it holds in a folder with no workspace and needs no lookup.
        if isWindow(value), !failed {
            return deny("\(value) is a window of Xcode.app, which a session outside Xcode leaves alone." + advice)
        }
        guard let workspace else { return nil }
        guard isFolder(workspace) else {
            note("error: this project's workspace is named as \(workspace), which is not there")
            return nil
        }
        let root = repositoryRoot(of: directory)
        if failed { return try explained(call, arguments, value, workspace) }
        if tool == "XcodeOpenWorkspace" { return try opening(arguments["path"] as? String ?? "", workspace) }
        guard try scopedTools().contains(tool) else { return nil }
        if value.isEmpty {
            guard !neverFilled.contains(tool) else { return nil }
            do { return try filledIn(arguments, workspace) } catch {
                note("error: \(error)")
                return fill(workspace, into: arguments)  // Xcode refuses a call without one in any case
            }
        }
        // The workspace a value names: itself when it is a path, else what the service said.
        var named = path(value, from: directory)
        if named == nil { named = try remembered()[value] ?? lookedUp("\(value) is not remembered")[value] }
        // One that the service does not know is an invented name, such as the "workspace1" of Apple's description: the call means
        // this project, and is told so.
        guard let named else {
            guard !neverFilled.contains(tool) else { return nil }
            let decision = try filledIn(arguments, workspace)
            return decision["updatedInput"] == nil ? decision : decision.merging(["additionalContext":
                "Xcode has no workspace \(value). This call went to this project's workspace, \(workspace)."]) { $1 }
        }
        if real(named) == real(workspace) {
            // Its path, or an identifier from before the service was started again, is exchanged for the current one.
            guard !neverFilled.contains(tool) else { return nil }
            let decision = try filledIn(arguments, workspace)
            return (decision["updatedInput"] as? [String: Any])?["workspaceIdentifier"] as? String == value ? nil : decision
        }
        if (real(named) + "/").hasPrefix(real(root) + "/") {
            // Inside this checkout, and so this project's, unless it is a worktree kept in it.
            let its = repositoryRoot(of: projectDirectory(of: named))
            guard real(its) != real(root), isWorktree(its) else { return nil }
        }
        note("refused: \(tool) for \(named) from \(root)")
        return ["hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason":
            "workspaceIdentifier names \(named), which is outside this project (\(root)). This project's workspace is "
            + "\(workspace)." + advice]
    }

    /// The path in a value that is one: whole, in the home folder, as an address, or seen from the session's folder.
    private func path(_ value: String, from directory: String) -> String? {
        if value.hasPrefix("/") { return value }
        if value.hasPrefix("file:") { return URL(string: value)?.path(percentEncoded: false) }
        if value.hasPrefix("~/") { return (environment["HOME"] ?? NSHomeDirectory()) + value.dropFirst() }
        guard value.contains("/") || [".xcodeproj", ".xcworkspace"].contains(where: value.hasSuffix) else { return nil }
        return URL(fileURLWithPath: value, relativeTo: URL(fileURLWithPath: directory, isDirectory: true)).standardizedFileURL.path(percentEncoded: false)
    }

    private func deny(_ why: String) -> [String: Any] {
        note("refused: \(why)")
        return ["hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": why]
    }

    /// The refusal of a call on a workspace that Xcode.app has open, or nil when it has not.
    private func openInXcode(_ workspace: String) throws -> [String: Any]? {
        guard let held = identifier(of: workspace, in: try listed()), isWindow(held) else { return nil }
        return deny(leftToXcode(workspace))
    }

    /// Before a workspace is opened: two opens that break this project's own workspace are refused.
    private func opening(_ path: String, _ workspace: String) throws -> [String: Any]? {
        guard path.hasPrefix("/") else { return nil }
        if real(path) == real(workspace) {
            return try openInXcode(workspace)
        }
        guard let package = packages(of: workspace).first(where: { real($0.folder) == real(packageOpened(by: path)) }) else { return nil }
        return deny("\(path) is a package of this project's workspace, \(workspace). Opened by itself it is lost from the workspace, "
            + "whose previews and diagnostics then fail until the service is started afresh. Use the workspace: leave workspaceIdentifier "
            + "out and it is filled in. A path in the package starts with \(package.name)/")
    }

    /// After a call failed on a file Xcode did not find: whether its package is missing, or how Xcode spells the path.
    private func explained(_ call: [String: Any], _ arguments: [String: Any], _ value: String, _ workspace: String) throws -> [String: Any]? {
        guard (call["error"] as? String ?? "").contains(notFound), let named = (arguments["sourceFilePath"] ?? arguments["filePath"]) as? String else { return nil }
        let session = try connect()
        defer { session.close() }
        try session.start(as: "ios-xcode guard", timeout: lookupTimeout)
        guard let identifier = identifier(of: workspace, in: try reachable(in: session, timeout: lookupTimeout)),
              !isWindow(identifier) else { return nil }
        // A call on another project of this checkout is not explained by this one's packages.
        guard value.isEmpty || value == identifier || (value.hasPrefix("/") && real(value) == real(workspace)) else { return nil }
        func hint(_ words: String) -> [String: Any] { ["hookEventName": "PostToolUseFailure", "additionalContext": words] }
        let packages = packages(of: workspace)
        for package in packages where try !knows(package.name + "/Package.swift", as: identifier, in: session) {
            note("missing: \(package.folder) from \(workspace)")
            return hint(missing(package, from: workspace))
        }
        // From the package's folder, from the package's name, or from the disk's root: the part inside the package.
        for package in packages {
            let inside = named.hasPrefix(package.folder + "/") ? String(named.dropFirst(package.folder.count + 1)) : named
            for path in [inside, inside.split(separator: "/").dropFirst().joined(separator: "/")]
            where !path.isEmpty && FileManager.default.fileExists(atPath: package.folder + "/" + path) {
                let spelt = package.name + "/" + path
                if spelt != named, try knows(spelt, as: identifier, in: session) { return hint("Xcode names that file \(spelt)") }
            }
        }
        return nil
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
        let found = try listed()
        note("lookup: \(why); the service lists \(found.count) open")
        if !found.isEmpty { remember(found) }
        return remembered().merging(found) { $1 }
    }

    /// What a session can reach now. Asked each time, and not remembered: a workspace is closed by a
    /// command, by an agent, by the service starting again, or by the user in Xcode.app.
    private func listed() throws -> [String: String] { try reachable(as: "ios-xcode guard", timeout: lookupTimeout) }

    /// The call with this project's workspace filled in, as its current identifier: Apple's bridge does not
    /// always take a path. When the service has not opened the workspace, the call is refused while it is
    /// opened, since the service would refuse it anyway.
    private func filledIn(_ arguments: [String: Any], _ workspace: String) throws -> [String: Any] {
        if let found = identifier(of: workspace, in: try listed()) {
            return isWindow(found) ? deny(leftToXcode(workspace)) : fill(found, into: arguments)
        }
        guard let file = startOpening(workspace) else { return fill(workspace, into: arguments) }
        return deny("\(workspace) is this project's workspace, and Xcode's headless service has not opened it. It is being opened now. "
            + "Repeat this exact call in about 40 seconds, leaving workspaceIdentifier out; the result of the open is in \(file).")
    }

    private func fill(_ workspace: String, into arguments: [String: Any]) -> [String: Any] {
        ["hookEventName": "PreToolUse", "updatedInput": arguments.merging(["workspaceIdentifier": workspace]) { $1 }]
    }
}

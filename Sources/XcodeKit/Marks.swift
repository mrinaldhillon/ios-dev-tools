public import Foundation

// What this plugin adds to the two messages in which Apple's bridge introduces itself. Every other message passes as it came.

/// Apple's tools that change nothing: no file, no setting, nothing that runs. Apple marks none, and in plan mode Claude Code
/// refuses every tool that is not marked. By name and not by the look of a name, so that a tool that is new in an Xcode waits
/// until it was looked at.
let readingTools: Set<String> = [
    "DocumentationSearch", "GetBuildLog", "GetCodeCoverage", "GetConsoleOutput", "GetCrashIssueLogs", "GetFieldPerformanceIssueLogs",
    "GetFileCompilerFlags", "GetTargetBuildSettings", "GetTestList", "GetTopCrashIssues", "GetTopFieldPerformanceIssues",
    "LocalizationStatus", "StringCatalogRead", "StringCatalogReadMetadata", "StringCatalogTranslationContext",
    "XcodeListRunDestinations", "XcodeListSchemes", "XcodeListTargets", "XcodeListTemplates", "XcodeListTestPlans", "XcodeListWorkspaces",
    "XcodeRefreshCodeIssuesInFile",
]

/// Apple's tools that a session needs only where nothing opens the project for it.
let openingTools: Set<String> = ["XcodeListWorkspaces", "XcodeOpenWorkspace"]

/// Follows Apple's own instructions, whose last sentence says that a project has to be opened first. `opens`: this folder has a
/// workspace, which the plugin opens and its hook fills in. Where it has none, Apple's sentence is the one that holds.
public func bridgeInstructions(opens: Bool) -> String {
    (opens ? "This plugin opens the project for you: leave `workspaceIdentifier` out of every call but `XcodeCloseWorkspace`, and do not call `XcodeOpenWorkspace`. "
        + "A call that is refused while the project opens is to be repeated after about 40 seconds. " : "")
    + "Load the skill `xcode-bridge:xcode-tools` before the first "
    + "RenderPreview, DeviceInteraction or project-changing call, and when a call is refused or finds no file."
}

/// One message from Apple's bridge, as the session is to get it. `adding` is nil for a client that has the bridge without
/// the plugin: no hook fills in its calls, and it has no skill to load. `opens`: the plugin opens this folder's project, so Apple's
/// mark that sends a tool's whole definition with every session comes off the tools that open one.
public func introduced(_ line: Data, adding: String?, opens: Bool = false) -> Data {
    guard line.range(of: Data("\"serverInfo\"".utf8)) != nil || line.range(of: Data("\"inputSchema\"".utf8)) != nil,
          var message = try? JSONSerialization.jsonObject(with: line) as? [String: Any], var result = message["result"] as? [String: Any] else { return line }
    if result["serverInfo"] is [String: Any] {
        guard let adding else { return line }
        result["instructions"] = [result["instructions"] as? String, adding].compactMap { $0 }.joined(separator: " ")
    } else if let tools = result["tools"] as? [[String: Any]] {
        result["tools"] = tools.map { tool in
            var tool = tool
            if adding != nil, let said = tool["description"] as? String { tool["description"] = forTerminal(said) }
            if opens, openingTools.contains(tool["name"] as? String ?? ""), var meta = tool["_meta"] as? [String: Any] {
                meta["anthropic/alwaysLoad"] = nil
                tool["_meta"] = meta.isEmpty ? nil : meta
            }
            // A word of Apple's own on the matter stands.
            guard readingTools.contains(tool["name"] as? String ?? "") else { return tool }
            let own = tool["annotations"] as? [String: Any] ?? [:]
            return tool.merging(["annotations": ["readOnlyHint": true].merging(own) { $1 }]) { $1 }
        }
    } else { return line }
    message["result"] = result
    return (try? JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes)) ?? line
}

/// Passes a bridge's messages on, one a line, until the bridge closes.
public func relay(from bridge: FileHandle, to session: FileHandle, adding: String?, opens: Bool = false) {
    var pending = Data()
    while true {
        let chunk = bridge.availableData
        if chunk.isEmpty { break }
        // Only what is new can hold the end of a line: a long answer comes in many pieces.
        var from = pending.endIndex
        pending.append(chunk)
        while let newline = pending[from...].firstIndex(of: 10) {
            guard (try? session.write(contentsOf: introduced(Data(pending[..<newline]), adding: adding, opens: opens) + [10])) != nil else { return }
            pending = Data(pending[(newline + 1)...])
            from = pending.startIndex
        }
    }
    if !pending.isEmpty { try? session.write(contentsOf: pending) }
}

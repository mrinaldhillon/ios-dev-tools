import Foundation

/// The hook before a call of `get_diagnostics`: it asks the language server that this session runs for the project in any case, so it needs no
/// question of its own. Except where a folder around a file names a program for that server to start, or settings of its own for it:
/// then the user's rules decide. Takes the hook's input, and returns its `hookSpecificOutput`, or nil for no opinion.
public func diagnosticsDecision(_ call: [String: Any]) -> [String: Any]? {
    let directory = call["cwd"] as? String ?? FileManager.default.currentDirectoryPath
    guard let files = (call["tool_input"] as? [String: Any])?["files"] as? [String], !files.isEmpty else { return nil }
    for file in files {
        var folder = URL(fileURLWithPath: real(file.hasPrefix("/") ? file : directory + "/" + file))
        repeat {
            folder.deleteLastPathComponent()
            for name in ["buildServer.json", ".bsp", ".sourcekit-lsp"] where FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) { return nil }
        } while folder.path != "/"
    }
    return ["hookEventName": "PreToolUse", "permissionDecision": "allow",
            "permissionDecisionReason": "get_diagnostics asks the language server of this project, and changes no file of it"]
}

import Foundation
import ToolKit

/// Apple's prompt for its agent in Xcode, inside the selected Xcode. A private file, whose form Apple may change.
private let promptFile = "PlugIns/IDEIntelligenceChat.framework/Resources/AgentSystemPromptAddition.idechatprompttemplate"
/// The two sections that hold only in Xcode's own window: one tells of Xcode's file tools, the other of how Xcode draws a table.
private let onlyInXcode: Set<String> = ["Xcode", "Markdown Tables"]
/// Agents that write no Swift.
private let agentsLeftOut: Set<String> = ["Explore", "claude-code-guide", "statusline-setup", "ios-docs:researcher"]

extension XcodeTools {
    /// Apple's prompt as a terminal session is to read it: every section but the two that hold only in Xcode, in Apple's words.
    /// Throws where the file is missing or holds what this program does not know: never a guess at the rest.
    public func applePrompt() throws -> String {
        let path = URL(fileURLWithPath: try developerDirectory()).deletingLastPathComponent().path + "/" + promptFile
        guard let data = FileManager.default.contents(atPath: path), data.count < 1 << 16 else { throw Refusal("no file \(path)") }
        var text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        // A block for one tool stays when that tool is served here. Before the tools were asked for, each is taken as served.
        let served = rememberedScopedTools().map { $0.union(readingTools) }
        text.replace(/\{% if MCPTool_(\w+) %\}\n?((?s:.*?))\{% endif %\}\n?/) { served?.contains(String($0.1)) == false ? "" : String($0.2) }
        guard !text.contains("{%"), !text.contains("{{"), !text.contains("{#") else { throw Refusal("\(path) holds a tag that this program does not know") }
        let sections = text.split(separator: /(?m)^## +/).compactMap { part -> String? in
            let heading = part.prefix { $0 != "\n" }.trimmingCharacters(in: .whitespaces)
            let body = part.dropFirst(heading.count).trimmingCharacters(in: .whitespacesAndNewlines)
            return onlyInXcode.contains(heading) || body.isEmpty ? nil : "### \(heading)\n\n\(body)"
        }
        guard text.hasPrefix("## "), !sections.isEmpty else { throw Refusal("\(path) has no section that this program knows") }
        return "## Apple's prompt for its agent in Xcode\n\nThe tools it names are the `xcode` MCP server's.\n\n"
            + forTerminal(sections.joined(separator: "\n\n")).replacingOccurrences(of: "xcode-tools", with: "xcode")
    }

    /// The hook at the start of a session and of each subagent: Apple's prompt, where the folder holds an Xcode project.
    /// Not on a resume, since the session holds it from its first start, and not in Xcode's own agent, which Xcode gives it.
    public func promptAtStart(_ call: [String: Any]) -> [String: Any]? {
        guard let event = call["hook_event_name"] as? String, event == "SessionStart" || event == "SubagentStart",
              call["source"] as? String != "resume" || event == "SubagentStart",
              !agentsLeftOut.contains(call["agent_type"] as? String ?? ""),
              environment["CLAUDE_CONFIG_DIR"]?.contains("/Xcode/CodingAssistant/") != true,
              let workspace = findWorkspace(from: call["cwd"] as? String ?? FileManager.default.currentDirectoryPath, environment: environment),
              workspace.hasSuffix(".xcworkspace") || workspace.hasSuffix(".xcodeproj")
        else { return nil }
        do {
            return ["hookEventName": event, "additionalContext": try applePrompt()]
        } catch {
            note("Apple's prompt was not given: \(error)")
            return nil
        }
    }
}

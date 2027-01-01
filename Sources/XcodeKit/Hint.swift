import CryptoKit
import Foundation

extension XcodeTools {
    /// The hook where a Swift file is read or written: names Apple's skill for a framework that the file imports, once to each
    /// agent. At the read, since what a hook adds is read together with the tool's answer: at the edit it comes after the edit,
    /// and Claude Code edits no file that was not read first. Only skills that are installed are named.
    /// A session that reads and writes its files with the shell is told after the command, by what it printed or wrote.
    ///
    /// Takes the hook's input and returns its `hookSpecificOutput`, or nil for nothing to say.
    public func skillHint(_ call: [String: Any]) -> [String: Any]? {
        // The Explore agent only searches, and returns no judgement on the code.
        guard environment["CLAUDE_PLUGIN_OPTION_APPLE_SKILLS"] != "false", call["agent_type"] as? String != "Explore",
              let session = call["session_id"] as? String, let input = call["tool_input"] as? [String: Any], let tool = call["tool_name"] as? String
        else { return nil }
        let agent = session + "/" + (call["agent_id"] as? String ?? "")
        if tool == "Skill" {  // it has loaded one by itself
            if let name = (input["skill"] as? String)?.split(separator: ":").last { _ = isFirst(String(name), for: agent) }
            return nil
        }
        let skills = skillsInstalled().map(\.name)
        guard !skills.isEmpty else { return nil }
        let text: String
        if tool == "Bash" {
            text = [input["command"] as? String, (call["tool_response"] as? [String: Any])?["stdout"] as? String].compactMap(\.self).joined(separator: "\n")
        } else {
            guard let path = input["file_path"] as? String, path.hasSuffix(".swift") else { return nil }
            let there = FileHandle(forReadingAtPath: path).flatMap { try? $0.read(upToCount: 1 << 18) } ?? Data()
            text = [String(decoding: there, as: UTF8.self), input["content"] as? String, input["new_string"] as? String].compactMap(\.self).joined(separator: "\n")
        }
        var imported: [String] = []
        for match in text.matches(of: /(?m)^[ \t]*(?:@\w+[ \t]+|(?:public|package|internal|private|fileprivate)[ \t]+)*import[ \t]+(\w+)/) where !imported.contains(String(match.1)) {
            imported.append(String(match.1))
        }
        // Apple names such a skill after its framework: `app-intents-specialist`.
        let found = imported.compactMap { module in
            skills.first { $0.replacing("-", with: "") == module.lowercased() + "specialist" }.map { (module: module, skill: $0) }
        }.filter { isFirst($0.skill, for: agent) }
        guard !found.isEmpty else { return nil }
        let modules = found.map(\.module).joined(separator: " and "), names = found.map { "`\($0.skill)`" }.joined(separator: " and ")
        let load = "Apple's skill\(found.count == 1 ? "" : "s") \(names)"
        guard tool != "Bash" else {
            return ["hookEventName": "PostToolUse",
                    "additionalContext": "A file shown or written here imports \(modules). Before you change or review such code, load \(load)."]
        }
        return ["hookEventName": "PreToolUse", "additionalContext": "This file imports \(modules). "
            + (tool == "Read" ? "Before you change or review it, load \(load)." : "Load \(load) now, and check this edit against \(found.count == 1 ? "it" : "them").")]
    }

    /// Whether this agent has not been told of the skill yet. From then on it has.
    private func isFirst(_ skill: String, for agent: String) -> Bool {
        let files = FileManager.default, folder = home + "/hints"
        let name = SHA256.hash(data: Data(agent.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        if !files.fileExists(atPath: folder + "/" + name) {
            for old in (try? files.contentsOfDirectory(atPath: folder)) ?? [] {
                let changed = (try? files.attributesOfItem(atPath: folder + "/" + old))?[.modificationDate] as? Date
                if changed.map({ $0.timeIntervalSinceNow < -7 * 86400 }) == true { try? files.removeItem(atPath: folder + "/" + old) }
            }
            try? files.createDirectory(atPath: folder + "/" + name, withIntermediateDirectories: true)
        }
        // Two calls of one agent can run at once: the one that makes the file is the first.
        return (try? Data().write(to: URL(fileURLWithPath: "\(folder)/\(name)/\(skill.prefix(100).replacing("/", with: "-"))"), options: .withoutOverwriting)) != nil
    }
}

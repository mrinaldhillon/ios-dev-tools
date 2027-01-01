import Foundation
import ToolKit

/// The file that marks a skill as copied from Xcode, and holds the Xcode build it came from.
/// A folder without it is somebody's own skill, and is never touched.
private let marker = ".xcode-skills"
/// Apple writes its skills for Xcode's own agent. A copy for a terminal names things as they are there: the first is no
/// tool's name, and the second goes before the names of skills in Xcode alone.
private let mended = [("DeviceEventSynthesize", "DeviceInteractionSynthesize"), ("xcode-integration:", "")]
/// Goes up when `mended` changes, so that the copies that are there are made again.
private let mending = "mended 1"

/// A text of Apple's for its own agent, as a terminal session is to read it.
func forTerminal(_ text: String) -> String { mended.reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) } }

extension XcodeTools {
    /// Where Xcode keeps its skills for agents, asked of Apple's own command.
    private func payload() throws -> String {
        let said = try run(["/usr/bin/xcrun", "agent", "plugin", "path", "--plugin-format", "claude"], 60)
        let skills = said.text.trimmingCharacters(in: .whitespacesAndNewlines) + "/skills"
        guard said.status == 0, !names(in: skills).isEmpty else {
            throw Refusal("Xcode gave no skills: `xcrun agent plugin path --plugin-format claude` needs Xcode's headless service "
                + "or Xcode.app running. `ios-xcode open` starts the service; then run this again.")
        }
        return skills
    }

    private func names(in skills: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: skills)) ?? []).sorted()
            .filter { FileManager.default.fileExists(atPath: skills + "/" + $0 + "/SKILL.md") }
    }

    /// The user's skills folder for terminal sessions. Xcode's own agent has these skills already.
    private func destination() throws -> String {
        let home = environment["HOME"] ?? NSHomeDirectory()
        var set = environment["CLAUDE_CONFIG_DIR"] ?? ""
        while set.hasSuffix("/") { set.removeLast() }
        if set == home + "/Library/Developer/Xcode/CodingAssistant/ClaudeAgentConfig" {
            throw Refusal("this is the home of Xcode's own agent, where Xcode's skills are always available")
        }
        return (set.isEmpty ? home + "/.claude" : set) + "/skills"
    }

    /// Whether anything has this name, a link whose target is gone included.
    private func isThere(_ path: String) -> Bool { (try? FileManager.default.attributesOfItem(atPath: path)) != nil }

    /// The Xcode build a copy came from, and whether this version of the program made it.
    private func copied(_ skill: String, in folder: String) -> (build: String, isCurrent: Bool)? {
        guard let text = try? String(contentsOfFile: folder + "/" + skill + "/" + marker, encoding: .utf8) else { return nil }
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return (lines.first ?? "", lines.dropFirst().first == mending)
    }

    private func build(of skill: String, in folder: String) -> String? { copied(skill, in: folder)?.build }

    private func checked(_ wanted: [String]) throws -> [String] {
        for name in wanted where name.hasPrefix(".") || name.wholeMatch(of: /[A-Za-z0-9._-]+/) == nil {
            throw Refusal("\"\(name)\" is not a skill's name")
        }
        return wanted
    }

    private func copy(_ skill: String, from payload: String, to folder: String, build: String) throws {
        let files = FileManager.default
        let fresh = folder + "/." + skill + "." + UUID().uuidString.prefix(8)
        try files.copyItem(atPath: payload + "/" + skill, toPath: fresh)
        for name in files.enumerator(atPath: fresh)?.compactMap({ $0 as? String }) ?? [] where name.hasSuffix(".md") {
            guard let text = try? String(contentsOfFile: fresh + "/" + name, encoding: .utf8), forTerminal(text) != text else { continue }
            try forTerminal(text).write(toFile: fresh + "/" + name, atomically: true, encoding: .utf8)
        }
        try "\(build)\n\(mending)\n".write(toFile: fresh + "/" + marker, atomically: true, encoding: .utf8)
        try? files.removeItem(atPath: folder + "/" + skill)
        try files.moveItem(atPath: fresh, toPath: folder + "/" + skill)
    }

    public func skillsList() throws -> String {
        let payload = try payload(), folder = try destination()
        return (["Xcode \(xcodeBuild() ?? "?") has these skills (installed ones name the build they were copied from):"]
            + names(in: payload).map { name in "  " + name + (build(of: name, in: folder).map { "  installed (\($0))" } ?? "") })
            .joined(separator: "\n")
    }

    /// The file to read a skill from in place, without installing it.
    public func skillPath(_ name: String) throws -> String {
        let payload = try payload()
        guard try names(in: payload).contains(checked([name])[0]) else { throw Refusal("Xcode has no skill \"\(name)\": `ios-xcode skills list` names them") }
        return payload + "/" + name + "/SKILL.md"
    }

    public func skillsInstall(_ wanted: [String]) throws -> String {
        guard !wanted.isEmpty else { throw Refusal("install takes one or more names, or --all: `ios-xcode skills list` names them") }
        let payload = try payload(), folder = try destination(), build = xcodeBuild() ?? "?"
        let offered = names(in: payload)
        for name in try checked(wanted) {
            guard offered.contains(name) else { throw Refusal("Xcode has no skill \"\(name)\": `ios-xcode skills list` names them") }
            guard !isThere(folder + "/" + name) || self.build(of: name, in: folder) != nil else {
                throw Refusal("\(folder)/\(name) is there and was not copied from Xcode by this tool: it is left alone, and nothing was installed")
            }
        }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for name in wanted { try copy(name, from: payload, to: folder, build: build) }
        return "installed \(wanted.count) from Xcode \(build) in \(folder): \(wanted.joined(separator: ", "))\nA new session loads them by name."
    }

    public func skillsInstallAll() throws -> String { try skillsInstall(names(in: payload())) }

    public func skillsRemove(_ wanted: [String]) throws -> String {
        guard !wanted.isEmpty else { throw Refusal("remove takes one or more names") }
        let folder = try destination()
        for name in try checked(wanted) where isThere(folder + "/" + name) && build(of: name, in: folder) == nil {
            throw Refusal("\(folder)/\(name) was not copied from Xcode by this tool: it is left alone, and nothing was removed")
        }
        return try wanted.map { name in
            guard FileManager.default.fileExists(atPath: folder + "/" + name) else { return "\(name): not installed" }
            try FileManager.default.removeItem(atPath: folder + "/" + name)
            return "\(name): removed"
        }.joined(separator: "\n")
    }

    /// Copies every installed skill again from the selected Xcode: for after an Xcode update.
    /// It removes nothing: a skill Xcode no longer has is named, and kept.
    public func skillsRefresh() throws -> String {
        let folder = try destination()
        let installed = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted().filter { build(of: $0, in: folder) != nil }
        guard !installed.isEmpty else { return "none of Xcode's skills is installed in \(folder)" }
        let payload = try payload(), build = xcodeBuild() ?? "?", offered = names(in: payload)
        for name in installed where offered.contains(name) { try copy(name, from: payload, to: folder, build: build) }
        let gone = installed.filter { !offered.contains($0) }
        return "refreshed \(installed.count - gone.count) from Xcode \(build) in \(folder)"
            + (gone.isEmpty ? "" : "\nXcode \(build) no longer has, and these were kept: \(gone.joined(separator: ", "))")
    }

    /// Whether an installed copy came from another Xcode build than the selected one, or was made by an older version of this
    /// program. Reads a few small files.
    public func skillsAreBehind() -> Bool {
        guard let build = xcodeBuild() else { return false }
        return skillsInstalled().contains { $0.build != build || !$0.isCurrent }
    }

    /// Copies again each installed skill that is behind, and leaves the others.
    /// `bridge` starts this at each start, so that an Xcode update needs no command. Nil when it copied none.
    public func skillsCatchUp() throws -> String? {
        guard let build = xcodeBuild(), let folder = try? destination() else { return nil }
        let behind = skillsInstalled().filter { $0.build != build || !$0.isCurrent }.map(\.name)
        guard !behind.isEmpty else { return nil }
        let payload = try payload(), offered = names(in: payload)
        let fresh = behind.filter { offered.contains($0) }
        for name in fresh { try copy(name, from: payload, to: folder, build: build) }
        return fresh.isEmpty ? nil : "refreshed \(fresh.count) from Xcode \(build) in \(folder): \(fresh.joined(separator: ", "))"
    }

    /// The skills installed from Xcode, each with its build.
    func skillsInstalled() -> [(name: String, build: String, isCurrent: Bool)] {
        guard let folder = try? destination() else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
            .compactMap { name in copied(name, in: folder).map { (name, $0.build, $0.isCurrent) } }
    }
}

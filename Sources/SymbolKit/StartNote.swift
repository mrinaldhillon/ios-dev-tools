public import Foundation
import LanguageServerKit

/// What the hook at the start of a session and of each subagent adds to the conversation: what the tools are for, and how fresh the
/// project's index is. Nil where there is no project, and for a package without an index that is not the session's.
///
/// The server's instructions say more, but reach a subagent only after its first call of a tool, and in a session they do less alone: in six
/// trial sessions each, Claude made 21 calls of the tools with this sentence, and 10 without it (Claude Code 2.1.358, 2026-12-30).
///
/// It is worded as facts: text that reads like an instruction to the system can be taken for a prompt injection
/// (https://code.claude.com/docs/en/hooks#add-context-for-claude).
///
/// Where there is an index it also leaves a mark for `searchNote`, which speaks once for each: an empty folder in the temporary
/// folder, named after the session, or the session and the subagent.
public func startNote(_ event: [String: Any], environment: [String: String] = ProcessInfo.processInfo.environment) -> [String: Any]? {
    let settings = Settings.read(environment).settings
    let session = environment["CLAUDE_PROJECT_DIR"] ?? FileManager.default.currentDirectoryPath
    let folder = (event["cwd"] as? String).map { checkout(of: session, whereAnAgentWorksIn: $0) } ?? session

    // The mark of an earlier start of this session, which was resumed or compacted, goes first: the index can be gone since.
    let mark = markFolder(event, environment)
    if let mark { rmdir(mark) }

    guard let project = SessionProject(near: folder) else { return nil }
    let stores = project.stores(settings: settings)
    var text: String
    if let written = stores.compactMap(IndexQuerier.newestDirectoryWrite).max() {
        if let mark { try? FileManager.default.createDirectory(atPath: mark, withIntermediateDirectories: true) }
        // The cheap look at the whole project: of a single file, each answer says whether the index has read it as it is now.
        let newer = ProjectFiles(under: project.root).sources.filter { UnitTable.fileModified($0).map { $0 > written } ?? false }
        text = freshness(of: project.name, written: written, newer: newer.map { ($0 as NSString).lastPathComponent })
    } else {
        let isBeingMade = project.folder == IndexQuerier.canonical(session) && Keeper.keeps(session, settings: settings)
        guard isBeingMade || !project.isPackage else { return nil }
        text = project.isPackage ? offer(of: project.name) : absence(of: project.name, isBeingMade: isBeingMade)
    }
    return ["hookEventName": event["hook_event_name"] as? String ?? "SessionStart", "additionalContext": text]
}

func freshness(of name: String, written: Date, newer files: [String]) -> String {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd HH:mm"
    let date = format.string(from: written)
    return "[xcsym] The xcsym MCP tools answer from the project's index where a Swift or Objective-C symbol is declared (find_symbol) and who uses it "
        + "(find_references, with its usr). " + (files.isEmpty ? "Index for \(name): no Swift file is newer than its last write (\(date))."
            : "\(files.count) Swift file(s) newer than the index for \(name) (last written \(date)): \(files.prefix(5).joined(separator: ", "))"
                + "\(files.count > 5 ? ", ..." : ""). An answer names each such file, and what re-indexes it.")
}

/// Of a package that has no index before somebody asks for it.
func offer(of name: String) -> String {
    "[xcsym] The xcsym MCP tools answer from an index where a Swift or Objective-C symbol is declared (find_symbol) and who uses it "
        + "(find_references, with its usr). \(name) is not indexed yet: the first question starts that, and its answer says when to ask again."
}

/// Sends nobody to the tools, which have no answer then.
func absence(of name: String, isBeingMade: Bool) -> String {
    isBeingMade ? "[xcsym] No index of \(name) yet, which the xcsym MCP tools need. This session's server is making one, which takes minutes the first time."
        : "[xcsym] No Xcode index found for \(name), which the xcsym MCP tools need. Xcode writes one while the project is open there, and on a build."
}

/// The session's folder, and for an agent in another git worktree of the same repository that folder there: its index is its own.
/// The folder keeps its place in the repository, so that an agent deep in the worktree still finds the project.
private func checkout(of session: String, whereAnAgentWorksIn directory: String) -> String {
    func git(_ folder: String) -> (repository: String, top: String, prefix: String)? {
        let asked = ["-C", folder, "rev-parse", "--path-format=absolute", "--git-common-dir", "--show-toplevel", "--show-prefix"]
        guard let lines = RunningCommand(ProjectFiles.git, args: asked)?.output()?.components(separatedBy: "\n"), lines.count >= 3 else { return nil }
        return (lines[0], lines[1], lines[2])
    }
    guard directory != session, let agent = git(directory), let own = git(session), agent.repository == own.repository, agent.top != own.top else { return session }
    return (agent.top as NSString).appendingPathComponent(own.prefix)
}

/// Nil for an id that is no plain word: it would be a path.
func markFolder(_ event: [String: Any], _ environment: [String: String]) -> String? {
    var name = event["session_id"] as? String ?? ""
    if let agent = event["agent_id"] as? String { name += "." + agent }
    guard name.wholeMatch(of: /[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)?/) != nil else { return nil }
    let temporary = environment["TMPDIR"].flatMap { $0.isEmpty ? nil : $0 } ?? "/tmp"
    return (temporary as NSString).appendingPathComponent("xcsym-reminders/" + name)
}

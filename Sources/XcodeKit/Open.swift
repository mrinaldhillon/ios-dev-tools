import Foundation
import ToolKit

public struct Opened: Equatable {
    public let identifier: String
    /// The workspace's path as the service spells it.
    public let path: String
    public let seconds: Int
}

extension XcodeTools {
    /// Opens a workspace in Xcode's headless service and waits until it answers: listed, given an
    /// identifier, and a diagnostics call on one of its files succeeds (a workspace just opened
    /// fails those for a while). It starts no Xcode.app and builds nothing.
    public func open(_ workspace: String, timeout: TimeInterval = 120, progress: (String) -> Void = { _ in }) throws -> Opened {
        let workspace = URL(fileURLWithPath: workspace).path  // one spelling, without a trailing slash
        guard isFolder(workspace) else { throw Refusal("there is no workspace at \(workspace)") }
        let started = Date()
        func spent() -> Int { Int(Date().timeIntervalSince(started)) }
        guard try serviceStatus().enabled else { throw Refusal(enableHeadless) }
        let opened = try run(["/usr/bin/xcrun", "mcp-server", "open", workspace], 60)
        guard opened.status == 0 else {
            throw Refusal("`xcrun mcp-server open` failed for \(workspace): \(opened.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        var listed: String?
        while listed == nil {
            listed = try serviceStatus().open.first { real($0) == real(workspace) }
            if listed == nil {
                guard Date().timeIntervalSince(started) < timeout else {
                    throw Refusal("Xcode's service did not list \(workspace) within \(Int(timeout)) seconds of opening it")
                }
                pause(1)
            }
        }
        progress("listed after \(spent()) seconds")

        let session = try connect()
        defer { session.close() }
        try session.start(as: "ios-xcode", timeout: 30)
        // Opening, not listing: it is the call that asks Xcode to approve this program, and for a
        // workspace that is open it answers with the identifier. It waits on Xcode's dialog.
        let answer: [String: Any]
        do { answer = try session.call("XcodeOpenWorkspace", ["path": listed!], timeout: max(30, timeout)) } catch {
            throw Refusal("\(error). Xcode may be waiting for you to approve this program. " + approveInXcode)
        }
        if refusedByXcode(answer) { throw Refusal("Xcode has not approved this program to use its tools. " + approveInXcode) }
        guard let identifier = fields(of: answer)["workspaceIdentifier"] as? String, !identifier.isEmpty else {
            throw Refusal("Xcode's service opened \(workspace) and gave no identifier: \(words(of: answer).prefix(300))")
        }
        remember([identifier: listed!])
        if rememberedScopedTools() == nil { _ = try? learnScopedTools(from: session) }
        // A Swift file on disk may be in no project (a script beside the sources): the service never
        // answers for it, so the next file is asked for at once. Three rounds in which it knows none of
        // the files mean the project is loaded and has no file here to wait on.
        var files = swiftFiles(under: projectDirectory(of: workspace)), at = 0, unknown = 0, rounds = 0
        var said = ""
        while !files.isEmpty {
            let probe = files[at]
            let result = try session.call("XcodeRefreshCodeIssuesInFile", ["filePath": probe, "workspaceIdentifier": identifier],
                                          timeout: max(1, timeout - Date().timeIntervalSince(started)))
            if fields(of: result)["success"] as? Bool == true { break }
            let answer = String(fields(of: result)["data"] as? String ?? words(of: result)).prefix(200)
            if answer.contains("not found in project structure") { unknown += 1 } else {
                if answer != said { progress("after \(spent()) seconds: \(answer)") }
                said = String(answer)
            }
            at += 1
            if at == files.count {
                rounds = unknown == files.count ? rounds + 1 : 0
                if rounds == 3 { files = [] }
                (at, unknown) = (0, 0)
                guard Date().timeIntervalSince(started) < timeout || files.isEmpty else {
                    // Seen when a workspace's folder was deleted and made again while the service held it open.
                    throw Refusal("\(workspace) is open, and did not answer for \(probe) within \(Int(timeout)) seconds. Xcode's service last "
                        + "said: \(said). If the folder was removed and made again while it was open, close it and open it again: "
                        + "ios-xcode close, then ios-xcode open.")
                }
                if !files.isEmpty { pause(2) }
            }
        }
        return Opened(identifier: identifier, path: listed!, seconds: spent())
    }

    /// What a background open does: one at a time for a workspace, its result written whole to `file`.
    public func openInBackground(_ workspace: String, timeout: TimeInterval, result file: String) {
        try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        let lock = Darwin.open(file + ".lock", O_CREAT | O_RDWR, 0o600)
        defer { if lock >= 0 { Darwin.close(lock) } }
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { return }  // one is running: its result is on its way
        var lines: [String] = []
        do {
            let opened = try open(workspace, timeout: timeout) { lines.append($0) }
            lines += ["workspaceIdentifier: \(opened.identifier)", "workspacePath: \(opened.path)", "ready after \(opened.seconds) seconds", "exit=0"]
        } catch {
            lines += ["\(error)", "exit=1"]
        }
        try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: URL(fileURLWithPath: file), options: .atomic)
    }

    /// Closes a workspace in Xcode's service. The service closes by identifier only, so the
    /// identifier is asked for first. Other sessions on that workspace lose it too.
    public func close(_ workspace: String) throws -> String {
        let session = try connect()
        defer { session.close() }
        try session.start(as: "ios-xcode", timeout: 30)
        let listed = try session.call("XcodeListWorkspaces", timeout: 30)
        if refusedByXcode(listed) { throw Refusal("Xcode has not approved this program to use its tools. " + approveInXcode) }
        let open = workspaces(listedIn: words(of: listed))
        let held = open.filter { real($0.value) == real(workspace) }.keys.sorted()
        guard !held.isEmpty else { return "\(workspace) is not open in Xcode's service" }
        for identifier in held {
            let answer = try session.call("XcodeCloseWorkspace", ["workspaceIdentifier": identifier], timeout: 30)
            guard answer["isError"] as? Bool != true else { throw Refusal("Xcode's service did not close \(workspace): \(words(of: answer).prefix(300))") }
        }
        return "closed \(workspace) in Xcode's service"
    }
}

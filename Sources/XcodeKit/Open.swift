public import Foundation
import ToolKit

public struct Opened: Equatable {
    public let identifier: String
    /// The workspace's path as the service spells it.
    public let path: String
    public let seconds: Int
}

/// What Xcode says of a path that names no file of the workspace.
let notFound = "not found in project structure"

extension XcodeTools {
    /// Opens a workspace in Xcode's headless service and waits until it answers: a diagnostics call on
    /// one of its files succeeds (a workspace just opened fails those for a while), and its packages
    /// are known. One that Xcode.app has open is refused. It starts no Xcode.app and builds nothing.
    public func open(_ workspace: String, timeout: TimeInterval = 120, progress: (String) -> Void = { _ in }) throws -> Opened {
        let workspace = URL(fileURLWithPath: workspace).path  // one spelling, without a trailing slash
        guard isFolder(workspace) else { throw Refusal("there is no workspace at \(workspace)") }
        let started = Date()
        func spent() -> Int { Int(Date().timeIntervalSince(started)) }
        guard try serviceStatus().enabled else { throw Refusal(enableHeadless) }
        let session = try connect()
        defer { session.close() }
        try session.start(as: "ios-xcode", timeout: 30)
        let (identifier, path) = try reached(workspace, in: session, until: started.addingTimeInterval(timeout), progress)
        progress("open after \(spent()) seconds")
        remember([identifier: path])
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
            if answer.contains(notFound) { unknown += 1 } else {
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
        try expectPackages(of: workspace, as: identifier, in: session)
        return Opened(identifier: identifier, path: path, seconds: spent())
    }

    /// The workspace's identifier and path, once the service has opened it.
    private func reached(_ workspace: String, in session: any BridgeSession, until deadline: Date,
                         _ progress: (String) -> Void) throws -> (String, String) {
        var said = false
        while true {
            let open = try reachable(in: session, timeout: 30)
            if let window = identifier(of: workspace, in: open), isWindow(window) { throw Refusal(leftToXcode(workspace)) }
            if let holder = open.filter({ !isWindow($0.key) }).values.sorted().first(where: { holds($0, workspace) }) {
                throw Refusal("\(workspace) is a package of \(holder), which is open in Xcode's service. Opened by itself it would be lost from "
                    + "that workspace. Use the workspace: set IOS_XCODE_WORKSPACE to it, or pass it as --workspace.")
            }
            // Opening, not listing: for a workspace that is open it answers with the identifier. Where Xcode
            // has yet to approve this program, it waits on Xcode's dialog.
            let answer: [String: Any]
            do { answer = try session.call("XcodeOpenWorkspace", ["path": workspace], timeout: max(45, deadline.timeIntervalSinceNow)) } catch {
                throw Refusal("\(error). Xcode may be waiting for you to approve this program. " + approveInXcode)
            }
            if refusedByXcode(answer) { throw Refusal("Xcode has not approved this program to use its tools. " + approveInXcode) }
            if let identifier = fields(of: answer)["workspaceIdentifier"] as? String, !identifier.isEmpty {
                return (identifier, try reachable(in: session, timeout: 30)[identifier] ?? workspace)
            }
            let why = String((fields(of: answer)["data"] as? String ?? words(of: answer)).prefix(300))
            // Xcode gives up after 30 seconds on the first open of a workspace that holds a package, and
            // answers at once when asked again.
            guard why.contains("timed out"), Date() < deadline else {
                throw Refusal("Xcode's service did not open \(workspace): \(why) To start the service afresh: ios-xcode restart")
            }
            if !said { progress(why) }
            said = true
            pause(1)
        }
    }

    /// Refuses when Xcode does not know a package that the workspace holds. The service drops a package
    /// from a workspace, without a word, when the package is also opened by itself, and it stays so
    /// when both are closed: previews and diagnostics then find none of the package's files.
    private func expectPackages(of workspace: String, as identifier: String, in session: any BridgeSession) throws {
        for package in packages(of: workspace) {
            var tries = 0
            while try !knows(package.name + "/Package.swift", as: identifier, in: session) {
                tries += 1
                guard tries < 15 else { throw Refusal(lost(package, from: workspace)) }
                pause(2)  // a workspace just opened has not read its packages yet
            }
        }
    }

    /// A terminal session and Xcode.app share nothing: a build, a scheme or a simulator chosen by an
    /// agent would show in the user's window, and the user's own choices would change its answers.
    func leftToXcode(_ workspace: String) -> String {
        "\(workspace) is open in Xcode.app. A session outside Xcode works in Xcode's background service, which cannot open a workspace that "
            + "Xcode.app has open, and it leaves the user's windows alone. Until that window is closed in Xcode.app, use xcodebuild or swift "
            + "in the shell, or ask the user to close it. Another checkout of the project, such as a git worktree, is not affected."
    }

    /// Whether a workspace holds `folder` as one of its packages.
    func holds(_ workspace: String, _ folder: String) -> Bool {
        packages(of: workspace).contains { real($0.folder) == real(folder) }
    }

    /// Whether Xcode finds a file, named as Xcode does, in an open workspace.
    func knows(_ file: String, as identifier: String, in session: any BridgeSession) throws -> Bool {
        let answer = try session.call("XcodeRefreshCodeIssuesInFile", ["filePath": file, "workspaceIdentifier": identifier], timeout: 30)
        return !words(of: answer).contains(notFound)
    }

    /// What one answer can tell of a package Xcode does not find: `open` waits, and tells whether it is lost.
    func missing(_ package: Package, from workspace: String) -> String {
        "Xcode does not find the files of \(package.folder) in \(workspace) now. A workspace just opened needs some seconds to read its "
            + "packages, and a package can be lost from it. This waits, and says which: ios-xcode open"
    }

    func lost(_ package: Package, from workspace: String) -> String {
        "\(workspace) is open without its package \(package.folder): Xcode finds none of the package's files, so previews and diagnostics fail. "
            + "Closing and opening it does not help. Start Xcode's service afresh: ios-xcode restart"
    }

    /// Stops Xcode's service and opens the workspace in a new one: the way out when the service holds
    /// a broken copy. Every project in the service is closed by it: the others are named. Sessions
    /// need no reconnecting, since Apple's bridge finds the new service.
    public func restart(_ workspace: String, timeout: TimeInterval = 120, progress: (String) -> Void = { _ in }) throws -> (opened: Opened, closed: [String]) {
        guard isFolder(workspace) else { throw Refusal("there is no workspace at \(workspace)") }
        let service = try serviceStatus()
        guard service.enabled else { throw Refusal(enableHeadless) }
        let closed = service.open.filter { real($0) != real(workspace) }.sorted()
        let before = Set(try servicePIDs())
        if !before.isEmpty {
            if let held = identifier(of: workspace, in: try reachable()), isWindow(held) { throw Refusal(leftToXcode(workspace)) }
            let stopped = try run(["/usr/bin/xcrun", "mcp-server", "stop"], 30)
            guard stopped.status == 0 else { throw Refusal("`xcrun mcp-server stop` failed: \(stopped.stderr)") }
            // Another session may start a new one at any moment: only the old one has to be gone.
            for _ in 0..<15 where try !before.isDisjoint(with: servicePIDs()) { pause(1) }
            guard try before.isDisjoint(with: servicePIDs()) else { throw Refusal("Xcode's service did not stop within 15 seconds") }
        }
        do { return (try open(workspace, timeout: timeout, progress: progress), closed) } catch {
            throw Refusal("\(error)" + (closed.isEmpty ? "" : " Also closed in the service: " + closed.joined(separator: ", ")))
        }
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
        // A window of Xcode.app is the user's own, and is never closed.
        let held = try reachable(in: session, timeout: 30).filter { real($0.value) == real(workspace) && !isWindow($0.key) }.keys.sorted()
        guard !held.isEmpty else { return "\(workspace) is not open in Xcode's service" }
        for identifier in held {
            let answer = try session.call("XcodeCloseWorkspace", ["workspaceIdentifier": identifier], timeout: 30)
            guard answer["isError"] as? Bool != true else { throw Refusal("Xcode's service did not close \(workspace): \(words(of: answer).prefix(300))") }
        }
        return "closed \(workspace) in Xcode's service"
    }
}

import CryptoKit
import Foundation
import ToolKit

public struct ServiceStatus: Equatable {
    /// Headless mode is on: `sudo xcrun mcp-server enable` was run once.
    public var enabled: Bool
    public var running: Bool
    /// The paths of the workspaces the service has open, as it spells them.
    public var open: [String]
}

public let approveInXcode = "Approve the request in Xcode's dialog, or find its id with `xcrun mcp-server status` and run "
    + "`sudo xcrun mcp-server approve <id>`; then run this again."

public let enableHeadless = "Xcode's headless mode is off. Turn it on once, in a terminal: sudo xcrun mcp-server enable"

/// What every command of the plugin works with: Apple's commands, the environment, the plugin's
/// own state, and Xcode's bridge. Tests pass stand-ins for each.
public struct XcodeTools {
    public var run: Runner
    public var environment: [String: String]
    /// Where the plugin keeps what it remembers.
    public var home: String
    /// Starts a conversation with the bridge, pinned to the headless service.
    public var connect: () throws -> BridgeSession
    /// Starts opening a workspace in the background, and returns the file its result lands in.
    public var startOpening: (_ workspace: String) -> String?
    public var pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    /// Seconds one lookup by the guard may take.
    public var lookupTimeout: TimeInterval = 5

    public init(run: @escaping Runner, environment: [String: String], home: String? = nil,
                connect: @escaping () throws -> BridgeSession, startOpening: @escaping (String) -> String?) {
        self.run = run
        self.environment = environment
        self.home = home ?? environment["IOS_XCODE_HOME"]
            ?? (environment["HOME"] ?? NSHomeDirectory()) + "/Library/Application Support/ios-dev-tools/xcode"
        self.connect = connect
        self.startOpening = startOpening
    }

    // MARK: Xcode

    public func developerDirectory() throws -> String {
        if let set = environment["DEVELOPER_DIR"], !set.isEmpty {
            // Apple's tools take the application's path here as well as its Developer folder.
            let path = URL(fileURLWithPath: set).path
            return FileManager.default.fileExists(atPath: path + "/Contents/Developer") ? path + "/Contents/Developer" : path
        }
        let said = try run(["/usr/bin/xcode-select", "-p"], 10)
        let path = said.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard said.status == 0, !path.isEmpty else { throw Refusal("no Xcode is selected: sudo xcode-select -s /Applications/Xcode.app") }
        return path
    }

    /// The selected Xcode's build, as "27C47".
    public func xcodeBuild() -> String? {
        guard let developer = try? developerDirectory() else { return nil }
        let file = URL(fileURLWithPath: developer).deletingLastPathComponent().appendingPathComponent("version.plist")
        if let data = try? Data(contentsOf: file),
           let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let build = list["ProductBuildVersion"] as? String { return build }
        guard let said = try? run(["/usr/bin/xcodebuild", "-version"], 30), said.status == 0 else { return nil }
        return said.text.split(separator: "\n").first { $0.hasPrefix("Build version ") }.map { String($0.dropFirst(14)) }
    }

    public func serviceStatus() throws -> ServiceStatus {
        let said = try run(["/usr/bin/xcrun", "mcp-server", "status", "--format", "json"], 30)
        guard said.status == 0, let answer = try? JSONSerialization.jsonObject(with: said.stdout) as? [String: Any] else {
            throw Refusal("`xcrun mcp-server status` gave no answer. This needs a full Xcode, selected with xcode-select. "
                + (said.stderr.split(separator: "\n").first.map(String.init) ?? ""))
        }
        return ServiceStatus(
            enabled: (answer["permission"] as? [String: Any])?["enabled"] as? Bool ?? false,
            running: answer["running"] as? Bool ?? false,
            open: (answer["openWorkspaces"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String })
    }

    /// The process ids of Xcode's headless service: the program the bridge is pinned to.
    public func servicePIDs() throws -> [String] {
        let service = try developerDirectory() + "/Library/Xcode/Agents/Xcode Service.app/Contents/MacOS/Xcode Service"
        // pgrep reads the path as a pattern: "Xcode (beta).app" must be matched letter for letter.
        return try run(["/usr/bin/pgrep", "-f", "-x", NSRegularExpression.escapedPattern(for: service)], 10)
            .text.split(separator: "\n").map(String.init)
    }

    /// The one service process, started by opening `workspace` when none runs.
    public func pinnedService(launching workspace: String?) throws -> String {
        guard try serviceStatus().enabled else { throw Refusal(enableHeadless) }
        var pids = try servicePIDs()
        if pids.isEmpty {
            guard let workspace else {
                throw Refusal("Xcode's headless service is not running, and there is no workspace to start it with: "
                    + "pass --workspace PATH or set IOS_XCODE_WORKSPACE")
            }
            let opened = try run(["/usr/bin/xcrun", "mcp-server", "open", workspace], 60)
            guard opened.status == 0 else { throw Refusal("`xcrun mcp-server open \(workspace)` failed: \(opened.stderr)") }
            for _ in 0..<30 where pids.isEmpty {
                pause(1)
                pids = try servicePIDs()
            }
        }
        guard pids.count == 1 else { throw Refusal("expected one process of Xcode's headless service, and found \(pids.count)") }
        return pids[0]
    }

    // MARK: what the plugin remembers

    /// One line in the guard's log. Never throws: the log is for a reader, not for the call.
    public func note(_ what: String) { XcodeTools.note(what, in: home) }

    public static func note(_ what: String, in home: String) {
        try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        let line = ISO8601DateFormatter().string(from: Date()) + " " + what + "\n"
        guard let handle = FileHandle(forWritingAtPath: home + "/guard.log") else {
            try? line.write(toFile: home + "/guard.log", atomically: true, encoding: .utf8)
            return
        }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
        try? handle.close()
    }

    private func read(_ name: String) -> Any? {
        (try? Data(contentsOf: URL(fileURLWithPath: home + "/" + name))).flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    private func write(_ name: String, _ value: Any) {
        try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: URL(fileURLWithPath: home + "/" + name), options: .atomic)
    }

    /// identifier → path of every workspace the service was seen to have open.
    public func remembered() -> [String: String] { read("workspaces.json") as? [String: String] ?? [:] }

    public func remember(_ found: [String: String]) { write("workspaces.json", remembered().merging(found) { $1 }) }

    /// The tools of this Xcode build that take a workspace, when the bridge was asked before.
    public func rememberedScopedTools() -> Set<String>? {
        guard let build = xcodeBuild(), let names = read("tools-\(build).json") as? [String] else { return nil }
        return Set(names)
    }

    /// Asks the bridge which tools take a workspace, and remembers the answer for this Xcode build.
    @discardableResult
    public func learnScopedTools(from session: BridgeSession) throws -> Set<String> {
        let scoped = try session.tools(timeout: lookupTimeout).filter {
            (($0["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])?["workspaceIdentifier"] != nil
        }.compactMap { $0["name"] as? String }
        if !scoped.isEmpty, let build = xcodeBuild() { write("tools-\(build).json", scoped.sorted()) }
        return Set(scoped)
    }

    /// The file a background open of `workspace` writes its result to.
    public func resultFile(for workspace: String) -> String {
        let digest = SHA256.hash(data: Data(workspace.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return home + "/open-" + URL(fileURLWithPath: workspace).lastPathComponent + "." + digest + ".last"
    }
}

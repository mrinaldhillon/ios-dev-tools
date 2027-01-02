import Foundation
import ToolKit
@testable import XcodeKit

/// A made-up Mac: a folder for projects, an Xcode with a build number, a headless service that
/// opens and lists workspaces, and a bridge that answers for it. Nothing here is Apple's.
/// It runs one command at a time, whichever thread asks, and a test touches the rest while none runs.
final class Mac: @unchecked Sendable {
    private let running = NSLock()
    let top: String
    var enabled = true
    var pids: [String] = ["100"]
    /// identifier → path, as the service spells it.
    var open: [String: String] = [:]
    /// How the service spells a path it is asked to open.
    var spelling: (String) -> String = { $0 }
    var approved = true
    var bridgeWorks = true
    /// How many diagnostics calls fail before one succeeds.
    var coldCalls = 0
    var payload: String?
    var environment: [String: String]
    /// Swift files that are on disk and in no project: the service knows nothing of them.
    var outsideProject: Set<String> = []
    /// Xcode's approval dialog is up and nobody answers it.
    var dialogUnanswered = false
    /// identifier → path of each window of Xcode.app. The service cannot open such a workspace.
    var windows: [String: String] = [:]
    /// How many opens time out before one succeeds.
    var slowOpens = 0
    /// The service has lost the packages of its workspaces, until it is started again.
    var packagesLost = false
    /// The service's processes once it is stopped: another session may have started it again.
    var pidsAfterStop: [String] = []
    /// The workspaces a background open was started for.
    var opening: [String] = []

    let xcode: String

    init(xcode: String = "Xcode.app") {
        self.xcode = xcode
        top = real(FileManager.default.temporaryDirectory.path) + "/ios-xcode-test-" + UUID().uuidString
        environment = ["HOME": top + "/home", "DEVELOPER_DIR": top + "/\(xcode)/Contents/Developer"]
        make("\(xcode)/Contents/Developer")
        make("home")
        let list = try! PropertyListSerialization.data(fromPropertyList: ["ProductBuildVersion": "99A1"], format: .xml, options: 0)
        try! list.write(to: URL(fileURLWithPath: top + "/\(xcode)/Contents/version.plist"))
    }

    deinit { try? FileManager.default.removeItem(atPath: top) }

    /// Makes a folder under the Mac's top, and returns its path.
    @discardableResult
    func make(_ folder: String) -> String {
        try! FileManager.default.createDirectory(atPath: top + "/" + folder, withIntermediateDirectories: true)
        return top + "/" + folder
    }

    func write(_ file: String, _ text: String = "") {
        make((file as NSString).deletingLastPathComponent)
        try! text.write(toFile: top + "/" + file, atomically: true, encoding: .utf8)
    }

    func exists(_ file: String) -> Bool { FileManager.default.fileExists(atPath: top + "/" + file) }

    /// A repository with one project in it, and the project's path.
    func project(_ name: String = "app") -> String {
        make("\(name)/.git")
        write("\(name)/Sources/Main.swift")
        return make("\(name)/App.xcodeproj")
    }

    /// A repository whose workspace holds the package at its root, as an app's or a library's often does.
    func packageWorkspace(_ name: String = "kit") -> String {
        make("\(name)/.git")
        write("\(name)/Package.swift")
        write("\(name)/Sources/Kit/Kit.swift")
        write("\(name)/Kit.xcworkspace/contents.xcworkspacedata", """
            <?xml version="1.0" encoding="UTF-8"?>
            <Workspace version = "1.0"><FileRef location = "group:"></FileRef><FileRef location = "group:Demo/Demo.xcodeproj"></FileRef></Workspace>
            """)
        return top + "/\(name)/Kit.xcworkspace"
    }

    /// Has the service hold a workspace open, under a new identifier, which is returned.
    @discardableResult
    func serviceOpens(_ path: String) -> String {
        if let held = open.first(where: { $0.value == spelling(path) }) { return held.key }
        let identifier = "workspace-\(open.count + 1)"
        open[identifier] = spelling(path)
        return identifier
    }

    var tools: XcodeTools {
        var tools = XcodeTools(run: run, environment: environment, home: top + "/state", connect: { [self] in
            guard bridgeWorks else { throw Refusal("the bridge is down") }
            if pids.isEmpty { pids = ["100"] }  // as Apple's bridge does, it starts the service
            return Bridge(self)
        }, startOpening: { [self] workspace in
            opening.append(workspace)
            return top + "/state/opening.last"
        })
        tools.pause = { _ in }
        return tools
    }

    private func run(_ argv: [String], _: TimeInterval) throws -> CommandResult { try running.withLock { try answer(argv) } }

    private func answer(_ argv: [String]) throws -> CommandResult {
        func said(_ text: String) -> CommandResult { CommandResult(status: 0, stdout: Data(text.utf8)) }
        switch Array(argv.dropFirst()) {
        case ["mcp-server", "status", "--format", "json"]:
            let answer: [String: Any] = ["permission": ["enabled": enabled], "running": !pids.isEmpty,
                                         "openWorkspaces": open.values.sorted().map { ["path": $0] }]
            return CommandResult(status: 0, stdout: try JSONSerialization.data(withJSONObject: answer))
        case ["mcp-server", "stop"]:
            (open, pids, packagesLost) = ([:], pidsAfterStop, false)
            return said("")
        case let words where words.first == "-f":
            // As pgrep does: the last word is a pattern, matched against the whole command line of each process.
            let service = top + "/\(xcode)/Contents/Developer/Library/Xcode/Agents/Xcode Service.app/Contents/MacOS/Xcode Service"
            let found = (try? Regex(words.last ?? "").wholeMatch(in: service)) ?? nil
            return found == nil ? CommandResult(status: 1) : said(pids.joined(separator: "\n"))
        case ["agent", "plugin", "path", "--plugin-format", "claude"]:
            return payload.map(said) ?? CommandResult(status: 1, stderr: "error: no plugin")
        default:
            return CommandResult(status: 1, stderr: "the made-up Mac has no \(argv.joined(separator: " "))")
        }
    }

    private final class Bridge: BridgeSession {
        let mac: Mac
        init(_ mac: Mac) { self.mac = mac }
        func notify(_: String) {}
        func close() {}

        func request(_ method: String, _ params: [String: Any], timeout _: TimeInterval) throws -> [String: Any] {
            func tool(_ name: String, taking argument: String) -> [String: Any] {
                ["name": name, "inputSchema": ["type": "object", "properties": [argument: ["type": "string"]]]]
            }
            func text(_ words: String) -> [String: Any] { ["result": ["content": [["type": "text", "text": words]]]] }
            switch (method, params["name"] as? String) {
            case ("tools/list", _):
                return ["result": ["tools": [
                    tool("BuildProject", taking: "workspaceIdentifier"), tool("XcodeListSchemes", taking: "workspaceIdentifier"),
                    tool("XcodeCloseWorkspace", taking: "workspaceIdentifier"), tool("DocumentationSearch", taking: "query"),
                ]]]
            case ("tools/call", "XcodeListWorkspaces") where !mac.approved:
                return text("This agent is not approved to use Xcode's tools.")
            case ("tools/call", "XcodeListWorkspaces"):
                let lines = mac.open.merging(mac.windows) { $1 }.sorted { $0.key < $1.key }.map { "* workspaceIdentifier: \($0.key), workspacePath: \($0.value)\n" }.joined()
                return text(String(decoding: try JSONSerialization.data(withJSONObject: ["message": lines]), as: UTF8.self))
            case ("tools/call", "XcodeOpenWorkspace") where mac.dialogUnanswered:
                throw Refusal("Xcode's bridge did not answer tools/call in 30 seconds")
            case ("tools/call", "XcodeOpenWorkspace"):
                guard mac.approved else { return text("This agent is not approved to use Xcode's tools.") }
                let path = (params["arguments"] as? [String: Any])?["path"] as? String ?? ""
                mac.slowOpens -= 1
                if mac.slowOpens >= 0 || mac.windows.values.contains(path) {
                    return text(#"{"type":"error","data":"The operation timed out waiting for hasResolvedInitialRunDestination"}"#)
                }
                return ["result": ["structuredContent": ["workspaceIdentifier": mac.serviceOpens(path), "workspacePath": path]]]
            case ("tools/call", "XcodeCloseWorkspace"):
                // As Xcode's service does: it closes by identifier, and does not know a path.
                let named = (params["arguments"] as? [String: Any])?["workspaceIdentifier"] as? String ?? ""
                guard mac.open.removeValue(forKey: named) != nil else {
                    return ["result": ["isError": true, "content": [["type": "text", "text": "No open workspace matches identifier: \(named)"]]]]
                }
                return text("Closed workspace \(named).")
            case ("tools/call", "XcodeRefreshCodeIssuesInFile")
                where mac.outsideProject.contains((params["arguments"] as? [String: Any])?["filePath"] as? String ?? ""):
                return ["result": ["isError": true, "content": [["type": "text", "text": "File not found in project structure: that file"]]]]
            case ("tools/call", "XcodeRefreshCodeIssuesInFile")
                where mac.packagesLost && ((params["arguments"] as? [String: Any])?["filePath"] as? String ?? "").hasSuffix("Package.swift"):
                return ["result": ["isError": true, "content": [["type": "text", "text": "File not found in project structure: that file"]]]]
            case ("tools/call", "XcodeRefreshCodeIssuesInFile"):
                mac.coldCalls -= 1
                return mac.coldCalls >= 0 ? text(#"{"type":"error","data":"Failed to retrieve diagnostics"}"#)
                    : ["result": ["structuredContent": ["success": true, "diagnosticsCount": 0]]]
            default:
                return ["result": [String: Any]()]
            }
        }
    }
}

public import Foundation
import SuiteVersion
import ToolKit

/// One conversation with Xcode's MCP bridge: a request and its answer at a time. Tests pass a stand-in.
public protocol BridgeSession: AnyObject {
    /// The whole JSON-RPC answer to one request. Throws when none comes in `timeout` seconds.
    func request(_ method: String, _ params: [String: Any], timeout: TimeInterval) throws -> [String: Any]
    func notify(_ method: String)
    func close()
}

extension BridgeSession {
    /// The greeting every MCP conversation starts with.
    public func start(as client: String, timeout: TimeInterval) throws {
        _ = try request("initialize", ["protocolVersion": "2025-06-18", "capabilities": [String: Any](),
                                       "clientInfo": ["name": client, "version": suiteVersion]], timeout: timeout)
        notify("notifications/initialized")
    }

    /// One tool call's result.
    public func call(_ tool: String, _ arguments: [String: Any] = [:], timeout: TimeInterval) throws -> [String: Any] {
        try request("tools/call", ["name": tool, "arguments": arguments], timeout: timeout)["result"] as? [String: Any] ?? [:]
    }

    /// The tools the bridge serves, by name.
    public func tools(timeout: TimeInterval) throws -> [[String: Any]] {
        let result = try request("tools/list", [:], timeout: timeout)["result"] as? [String: Any]
        return (result?["tools"] as? [[String: Any]] ?? []).filter { $0["name"] is String }
            .sorted { ($0["name"] as? String ?? "") < ($1["name"] as? String ?? "") }
    }
}

/// A result's words. A pinned bridge wraps a list as `{"message": "..."}`: the message is the words.
func words(of result: [String: Any]) -> String {
    if let message = (result["structuredContent"] as? [String: Any])?["message"] as? String { return message }
    let text = (result["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
    if let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], let message = object["message"] as? String {
        return message
    }
    return text
}

/// A result's fields, when it carries any.
func fields(of result: [String: Any]) -> [String: Any] {
    if let structured = result["structuredContent"] as? [String: Any] { return structured }
    let text = (result["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
    return (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
}

/// What Xcode answers to a program it has not approved.
func refusedByXcode(_ result: [String: Any]) -> Bool { words(of: result).contains("approved to use Xcode") }

/// identifier → path for each workspace in a `XcodeListWorkspaces` answer, or in a refusal that lists them.
func workspaces(listedIn text: String) -> [String: String] {
    var found: [String: String] = [:]
    for line in text.split(separator: "\n") {
        guard let identifier = line.range(of: "workspaceIdentifier: "), let path = line.range(of: "workspacePath: ") else { continue }
        let name = line[identifier.upperBound...].prefix { $0 != "," }.trimmingCharacters(in: .whitespaces)
        found[name] = line[path.upperBound...].trimmingCharacters(in: .whitespaces)
    }
    return found
}

/// The bridge as a child process: Apple's `xcrun mcpbridge`, one JSON message a line.
public final class ProcessBridge: BridgeSession, @unchecked Sendable {
    private let process = Process()
    private let toBridge = Pipe()
    private let fromBridge = Pipe()
    private let condition = NSCondition()
    private var lines: [String] = []
    private var ended = false
    private var lastID = 0

    public init(_ argv: [String], environment: [String: String], directory: String? = nil) throws {
        process.executableURL = URL(fileURLWithPath: argv[0])
        process.arguments = Array(argv.dropFirst())
        process.environment = environment
        if let directory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
        process.standardInput = toBridge
        process.standardOutput = fromBridge
        // Never a pipe nobody reads: a full one blocks the bridge, which then looks like a stuck service.
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw Refusal("\(argv[0]) did not start: \(error.localizedDescription)") }
        Thread.detachNewThread { [self] in
            var pending = Data()
            while true {
                let chunk = fromBridge.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                while let newline = pending.firstIndex(of: 10) {
                    let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                    pending.removeSubrange(pending.startIndex...newline)
                    condition.lock(); lines.append(line); condition.signal(); condition.unlock()
                }
            }
            condition.lock(); ended = true; condition.signal(); condition.unlock()
        }
    }

    private func send(_ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(10)
        try? toBridge.fileHandleForWriting.write(contentsOf: data)
    }

    public func notify(_ method: String) { send(["jsonrpc": "2.0", "method": method]) }

    public func request(_ method: String, _ params: [String: Any], timeout: TimeInterval) throws -> [String: Any] {
        lastID += 1
        send(["jsonrpc": "2.0", "id": lastID, "method": method, "params": params])
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        while true {
            while !lines.isEmpty {
                let line = lines.removeFirst()
                if let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                   message["id"] as? Int == lastID { return message }
            }
            if ended { throw Refusal("Xcode's bridge closed before it answered \(method)") }
            if !condition.wait(until: deadline) { throw Refusal("Xcode's bridge did not answer \(method) in \(Int(timeout)) seconds") }
        }
    }

    /// The end of its input is how a bridge is told to finish; one that does not is stopped.
    public func close() {
        try? toBridge.fileHandleForWriting.close()
        let deadline = Date().addingTimeInterval(1)
        while process.isRunning, Date() < deadline { usleep(20_000) }
        if process.isRunning { process.terminate() }
    }
}

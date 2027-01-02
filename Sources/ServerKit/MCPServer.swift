import Foundation
import MCP
import Synchronization
public import ToolKit

/// The suite's tools as a server of the Model Context Protocol, over standard input and output. The protocol is its own SDK's:
/// here each tool is registered with it, and its blocking work is kept off Swift's few threads.
public struct MCPServer {
    /// What a call does that arrives while another runs.
    public enum Calls: Sendable { case sideBySide, oneAtATime }

    public let name: String
    public let version: String
    public let instructions: String?
    public let tools: [ToolKit.Tool]
    public let calls: Calls

    public init(name: String, version: String, instructions: String? = nil, tools: [ToolKit.Tool], calls: Calls) {
        self.name = name
        self.version = version
        self.instructions = instructions
        self.tools = tools
        self.calls = calls
    }

    /// Serves until standard input closes.
    public func serve() async throws { try await start(on: StdioTransport())() }

    /// Starts to serve, and gives what waits for the end.
    func start(on transport: any Transport) async throws -> @Sendable () async throws -> Void {
        let server = Server(name: name, version: version, instructions: instructions)
        let queue = DispatchQueue(label: "\(name).calls", attributes: calls == .sideBySide ? .concurrent : []), running = DispatchGroup()
        for tool in tools {
            let listed = MCP.Tool(name: tool.name, description: tool.description, inputSchema: try value(tool.inputSchema), annotations: tool.readOnly ? [.readOnly] : [])
            let (name, reads, goesByFolder, check, call) = (tool.name, tool.readOnly, tool.goesByFolder, tool.check, tool.call)
            await server.addTool(listed) { arguments, context in
                let arguments = try JSONEncoder().encode(arguments)
                var folder: String?
                if context.clientCapabilities?.roots != nil, goesByFolder(try object(arguments)) {
                    // Asked in each call: a session can enter a git worktree, and its servers stay where they were started.
                    guard let roots = context.inputResponses?["folder"] else { return .inputRequired(.requests(["folder": .listRoots()])) }
                    folder = roots.roots?.first.flatMap { URL(string: $0.uri) }.flatMap { $0.isFileURL ? $0.path(percentEncoded: false) : nil }
                }
                let cancelled = Flag()
                return await withTaskCancellationHandler {
                    await withCheckedContinuation { [folder] answered in
                        queue.async(group: running) {
                            guard !cancelled.isUp else { return answered.resume(returning: .error("cancelled")) }
                            answered.resume(returning: Call.$isCancelled.withValue({ reads && cancelled.isUp }) {
                                Call.$folder.withValue(folder) { answer(of: name, check, call, arguments) }
                            })
                        }
                    }
                } onCancel: { cancelled.raise() }
            }
        }
        try await server.start(transport: transport)
        return {
            try await server.waitUntilFinished()
            // A call that changes something, a device say, is not cut off by the end of the session.
            await withCheckedContinuation { ended in running.notify(queue: .global()) { ended.resume() } }
        }
    }
}

/// Says to a thread that no task runs on that the client has taken the call back.
private final class Flag: Sendable {
    private let up = Atomic(false)
    var isUp: Bool { up.load(ordering: .relaxed) }
    func raise() { up.store(true, ordering: .relaxed) }
}

/// What a tool says, as the protocol carries it. A tool that refuses or fails has an answer too: the model reads why, and can correct its call.
private func answer(of name: String, _ check: ([String: Any]) throws -> Void, _ call: ([String: Any]) throws -> ToolAnswer, _ arguments: Data) -> CallTool.Result {
    do {
        let arguments = try object(arguments)
        try check(arguments)
        switch try call(arguments) {
        case .text(let text): return .text(text)
        case .jpeg(let data): return .image(data, mimeType: "image/jpeg")
        }
    } catch let refusal as Refusal {
        return .error(refusal.message)
    } catch {
        return .error("\(name) failed: \(error.localizedDescription)")
    }
}

private func object(_ arguments: Data) throws -> [String: Any] { try JSONSerialization.jsonObject(with: arguments) as? [String: Any] ?? [:] }

private func value(_ object: [String: Any]) throws -> Value {
    try JSONDecoder().decode(Value.self, from: JSONSerialization.data(withJSONObject: object))
}

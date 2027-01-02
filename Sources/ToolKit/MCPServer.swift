public import Foundation

/// What a tool answers with: words, or a picture.
public enum ToolAnswer: Equatable {
    case text(String)
    case jpeg(Data)
}

/// One tool a server offers. `call` returns the answer, or throws a `Refusal`.
public struct Tool {
    public let name: String
    public let description: String
    public let inputSchema: [String: Any]
    public let call: ([String: Any]) throws -> ToolAnswer
    /// The argument a bare word on the command line stands for: `show-api View` is `show-api --api View`.
    public let primary: String?
    /// Whether a call changes nothing. In plan mode Claude Code refuses every tool that does not say so.
    public let readOnly: Bool

    public init(
        name: String, description: String,
        inputSchema: [String: Any] = ["type": "object", "properties": [String: Any]()],
        primary: String? = nil, readOnly: Bool = false,
        call: @escaping ([String: Any]) throws -> ToolAnswer
    ) {
        self.primary = primary
        self.readOnly = readOnly
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.call = call
    }
}

/// A Model Context Protocol server over standard input and output: one JSON-RPC message a line.
public struct MCPServer {
    public static let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    public let name: String
    public let version: String
    public let instructions: String?
    public let tools: [Tool]

    public init(name: String, version: String, instructions: String? = nil, tools: [Tool]) {
        self.name = name
        self.version = version
        self.instructions = instructions
        self.tools = tools
    }

    /// Serves until standard input closes.
    public func serve() {
        while let line = readLine(strippingNewline: true) {
            guard let answer = reply(to: line) else { continue }
            print(answer)
            fflush(stdout)
        }
    }

    /// The answer to one message, or nil when the message asks for none.
    public func reply(to line: String) -> String? {
        if line.allSatisfy(\.isWhitespace) { return nil }
        guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        else {
            return encode(["jsonrpc": "2.0", "id": NSNull(),
                           "error": ["code": -32700, "message": "the message is not a JSON object"]])
        }
        // A message with no id is a notification: it gets no answer.
        guard let id = message["id"], !(id is NSNull) else { return nil }
        let method = message["method"] as? String ?? ""
        let params = message["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            var result: [String: Any] = [
                "protocolVersion": Self.protocolVersions.contains(asked) ? asked : Self.protocolVersions[0],
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": name, "version": version],
            ]
            if let instructions { result["instructions"] = instructions }
            return encode(["jsonrpc": "2.0", "id": id, "result": result])
        case "ping":
            return encode(["jsonrpc": "2.0", "id": id, "result": [String: Any]()])
        case "tools/list":
            let listed = tools.map {
                (["name": $0.name, "description": $0.description, "inputSchema": $0.inputSchema] as [String: Any])
                    .merging($0.readOnly ? ["annotations": ["readOnlyHint": true]] : [:]) { $1 }
            }
            return encode(["jsonrpc": "2.0", "id": id, "result": ["tools": listed]])
        case "tools/call":
            let asked = params["name"] as? String ?? ""
            guard let tool = tools.first(where: { $0.name == asked }) else {
                return encode(["jsonrpc": "2.0", "id": id,
                               "error": ["code": -32602, "message": "no tool is named \"\(asked)\". There are: " + tools.map(\.name).joined(separator: ", ")]])
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            var content: [String: Any]
            var failed = false
            do {
                try tool.check(arguments)
                switch try tool.call(arguments) {
                case .text(let text): content = ["type": "text", "text": text]
                case .jpeg(let data):
                    content = ["type": "image", "mimeType": "image/jpeg", "data": data.base64EncodedString()]
                }
            } catch let refusal as Refusal {
                content = ["type": "text", "text": refusal.message]
                failed = true
            } catch {
                content = ["type": "text", "text": "\(asked) failed: \(error.localizedDescription)"]
                failed = true
            }
            return encode(["jsonrpc": "2.0", "id": id, "result": ["content": [content], "isError": failed]])
        default:
            return encode(["jsonrpc": "2.0", "id": id,
                           "error": ["code": -32601, "message": "no method is named \"\(method)\""]])
        }
    }

    private func encode(_ object: [String: Any]) -> String {
        let data = try? JSONSerialization.data(
            withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data ?? Data("{}".utf8), as: UTF8.self)
    }
}

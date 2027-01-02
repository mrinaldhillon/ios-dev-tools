public import Foundation

/// What a tool answers with: words, or a picture.
public enum ToolAnswer: Equatable, Sendable {
    case text(String)
    case jpeg(Data)
}

/// One tool a server offers. `call` returns the answer, or throws a `Refusal`.
public struct Tool {
    public let name: String
    public let description: String
    public let inputSchema: [String: Any]
    /// Refuses an argument that a closed schema does not name: ignored, it would change what is answered and say nothing.
    public let check: @Sendable ([String: Any]) throws -> Void
    public let call: @Sendable ([String: Any]) throws -> ToolAnswer
    /// The argument a bare word on the command line stands for: `show-api View` is `show-api --api View`.
    public let primary: String?
    /// Whether a call changes nothing. In plan mode Claude Code refuses every tool that does not say so.
    public let readOnly: Bool
    /// Whether the call with these arguments is about the folder that the client works in, which is then in `Call.folder`.
    public let goesByFolder: @Sendable ([String: Any]) -> Bool

    public init(
        name: String, description: String,
        inputSchema: [String: Any] = ["type": "object", "properties": [String: Any]()],
        primary: String? = nil, readOnly: Bool = false, goesByFolder: @escaping @Sendable ([String: Any]) -> Bool = { _ in false },
        call: @escaping @Sendable ([String: Any]) throws -> ToolAnswer
    ) {
        self.primary = primary
        self.readOnly = readOnly
        self.goesByFolder = goesByFolder
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.call = call
        let known = inputSchema["additionalProperties"] as? Bool == false ? (inputSchema["properties"] as? [String: Any] ?? [:]).keys.sorted() : nil
        check = { input in
            guard let known, let unknown = input.keys.sorted().first(where: { !known.contains($0) }) else { return }
            throw Refusal("\(unknown): \(name) has no such argument. It takes " + (known.isEmpty ? "none" : known.joined(separator: ", ")))
        }
    }
}

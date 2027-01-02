import Foundation
import MCP
@testable import ServerKit
import Synchronization
import Testing
import ToolKit

/// Asks a server as a client of the protocol's SDK does, in this process. `roots`: the folders that the client says it works in.
private func asking<Found: Sendable>(
    _ server: MCPServer, as configuration: Client.Configuration = .handshake, roots: [String]? = nil,
    _ ask: @Sendable (Client, Client.ConnectionInfo) async throws -> Found
) async throws -> Found {
    let (near, far) = InMemoryTransport.makePair()
    let ended = try await server.start(on: far)
    let client = Client(name: "test", version: "1", capabilities: roots == nil ? .init() : .init(roots: .init()), configuration: configuration)
    if let roots { await client.setHandler(for: ListRoots.self) { _, _ in .init(roots: roots.map { Root(uri: $0) }) } }
    let found: Result<Found, any Error>
    do { found = .success(try await ask(client, try await client.connect(transport: near))) } catch { found = .failure(error) }
    await client.disconnect()
    try await ended()
    return try found.get()
}

private func said(_ result: CallTool.Result) -> String { result.content.compactMap(\.textValue).joined() }

private var sample: MCPServer { MCPServer(name: "sample", version: "1.2.3", instructions: "Ask echo.", tools: [
    ToolKit.Tool(name: "echo", description: "Says it back.", inputSchema: [
        "type": "object", "additionalProperties": false, "properties": ["text": ["type": "string"], "times": ["type": "integer", "minimum": 1]] as [String: Any],
    ], readOnly: true) { input in
        .text("you said \(input["text"] as? String ?? "nothing") \(try Input(input).whole("times", default: 1, from: 1, to: 9)) times")
    },
    ToolKit.Tool(name: "never", description: "Always refuses.") { _ in throw Refusal("not on a phone") },
    ToolKit.Tool(name: "broken", description: "Fails.") { _ in throw CocoaError(.fileNoSuchFile) },
    ToolKit.Tool(name: "look", description: "A picture.") { _ in .jpeg(Data([1, 2, 3])) },
], calls: .oneAtATime) }

@Test func aServerSaysWhatItIsAndListsItsTools() async throws {
    let (info, instructions, tools) = try await asking(sample) { client, connection in
        (connection.serverInfo, connection.instructions, try await client.listTools().tools)
    }
    #expect(info?.name == "sample" && info?.version == "1.2.3" && instructions == "Ask echo.")
    #expect(tools.map(\.name) == ["echo", "never", "broken", "look"] && tools[0].description == "Says it back.")
    #expect(tools[0].inputSchema == ["type": "object", "additionalProperties": false, "properties": ["text": ["type": "string"], "times": ["type": "integer", "minimum": 1]]])
    #expect(tools[1].inputSchema == ["type": "object", "properties": [:]])
    // In plan mode Claude Code refuses a tool that does not say it only reads.
    #expect(tools.map(\.annotations.readOnlyHint) == [true, nil, nil, nil])
}

@Test func aCallGivesTheToolsAnswerOrWhyThereIsNone() async throws {
    try await asking(sample) { client, _ in
        let echo = try await client.callTool(name: "echo", arguments: ["text": "hi", "times": 3])
        #expect(said(echo) == "you said hi 3 times" && echo.isError != true)
        #expect(said(try await client.callTool(name: "echo")) == "you said nothing 1 times")
        let refused = try await client.callTool(name: "never")
        #expect(said(refused) == "not on a phone" && refused.isError == true)
        let failed = try await client.callTool(name: "broken")
        #expect(said(failed).hasPrefix("broken failed: ") && failed.isError == true)
        let unknown = try await client.callTool(name: "echo", arguments: ["txet": "hi"])
        #expect(said(unknown) == "txet: echo has no such argument. It takes text, times" && unknown.isError == true)
        #expect(try await client.callTool(name: "look").content == [.image(Data([1, 2, 3]), mimeType: "image/jpeg")])
        await #expect(throws: MCPError.self) { try await client.callTool(name: "nonsense") }
    }
}

@Test func aShortCallIsAnsweredWhileALongOneRuns() async throws {
    let isShortAnswered = DispatchSemaphore(value: 0)
    let server = MCPServer(name: "t", version: "1", tools: [
        ToolKit.Tool(name: "long", description: "") { _ in .text(isShortAnswered.wait(timeout: .now() + 5) == .success ? "after the short one" : "before the short one") },
        ToolKit.Tool(name: "short", description: "") { _ in .text("short") },
    ], calls: .sideBySide)
    try await asking(server) { client, _ in
        let long = try await client.startToolCall(name: "long")
        #expect(said(try await client.callTool(name: "short")) == "short")
        isShortAnswered.signal()
        #expect(said(try await long.value) == "after the short one")
    }
}

@Test func aToolThatGoesByTheClientsFolderIsToldTheOneItWorksInNow() async throws {
    let server = MCPServer(name: "t", version: "1", tools: [
        ToolKit.Tool(name: "here", description: "", goesByFolder: { $0["path"] == nil }) { _ in .text(Call.folder ?? "none") },
    ], calls: .sideBySide)
    for configuration in [Client.Configuration.handshake, .default] {
        let (bare, named) = try await asking(server, as: configuration, roots: ["file:///a%20b/c", "file:///d"]) { client, _ in
            (said(try await client.callTool(name: "here")), said(try await client.callTool(name: "here", arguments: ["path": "/x"])))
        }
        #expect(bare == "/a b/c" && named == "none")
        let without = try await asking(server, as: configuration) { client, _ in said(try await client.callTool(name: "here")) }
        #expect(without == "none")
    }
}

/// Counts the calls that are in it at once.
private final class Room: Sendable {
    private let inside = Mutex((now: 0, most: 0, done: 0))
    var most: Int { inside.withLock(\.most) }
    var done: Int { inside.withLock(\.done) }
    func visit(_ seconds: Double) {
        inside.withLock { $0.now += 1; $0.most = max($0.most, $0.now) }
        Thread.sleep(forTimeInterval: seconds)
        inside.withLock { $0.now -= 1; $0.done += 1 }
    }
}

@Test func aServerThatTakesOneCallAtATimeNeverRunsTwo() async throws {
    let room = Room()
    let server = MCPServer(name: "t", version: "1", tools: [ToolKit.Tool(name: "visit", description: "") { _ in room.visit(0.005); return .text("") }], calls: .oneAtATime)
    try await asking(server) { client, _ in
        try await withThrowingTaskGroup { calls in
            for _ in 1...20 { calls.addTask { _ = try await client.callTool(name: "visit") } }
            try await calls.waitForAll()
        }
    }
    #expect(room.most == 1 && room.done == 20)
}

@Test func aCancelledCallStopsItsCommandUnlessItChangesSomething() async throws {
    let room = Room(), begun = DispatchSemaphore(value: 0)
    let server = MCPServer(name: "t", version: "1", tools: [
        ToolKit.Tool(name: "read", description: "", readOnly: true) { _ in
            begun.signal()
            _ = try SystemCommand.run(["/bin/sleep", "30"], timeout: 60)
            return .text("")
        },
        ToolKit.Tool(name: "change", description: "") { _ in
            begun.signal()
            _ = try SystemCommand.run(["/bin/sleep", "0.3"], timeout: 60)
            room.visit(0)
            return .text("")
        },
        ToolKit.Tool(name: "next", description: "") { _ in .text("\(room.done)") },
    ], calls: .oneAtATime)
    let start = Date()
    try await asking(server) { client, _ in
        for (name, done) in [("read", "0"), ("change", "1")] {
            let call = try await client.startToolCall(name: name)
            await withCheckedContinuation { told in DispatchQueue.global().async { begun.wait(); told.resume() } }
            await call.cancel()
            #expect(said(try await client.callTool(name: "next")) == done)
        }
    }
    #expect(Date().timeIntervalSince(start) < 10)
}

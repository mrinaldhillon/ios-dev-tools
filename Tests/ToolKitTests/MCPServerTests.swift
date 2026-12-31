import Foundation
import Testing
import ToolKit

private func object(_ text: String?) throws -> [String: Any] {
    let data = Data(try #require(text).utf8)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private var server: MCPServer { MCPServer(name: "sample", version: "1.2.3", tools: [
    Tool(name: "echo", description: "Says it back.") { .text("you said \($0["text"] as? String ?? "nothing")") },
    Tool(name: "never", description: "Always refuses.") { _ in throw Refusal("not on a phone") },
]) }

@Test func initializeNamesTheServerAndKeepsTheClientsProtocol() throws {
    let answer = try object(server.reply(
        to: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#))
    let result = try #require(answer["result"] as? [String: Any])
    #expect(result["protocolVersion"] as? String == "2025-03-26")
    #expect((result["serverInfo"] as? [String: Any])?["name"] as? String == "sample")
}

@Test func anUnknownProtocolGetsTheNewestOne() throws {
    let answer = try object(server.reply(
        to: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#))
    #expect((answer["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-06-18")
}

@Test func aNotificationGetsNoAnswer() {
    #expect(server.reply(to: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    #expect(server.reply(to: "   ") == nil)
}

@Test func theToolsAreListedWithTheirSchemas() throws {
    let answer = try object(server.reply(to: #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
    let tools = try #require((answer["result"] as? [String: Any])?["tools"] as? [[String: Any]])
    #expect(tools.map { $0["name"] as? String } == ["echo", "never"])
    #expect((tools[0]["inputSchema"] as? [String: Any])?["type"] as? String == "object")
}

@Test func aCallReturnsTheToolsText() throws {
    let answer = try object(server.reply(
        to: #"{"jsonrpc":"2.0","id":"a","method":"tools/call","params":{"name":"echo","arguments":{"text":"hi"}}}"#))
    #expect(answer["id"] as? String == "a")
    let result = try #require(answer["result"] as? [String: Any])
    #expect(result["isError"] as? Bool == false)
    #expect((result["content"] as? [[String: Any]])?.first?["text"] as? String == "you said hi")
}

@Test func aRefusalIsAnErrorResultWithItsReason() throws {
    let answer = try object(server.reply(
        to: #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"never"}}"#))
    let result = try #require(answer["result"] as? [String: Any])
    #expect(result["isError"] as? Bool == true)
    #expect((result["content"] as? [[String: Any]])?.first?["text"] as? String == "not on a phone")
}

@Test func anArgumentThatIsNotThereIsRefusedWithTheOnesThatAre() throws {
    let strict = MCPServer(name: "sample", version: "1", tools: [
        Tool(name: "new", description: "", inputSchema: ["type": "object", "properties": ["ios": ["type": "string"], "limit": ["type": "integer"]],
                                                         "additionalProperties": false]) { _ in .text("iOS 27") },
    ])
    let answer = try object(strict.reply(to: #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"new","arguments":{"release":"26"}}}"#))
    let result = try #require(answer["result"] as? [String: Any])
    #expect(result["isError"] as? Bool == true)
    #expect((result["content"] as? [[String: Any]])?.first?["text"] as? String == "release: new has no such argument. It takes ios, limit")
    let unknown = try object(strict.reply(to: #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"old"}}"#))
    #expect((unknown["error"] as? [String: Any])?["message"] as? String == "no tool is named \"old\". There are: new")
    #expect(throws: Refusal.self) { try arguments(from: [#"{"release": "26"}"#], for: strict.tools[0]) }
}

@Test func anUnknownToolOrMethodOrBrokenMessageIsAProtocolError() throws {
    let tool = try object(server.reply(
        to: #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"nope"}}"#))
    #expect((tool["error"] as? [String: Any])?["code"] as? Int == -32602)
    let method = try object(server.reply(to: #"{"jsonrpc":"2.0","id":5,"method":"resources/list"}"#))
    #expect((method["error"] as? [String: Any])?["code"] as? Int == -32601)
    let broken = try object(server.reply(to: "{not json"))
    #expect((broken["error"] as? [String: Any])?["code"] as? Int == -32700)
}

@Test func aCommandsOutputAndStatusComeBack() throws {
    let done = try SystemCommand.run(["/bin/sh", "-c", "printf out; printf err >&2; exit 3"], timeout: 10)
    #expect(done.text == "out")
    #expect(done.stderr == "err")
    #expect(done.status == 3)
}

@Test func aCommandThatRunsTooLongOrIsNoLongerWantedIsStopped() {
    #expect(throws: Refusal("/bin/sleep 30 did not finish in 0 seconds and was stopped")) {
        try SystemCommand.run(["/bin/sleep", "30"], timeout: 0.2)
    }
    let begun = Date()
    #expect(throws: Refusal("/bin/sleep 30 was stopped")) {
        try SystemCommand.run(["/bin/sleep", "30"], timeout: 60) { Date().timeIntervalSince(begun) > 0.2 }
    }
}

@Test func runningACommandLeavesNoFileOpen() throws {
    func open() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0 }
    let before = open()
    for _ in 0..<12 { _ = try SystemCommand.run(["/usr/bin/true"], timeout: 10) }
    #expect(open() <= before + 2)
}

@Test func aToolThatOnlyReadsIsListedAsOne() throws {
    let server = MCPServer(name: "t", version: "1", tools: [
        Tool(name: "look", description: "reads", readOnly: true) { _ in .text("") },
        Tool(name: "write", description: "changes") { _ in .text("") },
    ])
    let answer = try object(server.reply(to: #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
    let tools = try #require((answer["result"] as? [String: Any])?["tools"] as? [[String: Any]])
    #expect((tools[0]["annotations"] as? [String: Bool]) == ["readOnlyHint": true])
    #expect(tools[1]["annotations"] == nil)
}

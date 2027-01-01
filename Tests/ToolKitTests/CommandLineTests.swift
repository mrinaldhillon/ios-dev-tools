import Foundation
import Testing
import ToolKit

private var tool: Tool { Tool(
    name: "sample", description: "A sample.",
    inputSchema: ["type": "object", "properties": [
        "name": ["type": "string"], "keepRunning": ["type": "boolean"], "limit": ["type": "integer"],
    ]],
    primary: "name") { _ in .text("") } }

@Test func aBareWordIsTheMainArgumentAndFlagsAreTheOthers() throws {
    let found = try arguments(from: ["Widget", "--keep-running", "--limit", "3"], for: tool)
    #expect(found["name"] as? String == "Widget")
    #expect(found["keepRunning"] as? Bool == true)
    #expect(found["limit"] as? Double == 3)
    #expect(try arguments(from: ["--name", "Widget"], for: tool)["name"] as? String == "Widget")
}

@Test func oneJSONObjectIsTakenAsItIs() throws {
    #expect(try arguments(from: [#"{"name": "Widget", "limit": 2}"#], for: tool)["limit"] as? Int == 2)
}

@Test func anArgumentThatIsAnObjectIsGivenAsJSON() throws {
    let tool = Tool(name: "sample", description: "A sample.",
                    inputSchema: ["type": "object", "properties": ["payload": ["type": "object"]]]) { _ in .text("") }
    let found = try arguments(from: ["--payload", #"{"aps": {"badge": 3}}"#], for: tool)["payload"] as? [String: Any]
    #expect((found?["aps"] as? [String: Any])?["badge"] as? Int == 3)
    #expect(throws: Refusal.self) { try arguments(from: ["--payload", "badge"], for: tool) }
}

@Test func whatAToolDoesNotTakeIsRefused() {
    #expect(throws: Refusal.self) { try arguments(from: ["--colour", "red"], for: tool) }
    #expect(throws: Refusal.self) { try arguments(from: ["one", "two"], for: tool) }
    #expect(throws: Refusal.self) { try arguments(from: ["one", "--name", "two"], for: tool) }
    #expect(throws: Refusal.self) { try arguments(from: ["--limit", "many"], for: tool) }
    #expect(throws: Refusal.self) { try arguments(from: ["{not json"], for: tool) }
}

@Test func anArgumentThatIsAListTakesEveryBareWordAndEachUseOfItsFlag() throws {
    let tool = Tool(name: "sample", description: "A sample.",
                    inputSchema: ["type": "object", "properties": ["phrases": ["type": "array"], "limit": ["type": "integer"]]], primary: "phrases") { _ in .text("") }
    let found = try arguments(from: ["one two", "three", "--limit", "3", "--phrases", "four"], for: tool)
    #expect(found["phrases"] as? [String] == ["one two", "three", "four"])
    #expect(found["limit"] as? Double == 3)
}

@Test func aWrongArgumentIsAnsweredWithTheOnesThereAreAsAShellSpellsThem() {
    #expect { try arguments(from: ["--colour", "red"], for: tool) } throws: {
        "\($0)" == "--colour: sample has no such argument. It takes --keep-running, --limit, --name"
    }
    #expect(help(for: tool, program: "kit").contains("\n  --keep-running  boolean"))
}

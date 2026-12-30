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

@Test func whatAToolDoesNotTakeIsRefused() {
    #expect(throws: Refusal.self) { try arguments(from: ["--colour", "red"], for: tool) }
    #expect(throws: Refusal.self) { try arguments(from: ["one", "two"], for: tool) }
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

@Test func anotherNameOfAToolMayBeTwoWordsAndBringArguments() throws {
    let names = [OtherName("page", for: "guide"), OtherName("hig", for: "guide", before: "/design/"),
                 OtherName("hig search", for: "sample", adding: ["limit": 7], oneText: true)]
    func means(_ words: String...) -> [String] { let (name, rest, _) = OtherName.resolve(words, names); return [name] + rest }
    #expect(means("page", "Vision", "--whole") == ["guide", "Vision", "--whole"])
    #expect(means("hig", "buttons") == ["guide", "/design/buttons"])
    #expect(means("show", "page") == ["show", "page"])
    // Words typed without quotes are one text, and what the name brings holds beside JSON too.
    #expect(means("hig", "search", "date", "picker", "--limit", "3") == ["sample", "date picker", "--limit", "3"])
    #expect(means("hig", "search", #"{"name": "x"}"#) == ["sample", #"{"name": "x"}"#])
    #expect(OtherName.resolve(["hig", "search", "x"], names).adding["limit"] as? Int == 7)
}

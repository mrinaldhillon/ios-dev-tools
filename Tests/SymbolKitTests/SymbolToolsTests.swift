import Foundation
import Testing
@testable import SymbolKit

/// Covers the MCP-facing dispatch layer for `plan_rename`: the tool
/// name, argument parsing, and error-text shape visible to Claude.
/// Deeper planning behavior is exercised by `RenamePlannerTests` and
/// `RequestProcessorTests`; this suite only proves the Dispatcher is
/// wired correctly and produces the expected user-visible strings.
@Suite("The tools' answers")
struct SymbolToolsTests {
    @Test("plan_rename without newName surfaces a structured error")
    func planRenameMissingNewName() async {
        let processor = RequestProcessor()
        let args: [String: Any] = [
            "usr": "s:example"
        ]
        let result = await Dispatcher.handle(
            name: "plan_rename",
            arguments: args,
            processor: processor
        )

        #expect(result.isError == true)
        let text = result.text
        #expect(text.contains("newName"), "expected error text to mention newName, got: \(text)")
    }

    @Test("plan_rename without usr surfaces a structured error")
    func planRenameMissingUSR() async {
        let processor = RequestProcessor()
        let args: [String: Any] = [
            "newName": "Renamed"
        ]
        let result = await Dispatcher.handle(
            name: "plan_rename",
            arguments: args,
            processor: processor
        )

        #expect(result.isError == true)
        let text = result.text
        #expect(text.contains("usr"), "expected error text to mention usr, got: \(text)")
    }

    @Test("plan_rename success path emits a JSON fence carrying the plan")
    func planRenameSuccessEmitsJSONFence() async throws {
        let fixture = try FixtureBuilder.buildCanaryIndex()
        let packageRoot = URL(fileURLWithPath: fixture.sourceDir)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let processor = RequestProcessor()
        let lookup = await processor.handle(Request(
            op: "findSymbol",
            indexStorePath: fixture.storePath,
            symbolName: "UserService"
        ))
        let usr = try #require(lookup.symbols?.first?.usr)

        let args: [String: Any] = [
            "usr": usr,
            "newName": "AccountService",
            "projectPath": packageRoot.path,
            "indexStorePath": fixture.storePath
        ]
        let result = await Dispatcher.handle(
            name: "plan_rename",
            arguments: args,
            processor: processor
        )

        #expect(result.isError != true)
        let text = result.text
        #expect(text.contains("```json"), "expected a json fence, got: \(text)")
        #expect(text.contains("\"newName\" : \"AccountService\""))
        #expect(text.contains("\"usr\""))
        // No truncation banner expected — canary is a small fixture.
        #expect(!text.contains("Plan truncated to"))
    }

    /// A maxRanges below 1 gives one range, as maxResults does, and never
    /// stops the server (a negative cut traps).
    @Test("plan_rename emits the truncation banner when maxRanges caps the plan", arguments: [1, 0, -1])
    func planRenameTruncationBanner(maxRanges: Int) async throws {
        let fixture = try FixtureBuilder.buildCanaryIndex()
        let packageRoot = URL(fileURLWithPath: fixture.sourceDir)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let processor = RequestProcessor()
        let lookup = await processor.handle(Request(
            op: "findSymbol",
            indexStorePath: fixture.storePath,
            symbolName: "UserService"
        ))
        let usr = try #require(lookup.symbols?.first?.usr)

        // maxRanges=1 guarantees truncation on any plan with >1 range.
        // UserService has multiple references in the canary fixture.
        let args: [String: Any] = [
            "usr": usr,
            "newName": "AccountService",
            "projectPath": packageRoot.path,
            "indexStorePath": fixture.storePath,
            "maxRanges": maxRanges
        ]
        let result = await Dispatcher.handle(
            name: "plan_rename",
            arguments: args,
            processor: processor
        )

        #expect(result.isError != true)
        let text = result.text
        #expect(text.contains("Plan truncated to 1 of"))
        #expect(text.contains("Re-invoke with a larger `maxRanges`"))
    }

    @Test("unknown tool name returns an isError result")
    func unknownTool() async {
        let processor = RequestProcessor()
        let result = await Dispatcher.handle(
            name: "not_a_tool",
            arguments: nil,
            processor: processor
        )

        #expect(result.isError == true)
        let text = result.text
        #expect(text.contains("not_a_tool"))
    }
}

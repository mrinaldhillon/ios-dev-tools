import Foundation
import ToolKit

/// The ios-docs plugin's tools. The command line and the MCP server both call these.
public func docsTools(run: @escaping Runner, home: IndexHome = IndexHome()) -> [Tool] {
    let docs = Docs(run: run, home: home)
    func text(_ description: String) -> [String: Any] { ["type": "string", "description": description] }
    let limit: [String: Any] = ["type": "integer", "minimum": 1, "maximum": 200, "description": "how many at most"]
    let module = text("only this module: SwiftUI")

    func tool(_ name: String, _ description: String, _ properties: [String: Any] = [:], needs: String? = nil,
              _ call: @escaping (Input) throws -> ToolAnswer) -> Tool {
        Tool(name: name, description: description,
             inputSchema: ["type": "object", "properties": properties, "required": needs.map { [$0] } ?? [String](),
                           "additionalProperties": false],
             primary: needs ?? properties.keys.first { ["release", "holding"].contains($0) }) { try call(Input($0)) }
    }

    return [
        tool("show", "One type or member of the iOS SDK: whether it exists, its declaration, since which iOS, "
            + "its deprecation and its documentation comment.", [
                "name": text("Type or Type/member, with or without argument labels: List, View/listRowSpacing(_:), View/padding"),
                "module": module, "limit": limit,
                "brief": ["type": "boolean", "description": "the first paragraph of the comment only"],
            ], needs: "name", docs.show),
        tool("members", "What can be called on a type: its own members, and with `inherited` those its protocols give it.", [
            "type": text("a type's name: Gauge"),
            "inherited": ["type": "boolean", "description": "also the members protocols give the type"],
            "limit": limit,
        ], needs: "type", docs.members),
        tool("search", "Declarations of the iOS SDK by name or by words, best match first.", [
            "words": text("a name, or a few words of one: listRowSpacing, gauge current value"),
            "module": module, "kind": text("only this kind: struct, class, protocol, method, property, init, func, enum.case"),
            "limit": limit,
        ], needs: "words", docs.search),
        tool("new", "What an iOS release added: with `module` its declarations, without it a count for each module.", [
            "release": text("27, or 27.2"), "module": module, "limit": limit,
        ], needs: "release", docs.new),
        tool("deprecated", "What a module deprecates, each with what replaces it.", [
            "module": text("a module's name: UIKit"), "limit": limit,
        ], needs: "module", docs.deprecated),
        tool("modules", "The modules the index holds, and how many declarations each has.",
             ["holding": text("only names that hold this text")], docs.modules),
        tool("status", "Which iOS SDK the index was built from, and whether that is the installed one.") { _ in try docs.status() },
    ]
}

public let docsInstructions =
    "Facts about Apple's APIs, read from the iOS SDK installed on this Mac. Before stating that a type or a member "
    + "exists, what its signature is, or since which iOS it is available, look it up: `show` with a name in hand, "
    + "`search` without one, `members` for what a type offers, `new` for what a release added. An answer that says the "
    + "SDK has no such declaration is a fact: do not use the name. How an API is meant to be used is not here: "
    + "that is the documentation's."

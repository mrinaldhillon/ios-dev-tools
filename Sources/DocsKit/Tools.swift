import Foundation
import ToolKit

/// The ios-docs plugin's tools. The command line and the MCP server both call these.
public func docsTools(run: @escaping Runner, home: IndexHome = IndexHome(), guides: Guides = Guides()) -> [Tool] {
    let docs = Docs(run: run, home: home, guides: guides)
    let finder = GuideFinder(guides: guides, home: home)
    func record(_ page: String) -> String? {
        guard case .text(let text)? = try? docs.show(Input(["name": page, "limit": 3]), asPage: true) else { return nil }
        return text
    }
    func text(_ description: String) -> [String: Any] { ["type": "string", "description": description] }
    let limit: [String: Any] = ["type": "integer", "minimum": 1, "maximum": 200, "description": "how many at most"]
    let from: [String: Any] = ["type": "integer", "minimum": 1, "description": "where to read on in a list that was cut"]
    let module = text("only this framework: SwiftUI")

    func tool(_ name: String, _ description: String, _ properties: [String: Any] = [:], needs: String? = nil,
              _ call: @escaping (Input) throws -> ToolAnswer) -> Tool {
        Tool(name: name, description: description,
             inputSchema: ["type": "object", "properties": properties, "required": needs.map { [$0] } ?? [String](),
                           "additionalProperties": false],
             primary: needs ?? properties.keys.first { ["release", "holding", "base"].contains($0) }) { try call(Input($0)) }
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
            "limit": limit, "from": from,
        ], needs: "type", docs.members),
        tool("search", "Declarations of the iOS SDK by name or by words, best match first.", [
            "words": text("a name, or a few words of one: listRowSpacing, gauge current value"),
            "module": module, "kind": text("only this kind: struct, class, protocol, method, property, init, func, enum.case"),
            "limit": limit,
        ], needs: "words", docs.search),
        tool("guides", "Which of Apple's guides cover a subject, best first: articles, tutorials, frameworks' overviews, the Human Interface "
            + "Guidelines; then up to three pages of APIs. It matches words, so write what Apple's page would say, not the question.", [
                "phrases": ["type": "array", "items": ["type": "string"], "minItems": 1, "maxItems": 3,
                            "description": "three different guesses at the page's title or wording, in Apple's terms: for `read a price tag with the camera`, "
                                + "[\"recognizing text in images\", \"scanning data with the camera\", \"text recognition request\"]"],
                "under": text("only one framework, SwiftUI, or `design` for the Human Interface Guidelines. After a miss leave it out: "
                    + "a guide can be filed under another framework"),
                "limit": ["type": "integer", "minimum": 1, "maximum": 50, "description": "how many guides at most: 8"],
            ], needs: "phrases", finder.guides),
        tool("guide", "A page of Apple's documentation by its address, or one section of it: an article, a framework's overview, "
            + "the Human Interface Guidelines, Xcode's documentation. A long page gives its opening and the list of its sections.", [
                "page": text("/documentation/Vision, /documentation/Vision/recognizing-text-in-images#Process-the-Results, "
                    + "/design/Human-Interface-Guidelines/buttons, or an address of developer.apple.com"),
                "contents": ["type": "boolean", "description": "the page's sections and the pages they link to: a framework's table of contents"],
                "whole": ["type": "boolean", "description": "a long page in full"],
                "from": ["type": "integer", "description": "where to read on in an answer that was cut"],
            ], needs: "page") { try guides.guide($0, record: record) },
        tool("new", "What an iOS release added: with `module` its declarations, without it a count for each module.", [
            "release": text("27, or 27.2"), "module": module, "limit": limit, "from": from,
        ], needs: "release", docs.new),
        tool("deprecated", "What a module deprecates, each with what replaces it.", [
            "module": text("a module's name: UIKit"), "limit": limit, "from": from,
        ], needs: "module", docs.deprecated),
        tool("owed", "The look-ups a change owes: each type of the iOS SDK in the Swift lines added since a commit that a recent iOS "
            + "release added, or that is deprecated, with its declaration. Before calling a change finished, and in a review.", [
                "base": text("the commit or branch the change is compared with: main; HEAD, the default, is what is not committed"),
                "directory": text("the absolute path of the project, when it is not the current directory"), "limit": limit,
            ], docs.owed),
        tool("modules", "The modules of the iOS SDK. With `holding`, those whose name or description holds the words, each with what "
            + "it is for: which framework is there for this?", ["holding": text("words: health, barcode")], docs.modules),
        tool("status", "Which iOS SDK the index was built from, whether that is the installed one, and which documentation the guides come from.") { _ in try docs.status() },
    ]
}

public let docsInstructions =
    "Facts about Apple's APIs, read from the iOS SDK and the documentation installed on this Mac. Before stating that a type or a member "
    + "exists, what its signature is, or since which iOS it is available, look it up: `show` with a name in hand, "
    + "`search` without one, `members` for what a type offers, `new` for what a release added. An answer that says the "
    + "SDK has no such declaration is a fact: do not use the name. How an API is meant to be used is in Apple's guides: "
    + "`guides` finds them by three phrases in Apple's own terms, `guide` reads one by its address, and with a framework's address and "
    + "`contents` lists the framework's. "
    + "Where a guide and the SDK differ on a name or a signature, the SDK is right."

import Foundation
public import ToolKit

/// The ios-docs plugin's tools. The command line and the MCP server both call these.
public func docsTools(run: @escaping Runner, home: IndexHome = IndexHome(), guides: Guides = Guides()) -> [Tool] {
    let downloads = Downloads(home: home, run: run), guides = guides.with(home)
    let docs = Docs(run: run, home: home, guides: guides)
    let finder = GuideFinder(guides: guides, home: home)
    @Sendable func record(_ page: String) -> String? {
        guard case .text(let text)? = try? docs.show(Input(["api": page, "limit": 3]), asPage: true) else { return nil }
        return text
    }
    /// An answer with what it has to say of the age of Swift's guides, where it draws on them.
    @Sendable func noted(_ answer: ToolAnswer) -> ToolAnswer {
        guard case .text(let text) = answer, let note = downloads.swiftNote(on: text) else { return answer }
        return .text(text + "\n\n" + note)
    }
    func text(_ description: String) -> [String: Any] { ["type": "string", "description": description] }
    func flag(_ description: String) -> [String: Any] { ["type": "boolean", "description": description] }
    func number(_ description: String, _ least: Int, _ most: Int? = nil) -> [String: Any] {
        ["type": "integer", "minimum": least, "description": description].merging(most.map { ["maximum": $0] } ?? [:]) { $1 }
    }
    // An option has one name and one meaning in every tool.
    let limit = number("how many at most", 1, 200), offset = number("how many entries to skip: for reading on in a list that was cut", 0)
    let framework = text("only this framework: SwiftUI")
    let address = text("/documentation/Vision, /documentation/Vision/recognizing-text-in-images, /design/Human-Interface-Guidelines/buttons, "
        + "/swift.org/book/concurrency, or an address of developer.apple.com or swift.org")

    func tool(_ name: String, _ description: String, _ properties: [String: Any] = [:], main: String? = nil, needs: [String]? = nil,
              _ call: @escaping @Sendable (Input) throws -> ToolAnswer) -> Tool {
        Tool(name: name, description: description,
             inputSchema: ["type": "object", "properties": properties, "required": needs ?? main.map { [$0] } ?? [String](), "additionalProperties": false],
             primary: main, readOnly: true) { try call(Input($0)) }
    }

    let lookUp = LookUp(run: run, home: home, guides: guides)
    return [
        tool("look-up", "Start here with a question on an Apple API or guideline. In one answer: the SDK's record of each API it names, the page of "
            + "Apple's guides that fits best, read, the next pages by address, and release notes on those APIs. The other tools look up one thing.", [
                "question": text("in the words Apple's documentation would use, with the names of APIs as they are written in code, and one of a single word in backticks: "
                    + "how does LanguageModelSession handle a full context window, how does `List` handle swipe actions"), "framework": framework,
            ], main: "question") { input in
            guard let question = try input.text("question"), question.count <= 1000 else { throw Refusal("question: a question of up to 1000 characters") }
            let framework = try input.text("framework")
            if let framework { try lookUp.check(framework: framework) }
            return .text(try lookUp.answer(question, frameworks: framework.map { [$0] } ?? []))
        },
        tool("show-api", "One type or member of the iOS SDK: whether it exists, its declaration, since which iOS, "
            + "its deprecation and its documentation comment.", [
                "api": text("Type or Type/member, with or without argument labels: List, View/listRowSpacing(_:), View.padding"),
                "framework": framework, "limit": limit, "brief": flag("the first paragraph of the comment only"),
            ], main: "api", docs.show),
        tool("list-members", "What can be called on a type: its own members, and with `includeInherited` those its protocols give it.", [
            "type": text("a type's name: Gauge, or FoundationModels.Attachment when two frameworks have a type of that name"), "includeInherited": flag("also the members protocols give the type"),
            "limit": limit, "offset": offset,
        ], main: "type", docs.members),
        tool("search-apis", "Declarations of the iOS SDK by name or by words, best match first.", [
            "words": text("a name, or a few words of one: listRowSpacing, gauge current value"), "framework": framework,
            "kind": text("only this kind: struct, class, protocol, method, property, init, func, enum.case"), "limit": limit,
        ], main: "words", docs.search),
        tool("search-guides", "Which of Apple's guides cover a subject, best first: articles, tutorials, frameworks' overviews, the Human Interface "
            + "Guidelines; and Swift's own, from swift.org; then up to three pages of APIs. It matches words, so write what Apple's page would say, not the question.", [
                "phrases": ["type": "array", "items": ["type": "string"], "minItems": 1, "maxItems": 3,
                            "description": "three different guesses at the page's title or wording, in Apple's terms: for `read a price tag with the camera`, "
                                + "[\"recognizing text in images\", \"scanning data with the camera\", \"text recognition request\"]"],
                "framework": text("only this framework: SwiftUI, or swift.org for Swift's own guides. After a miss leave it out: a guide can be filed under another"),
                "higOnly": flag("only the Human Interface Guidelines"), "limit": number("how many guides at most: 8", 1, 50),
            ], main: "phrases") { noted(try finder.guides($0)) },
        tool("read-guide", "A page of Apple's documentation by its address, or one section of it: an article, a framework's overview, "
            + "the Human Interface Guidelines, Xcode's documentation. A long page gives its opening and the list of its sections.", [
                "address": address, "section": text("one section: its title, or words of it"),
                "full": flag("a long page in full"), "offset": number("how many characters to skip: for reading on in an answer that was cut", 0),
            ], main: "address") { noted(try guides.guide($0, record: record)) },
        tool("list-sections", "The sections of a page and the pages they link to: for a framework's address, its table of contents; for /swift.org, Swift's own guides.", [
            "address": address, "offset": number("how many characters to skip: for reading on in an answer that was cut", 0),
        ], main: "address") { try guides.guide($0, sectionsOnly: true) },
        tool("list-new-apis", "What an iOS release added: a framework's declarations, or without `framework` a count for each.", [
            "framework": framework, "ios": text("the release, 27 or 27.2; the installed SDK's own when left out"), "limit": limit, "offset": offset,
        ], main: "framework", needs: [], docs.new),
        tool("list-deprecated-apis", "What a framework deprecates, each with what replaces it.", [
            "framework": text("its name: UIKit"), "limit": limit, "offset": offset,
        ], main: "framework", docs.deprecated),
        tool("check-changes", "The look-ups a code change owes: each type of the iOS SDK in the Swift lines added since a commit that a recent iOS "
            + "release added, or that is deprecated, with its declaration. Before calling a change finished, and in a review.", [
                "base": text("the commit or branch the change is compared with: main; HEAD, the default, is what is not committed"),
                "project": text("the absolute path of the project, when it is not the current directory"), "limit": limit,
            ], docs.owed),
        tool("search-frameworks", "Which framework is there for this? The frameworks whose name or description holds the words, each with what "
            + "it is for; without words, the names of all.", ["words": text("health, barcode")], main: "words", needs: [], docs.modules),
        tool("search-release-notes", "Apple's release notes of Xcode and of iOS, this major release and the one before: what is new, deprecated, "
            + "a known issue or a resolved one. When code that looks right fails, or to learn what a release changed in a framework's behavior.", [
                "words": text("words of the note: tool calling guardrails; without any, the areas"), "framework": framework,
                "kind": ["type": "string", "enum": ["new", "deprecated", "known", "resolved"], "description": "only these"], "limit": limit, "offset": offset,
            ], main: "words", needs: [], downloads.searchNotes),
        tool("search-samples", "Apple's sample projects whose title or description holds the words, each with where its code can be read.", [
            "words": text("what the sample shows: camera capture"), "framework": framework, "limit": limit, "offset": offset,
        ], main: "words", needs: []) { try downloads.searchSamples($0, guides: guides) },
        tool("search-style-guide", "Apple's Style Guide: how Apple spells and uses a term, and its rules for capitalization, punctuation, numbers and units. "
            + "Before wording a title, a button or an error. A term gives its entry; other words, the entries that hold them.", [
                "words": text("a term or a subject: log in, capitalization, units of measure"), "limit": limit, "offset": offset,
            ], main: "words", downloads.searchStyle),
        tool("search-sf-symbols", "SF Symbols: for a name, whether it exists, since which iOS, and whether Apple restricts its use; for words, the symbols that show it.", [
            "words": text("a name, heart.fill, or what it shows: warning"), "limit": limit, "offset": offset,
        ], main: "words") { try SFSymbols(run: run).search($0) },
        tool("check-sf-symbols", "Holds each SF Symbol that a project's Swift files name to Apple's list: none such, an old name, newer than the app's "
            + "oldest iOS. A wrong name builds and draws nothing. Fails when there is a fault.", [
                "project": text("the absolute path of the project, when it is not the current directory"),
                "ios": text("the oldest iOS the app runs on, when it is not the one in the project's files: 26.4"),
                "names": ["type": "array", "items": ["type": "string"], "description": "more names to check: what one that is put together at run time can become"],
                "limit": limit,
            ]) { try SFSymbols(run: run).check($0) },
        tool("status", "Which iOS SDK the data was made from, whether that is the installed one, and what else is on this Mac.") { _ in
            guard case .text(let text) = try docs.status() else { return .text("") }
            return .text(([text] + downloads.about()).joined(separator: "\n"))
        },
    ]
}

public let docsInstructions =
    "Facts about Apple's APIs, read from the iOS SDK and the documentation installed on this Mac. Ask a question once: of `look-up`, or, in Claude Code, of Xcode's "
    + "`DocumentationSearch` when you have it: its answer then holds `look-up`'s. Either way write it in the words Apple's "
    + "documentation would use, with the names of APIs as in code: this plugin's search matches words. Where that search is refused, as it can be in plan mode, ask `look-up`. "
    + "Look things up here yourself, while you plan too. Before stating that a type or a member "
    + "exists, what its signature is, or since which iOS it is available, look it up: `show-api` with a name in hand, "
    + "`search-apis` without one, `list-members` for what a type offers, `list-new-apis` for what a release added: ask it also while you plan, and take the newer way over the older. An answer that says the "
    + "SDK has no such declaration is a fact: do not use the name. How an API is meant to be used is in Apple's guides: "
    + "`search-guides` finds them by one to three phrases in Apple's own terms, `read-guide` reads one by its address, and `list-sections` with a "
    + "framework's address lists the framework's. Where a guide and the SDK differ on a name or a signature, the SDK is right. "
    + "The Swift language's own guides are under `/swift.org`, for how a language feature is meant to be used, what a compiler error means, what a Swift release changed, and, before you name an API, `/swift.org/api-design-guidelines`. "
    + "Before you word a title, a button or an error, read `/design/Human-Interface-Guidelines/writing` with `read-guide`. "
    + "`search-release-notes`, `search-samples`, `search-style-guide` and `search-sf-symbols` hold the rest of what Apple publishes, and `check-sf-symbols` checks the symbol names in the code."

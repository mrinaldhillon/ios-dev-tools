@testable import DocsKit
import Foundation
import Testing
import TestSupport
import ToolKit

// Swift's own guides, from made-up pages in the forms of swift.org. Nothing here is the book's, and nothing asks the network.

private func text(_ text: String) -> [String: Any] { ["type": "text", "text": text] }
private func code(_ code: String) -> [String: Any] { ["type": "codeVoice", "code": code] }
private func words(_ parts: Any...) -> [String: Any] { ["type": "paragraph", "inlineContent": parts.map { ($0 as? String).map(text) ?? $0 }] }
private func heading(_ level: Int, _ title: String) -> [String: Any] {
    ["type": "heading", "level": level, "text": title, "anchor": title.replacing(" ", with: "-")]
}
private func page(_ title: String, abstract: String = "", _ content: [[String: Any]] = [], topics: [String: [String]] = [:], _ references: [String: [String: Any]] = [:]) -> String {
    let page: [String: Any] = [
        "metadata": ["title": title], "abstract": [text(abstract)], "primaryContentSections": [["kind": "content", "content": content]],
        "topicSections": topics.map { ["title": $0.key, "identifiers": $0.value] }, "references": references,
    ]
    return String(decoding: try! JSONSerialization.data(withJSONObject: page), as: UTF8.self)
}

private let book = "https://docs.swift.org/swift-book/data/documentation/the-swift-programming-language"
nonisolated(unsafe) private let spinning: [String: [String: Any]] = ["doc://b/Spinning": ["title": "Spinning", "url": "/documentation/the-swift-programming-language/spinning", "abstract": [text("Turn a value.")]]]
private let site = [
    book + ".json": page("The Swift Programming Language (6.3 beta)", topics: ["Language Guide": ["doc://b/Spinning", "doc://b/bad"]],
                         spinning.merging(["doc://b/bad": ["title": "Bad", "url": "/documentation/../secret"]]) { $1 }),
    book + "/spinning.json": page("Spinning", abstract: "Turn a value.", [
        words("A value ", ["type": "emphasis", "inlineContent": [text("spins")]], " with ", code("spin"), ". See ", ["type": "reference", "identifier": "doc://b/Spinning"], "."),
        heading(2, "Spinning Twice"), ["type": "codeListing", "code": ["spin {", "    twice()", "}"]],
        ["type": "aside", "name": "Note", "style": "note", "content": [words("Not thrice.")]],
        heading(3, "Resting"), ["type": "unorderedList", "items": [["content": [words("Stop"), ["type": "orderedList", "items": [["content": [words("then rest")]]]]]]]],
        ["type": "table", "header": "row", "rows": [[[words("Way")], [words("Turns")]], [[words("left")], [words("2")]]]],
    ], spinning),
    "https://www.swift.org/migration/data/documentation/migrationguide.json": page("Migrating", [heading(2, "Overview"), words("How to move to the new dial.")]),
    "https://docs.swift.org/compiler/data/documentation/diagnostics.json": page("Diagnostics", topics: ["": ["doc://d/groups"]], ["doc://d/groups": ["title": "Groups", "url": "/documentation/diagnostics/groups"]]),
    "https://docs.swift.org/compiler/data/documentation/diagnostics/groups.json":
        page("Groups", topics: ["Topics": ["doc://d/risky"]], ["doc://d/risky": ["title": "Risky dial", "url": "/documentation/diagnostics/risky"]]),
    "https://docs.swift.org/compiler/data/documentation/diagnostics/risky.json": page("Risky dial", [words("The compiler warns of a dial.")]),
    "https://www.swift.org/documentation/api-design-guidelines/": """
        <html><body><nav>Blog</nav><article class="page"><h1>API Design Guidelines</h1><div class="info screenonly"><p>Expand all.<input type="button"/></p></div>
        <h2 id="table-of-contents">Table of Contents <a href="#x"><?xml version="1.0"?> <svg><path d="m 1"/></svg></a></h2><ul><li><a href="#naming">Naming</a></li></ul>
        <h2 id="naming" class="header-with-anchor">Naming <a href="#naming"><svg><path d="m 1"/></svg></a></h2>
        <p>Be <strong>clear</strong>, &amp; say <code>spin</code>
        once. See <a href="/blog/">the blog</a>.</p>
        <ul><li><p>Short.</p><pre><code><span class="k">func</span> <span class="n">spin</span>() {
            turn()
        }</code></pre></li></ul>
        <div class="language-swift bad highlighter-rouge"><div class="highlight"><pre><code><span>**turn**IfNeeded</span>() &lt;span class="commentary"&gt;“no”&lt;/span&gt;</code></pre></div></div>
        <table><thead><tr><th>Verb</th><th>Noun</th></tr></thead><tbody><tr><td><code>spin()</code></td><td>spun</td></tr></tbody></table></article><footer>Apple</footer></body></html>
        """,
    "https://www.swift.org/blog/swift-6.4-released/": """
        <html><body><h1>Swift.org</h1><h1>Swift 6.4 Released</h1><time datetime="2026-09-15">September 15</time><div class="details"><p>Dials are faster.</p>
        <h2 id="tools">Tools</h2><p>New tools.</p><hr /><h2>Authors</h2><p>Somebody</p></div></body></html>
        """,
]

/// A shelf with a page of Apple's, and the Swift guides downloaded from a stand-in for swift.org.
private func shelf(without missing: String? = nil, swift: String = "6.4.4", said: ((String) -> Void)? = nil) throws -> Shelf {
    let shelf = try Shelf(build: false, pages: [Page("/documentation/Kit/turning", "Turning a dial", "How a dial turns."), Page("/documentation/Swift", "Swift", "Framework of documentation\nSpin.", "topic")])
    shelf.swift = swift
    try downloads(shelf, without: missing).update(["swift-guides"]) { said?($0) }
    return shelf
}
private func downloads(_ shelf: Shelf, without missing: String? = nil) -> Downloads {
    let swift = shelf.swift
    return Downloads(home: shelf.home, run: { _, _ in CommandResult(status: 0, stdout: Data("Apple Swift version \(swift) (x)".utf8)) }, fetch: { address, hosts, _, file in
        guard hosts == ["docs.swift.org", "www.swift.org"], address != missing, let page = site[address] else { throw Refusal("it answered 404") }
        try Data(page.utf8).write(to: file)
    })
}

@Test func swiftsGuidesAreDownloadedAndReadByTheirAddress() throws {
    var said: [String] = []
    let shelf = try shelf { said.append($0) }
    #expect(said == ["swift-guides: 8 pages, of the book for Swift 6.3 beta"])
    let note = "\n\nSwift's book here is for Swift 6.3 beta, and the installed Swift is 6.4.4: `ios-docs download-data swift-guides` gets a newer edition when there is one."
    let whole = """
        # Spinning
        /swift.org/book/spinning
        https://docs.swift.org/swift-book/documentation/the-swift-programming-language/spinning

        Turn a value.

        A value spins with `spin`. See [Spinning](/swift.org/book/spinning).

        ## Spinning Twice

        ```
        spin {
            twice()
        }
        ```

        > Note: Not thrice.

        ## Resting

        - Stop

          1. then rest

        | Way | Turns |
        |---|---|
        | left | 2 |
        """ + note
    for address in ["/swift.org/book/spinning", "swift.org/book/Spinning/", "https://docs.swift.org/swift-book/documentation/the-swift-programming-language/spinning/",
                    "docs.swift.org/swift-book/documentation/the-swift-programming-language/spinning?x=1"] {
        #expect(shelf.call("read-guide", ["address": address]) == whole, "\(address)")
    }
    #expect(shelf.call("read-guide", ["address": "https://docs.swift.org/compiler/documentation/diagnostics/risky"]).contains("The compiler warns of a dial."))
    #expect(shelf.call("read-guide", ["address": "https://www.swift.org/migration/documentation/migrationguide"]).contains("\n\nHow to move to the new dial."))
    #expect(shelf.call("read-guide", ["address": "/swift.org/book/spinning#Resting"]).hasPrefix("# Spinning: Resting\n/swift.org/book/spinning#Resting\n\n- Stop"))
    #expect(shelf.call("read-guide", ["address": "/swift.org/book/teleporting"]).hasPrefix("refused: Swift's guides on this Mac have no page /swift.org/book/teleporting. `list-sections /swift.org` lists them"))
    // Apple's own page on Swift keeps its address.
    #expect(shelf.call("read-guide", ["address": "/documentation/Swift"]) == shelf.call("read-guide", ["address": "Swift"]))

    // What comes as HTML is read into the same form, without what is around it.
    #expect(shelf.call("read-guide", ["address": "https://www.swift.org/documentation/api-design-guidelines/#naming"]) == """
        # API Design Guidelines: Naming
        /swift.org/api-design-guidelines#naming

        Be **clear**, & say `spin` once. See [the blog](https://www.swift.org/blog/).

        - Short.

          ```
          func spin() {
              turn()
          }
          ```

        Bad:

        ```
        turnIfNeeded() “no”
        ```

        | Verb | Noun |
        |---|---|
        | `spin()` | spun |
        """ + note)
    let post = shelf.call("read-guide", ["address": "/swift.org/swift-6.4-released"])
    #expect(post.contains("# Swift 6.4 Released\n") && post.contains("\n\nDials are faster.\n\n## Tools\n\nNew tools.") && !post.contains("Somebody"))
    #expect(!shelf.call("read-guide", ["address": "/swift.org/api-design-guidelines"]).contains("Expand all"))

    // The chapters, and the guides themselves.
    #expect(shelf.call("list-sections", ["address": "/swift.org/book"]).contains("\n  #Language-Guide  Language Guide  (") )
    #expect(shelf.call("list-sections", ["address": "/swift.org/book"]).contains("\n      /swift.org/book/spinning  Spinning"))
    #expect(shelf.call("list-sections", ["address": "/swift.org"]).contains("\n      /swift.org/book  The Swift Programming Language (6.3 beta)"))
}

@Test func swiftsGuidesAreFoundTogetherWithApples() throws {
    let shelf = try shelf()
    let found = shelf.call("search-guides", ["phrases": ["dial"]])
    for address in ["/documentation/Kit/turning  Turning a dial", "/swift.org/diagnostics/risky  Risky dial", "/swift.org/migration  Migrating"] { #expect(found.contains(address)) }
    #expect(shelf.call("search-guides", ["phrases": ["spin twice"]]).hasPrefix("/swift.org/book/spinning#Spinning-Twice  Spinning: Spinning Twice\n"))
    let own = shelf.call("search-guides", ["phrases": ["dial"], "framework": "swift.org"])
    #expect(own.contains("/swift.org/") && !own.contains("/documentation/Kit"))
    #expect(!shelf.call("search-guides", ["phrases": ["dial"], "framework": "Kit"]).contains("/swift.org/"))
    #expect(shelf.call("look-up", ["question": "how do I spin twice"]).contains("The page that fits best:\n\n# Spinning\n/swift.org/book/spinning\n"))
    // An edition that is downloaded later is searched at once.
    let bare = try Shelf(build: false, pages: [Page("/documentation/Kit/turning", "Turning a dial", "How a dial turns.")])
    #expect(!bare.call("search-guides", ["phrases": ["dial"]]).contains("/swift.org/book"))
    try downloads(bare).update(["swift-guides"]) { _ in }
    #expect(bare.call("search-guides", ["phrases": ["dial"]]).contains("/swift.org/diagnostics/risky"))
}

@Test func whichSwiftTheBookIsForIsSaid() throws {
    let older = try shelf(swift: "6.3.2", said: nil)
    #expect(older.call("status").contains("\nSwift's guides: 7 pages, the book for Swift 6.3 beta, downloaded "))
    #expect(older.call("status").contains("; the installed Swift is 6.3.2"))
    #expect(!older.call("read-guide", ["address": "/swift.org/book/spinning"]).contains("the installed Swift"))
    older.swift = "none"
    #expect(older.call("read-guide", ["address": "/swift.org/book/spinning"]).hasSuffix("\n\nWhether Swift's book here, for Swift 6.3 beta, is of the installed Swift is not known."))
    // Apple's pages are none of it.
    older.swift = "7.0"
    #expect(!older.call("read-guide", ["address": "/documentation/Kit/turning"]).contains("installed Swift"))
}

@Test func aGuideThatDoesNotComeLeavesWhatWasThere() throws {
    // There is no post before a release; every other page is needed.
    var said: [String] = []
    let shelf = try shelf(without: "https://www.swift.org/blog/swift-6.4-released/") { said.append($0) }
    #expect(said == ["swift-guides: 7 pages, of the book for Swift 6.3 beta; none on the release of Swift 6.4: it answered 404"])
    #expect(throws: Refusal("swift-guides: it answered 404. What was there before is unchanged")) { try downloads(shelf, without: book + "/spinning.json").update(["swift-guides"]) { _ in } }
    #expect(shelf.call("read-guide", ["address": "/swift.org/book/spinning"]).contains("Turn a value."))
    let bare = try Shelf(build: false, pages: [Page("/documentation/Kit/turning", "Turning a dial", "How a dial turns.")])
    #expect(bare.call("read-guide", ["address": "/swift.org/book"]).hasPrefix("refused: Swift's guides are not on this Mac yet. Download them once, in a shell: ios-docs download-data"))
}

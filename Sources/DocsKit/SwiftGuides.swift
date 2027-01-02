import Foundation
import ToolKit

/// What swift.org publishes on the Swift language, as `download-data` keeps it: the book, the migration guide, what the compiler's
/// diagnostics mean, the API Design Guidelines, and the post on the release of the installed Swift.
struct SwiftGuides: Codable {
    /// A page's opening, which has no anchor, or one of its sections.
    struct Part: Codable {
        var anchor: String?
        var title: String, text: String
        /// Whether it only lists other pages.
        var isList: Bool = false
    }
    struct Page: Codable { var address: String, web: String, title: String, parts: [Part] }
    var downloaded: String
    /// The Swift that the book documents, as its title says it: `6.4 beta`.
    var version: String?
    var pages: [Page]

    static let root = "/swift.org", file = "swift-guides.json"

    /// A site that DocC made: its short name here, its place on the web, and its first page.
    struct Archive { var name: String, place: String, first: String }
    static let archives = [
        Archive(name: "book", place: "https://docs.swift.org/swift-book", first: "/documentation/the-swift-programming-language"),
        Archive(name: "migration", place: "https://www.swift.org/migration", first: "/documentation/migrationguide"),
        Archive(name: "diagnostics", place: "https://docs.swift.org/compiler", first: "/documentation/diagnostics"),
    ]

    static func kept(in home: IndexHome) throws -> SwiftGuides {
        guard let data = try? Data(contentsOf: home.directory.appendingPathComponent(file)), let guides = try? JSONDecoder().decode(Self.self, from: data)
        else { throw Downloads.none("Swift's guides are") }
        return guides
    }

    /// `/documentation/the-swift-programming-language/concurrency` of the book is `/swift.org/book/concurrency`.
    fileprivate static func address(_ path: some StringProtocol, of archive: Archive) -> String {
        let parts = path.split(separator: "/").dropFirst()
        return "\(root)/\(archive.name)" + (parts.count > 1 ? "/" + parts.last!.lowercased() : "")
    }

    /// What a caller typed, without its scheme and what follows the path, as an address here; nil when it is of another site.
    static func address(_ typed: String) -> String? {
        var parts = typed.split(separator: "/").map(String.init)
        guard let host = parts.first?.lowercased(), ["swift.org", "www.swift.org", "docs.swift.org"].contains(host) else { return nil }
        parts.removeFirst()
        if let from = parts.firstIndex(of: "documentation"), from > 0, let archive = archives.first(where: { $0.place.hasSuffix("/" + parts[from - 1]) }) {
            return address(parts[from...].joined(separator: "/"), of: archive)
        }
        if parts.count > 1, ["documentation", "blog"].contains(parts[0]) { return root + "/" + parts.last! }
        return ([root] + parts).joined(separator: "/")
    }
}

/// `6.4` of `6.4.4` and of `6.4 beta`: what the language can do changes with these two numbers.
private func release(_ version: String?) -> String? { version?.prefixMatch(of: /[0-9]+\.[0-9]+/).map { String($0.0) } }

// MARK: downloading

extension Downloads {
    private static let swiftSites: Set<String> = ["docs.swift.org", "www.swift.org"]

    func getSwiftGuides() throws -> String {
        var pages = try SwiftGuides.archives.flatMap(pages)
        let history = pages.first { $0.address == "/swift.org/book/revisionhistory" }?.parts.first?.text
        let version = pages[0].title.firstMatch(of: /\(([0-9]+\.[0-9][^)]*)\)/).map { String($0.1) } ?? history?.firstMatch(of: /Updated for Swift ([0-9.]*[0-9])/).map { String($0.1) }
        pages.append(try page("https://www.swift.org/documentation/api-design-guidelines/", from: #"<article class="page">"#, to: "</article>"))
        var missing = ""
        if let swift = release(installedSwift(run: run)) {
            // A beta of Xcode can have a Swift that is not released yet.
            do { pages.append(try page("https://www.swift.org/blog/swift-\(swift)-released/", from: #"<div class="details">"#, to: "<h2>Authors</h2>")) } catch {
                missing = "; none on the release of Swift \(swift): \(error)"
            }
        }
        let guides = pages.filter { $0.address.split(separator: "/").count == 2 }.map { "[\($0.title)](\($0.address))" }.joined(separator: "\n\n")
        let list = SwiftGuides.Page(address: SwiftGuides.root, web: "https://www.swift.org/documentation/", title: "Swift's own guides",
                                    parts: [.init(anchor: nil, title: "Swift's own guides", text: "What swift.org publishes on the Swift language."),
                                            .init(anchor: "Guides", title: "Guides", text: guides, isList: true)])
        try keep(SwiftGuides(downloaded: Self.today, version: version, pages: [list] + pages), as: SwiftGuides.file)
        return "\(pages.count) pages, of the book for Swift \(version ?? "of a version it does not name")\(missing)"
    }

    /// An archive's first page and all that its lists of topics lead to.
    private func pages(of archive: SwiftGuides.Archive) throws -> [SwiftGuides.Page] {
        var found: [SwiftGuides.Page] = [], paths = [archive.first], next = 0
        while next < paths.count {
            let path = paths[next], page = try json(archive.place + "/data\(path).json", from: Self.swiftSites)
            next += 1
            let references = page["references"] as? [String: Any] ?? [:], writer = Writer(references: references, archive: archive)
            let title = plainLine((page["metadata"] as? [String: Any])?["title"] as? String ?? "")
            let content = (page["primaryContentSections"] as? [[String: Any]] ?? []).flatMap { $0["content"] as? [[String: Any]] ?? [] }
            var parts = writer.parts(of: content, title: title, opening: writer.inline(page["abstract"]))
            for topic in page["topicSections"] as? [[String: Any]] ?? [] {
                let pages = (topic["identifiers"] as? [String] ?? []).compactMap { references[$0] as? [String: Any] }.compactMap { page -> (path: String, entry: String)? in
                    // A path of plain names is all that is taken from the list into an address.
                    guard let path = page["url"] as? String, path.wholeMatch(of: /\/documentation(?:\/[A-Za-z0-9_\-]+)+/) != nil else { return nil }
                    return (path, "[\(plainLine(page["title"] as? String ?? ""))](\(SwiftGuides.address(path, of: archive)))\n\n\(writer.inline(page["abstract"]))".trimmingCharacters(in: .newlines))
                }
                let title = plainLine(topic["title"] as? String ?? topic["anchor"] as? String ?? "Topics")
                parts.append(.init(anchor: title.isEmpty ? "Topics" : title.replacing(" ", with: "-"), title: title.isEmpty ? "Topics" : title, text: pages.map(\.entry).joined(separator: "\n\n"), isList: true))
                paths += pages.map(\.path).filter { !paths.contains($0) }
            }
            guard !title.isEmpty, parts.contains(where: { !$0.text.isEmpty }), paths.count <= 500 else { throw Refusal("\(archive.place)\(path) no longer has the form this version of ios-docs reads") }
            found.append(.init(address: SwiftGuides.address(path, of: archive), web: archive.place + path, title: title, parts: parts))
        }
        return found
    }

    /// A page of swift.org that is HTML: what stands between two of its tags.
    private func page(_ web: String, from opening: String, to end: String) throws -> SwiftGuides.Page {
        let html = String(decoding: try got(web, from: Self.swiftSites), as: UTF8.self)
            .replacing(#/(?s)<\?xml.*?\?>|<svg.*?</svg>|<style.*?</style>|<script.*?</script>|<div class="info.*?</div>/#, with: "")
        guard let from = html.range(of: opening), let to = html.range(of: end, range: from.upperBound..<html.endIndex),
              let title = html[..<to.lowerBound].matches(of: #/(?s)<h1[^>]*>(.*?)</h1>/#).last.map({ plainLine(String($0.1)) }),
              let body = try XMLDocument(xmlString: "<html><body>\(html[from.upperBound..<to.lowerBound])</body></html>", options: .documentTidyHTML).nodes(forXPath: "//body").first
        else { throw Refusal("\(web) no longer has the form this version of ios-docs reads") }
        let parts = Writer(references: [:], archive: nil).parts(of: blocks(in: body).filter { $0["level"] as? Int != 1 }, title: title, opening: "").filter { $0.title != "Table of Contents" }
        guard parts.count > 1 else { throw Refusal("\(web) no longer has the form this version of ios-docs reads") }
        return .init(address: SwiftGuides.root + "/" + web.split(separator: "/").last!, web: web, title: title, parts: parts)
    }

    // MARK: which Swift

    /// For `status`.
    func aboutSwift() throws -> String {
        let guides = try SwiftGuides.kept(in: home)
        return "\(guides.pages.count - 1) pages, the book for Swift \(guides.version ?? "of a version it does not name"), downloaded \(guides.downloaded); the installed Swift is \(installedSwift(run: run) ?? "not known")"
    }

    /// What an answer that draws on Swift's guides has to say of their age; nil when it has none of them, or the book is for the installed Swift.
    func swiftNote(on answer: String) -> String? {
        guard answer.contains(SwiftGuides.root + "/"), let guides = try? SwiftGuides.kept(in: home) else { return nil }
        guard let version = guides.version, let documented = release(version), let swift = installedSwift(run: run), let installed = release(swift) else {
            return "Whether Swift's book here, for \(guides.version.map { "Swift " + $0 } ?? "a Swift it does not name"), is of the installed Swift is not known."
        }
        guard versionOrder(documented).lexicographicallyPrecedes(versionOrder(installed)) else { return nil }
        return "Swift's book here is for Swift \(version), and the installed Swift is \(swift): `ios-docs download-data swift-guides` gets a newer edition when there is one."
    }
}

// MARK: a page as text

/// The blocks of an HTML page in the form that DocC's pages have, so that one writer reads both.
private func blocks(in element: XMLNode) -> [[String: Any]] {
    var found: [[String: Any]] = [], line: [[String: Any]] = []
    func flush() {
        if line.contains(where: { $0["type"] as? String != "text" || !($0["text"] as? String ?? "").allSatisfy(\.isWhitespace) }) { found.append(["type": "paragraph", "inlineContent": line]) }
        line = []
    }
    func named(_ names: Set<String>, in node: XMLNode) -> [XMLNode] { (node.children ?? []).filter { names.contains($0.name ?? "") } }
    for node in element.children ?? [] {
        let name = node.name ?? ""
        switch name {
        case "p", "div", "section", "ul", "ol", "dl", "pre", "blockquote", "table", "hr", "input", "h1", "h2", "h3", "h4", "h5", "h6": flush()
        default: line.append(inline(node))
        }
        switch name {
        case "p": found.append(["type": "paragraph", "inlineContent": (node.children ?? []).map(inline)])
        case "div", "section":
            // The API Design Guidelines tell a good example from a bad one by its colour alone.
            let kinds = (node as? XMLElement)?.attribute(forName: "class")?.stringValue?.split(separator: " ") ?? []
            if let kind = ["good", "bad"].first(where: { kinds.contains(Substring($0)) }) { found.append(["type": "paragraph", "inlineContent": [["type": "text", "text": kind.capitalized + ":"]]]) }
            found += blocks(in: node)
        case "ul", "ol": found.append(["type": name == "ol" ? "orderedList" : "unorderedList", "items": named(["li"], in: node).map { ["content": blocks(in: $0)] }])
        case "pre":
            // Marks that the page's own script turns into bold and grey.
            let code = (node.stringValue ?? "").replacing(/\*\*|<\/?span[^>]*>/, with: "").trimmingCharacters(in: .newlines)
            found.append(["type": "codeListing", "code": code.components(separatedBy: "\n")])
        case "blockquote": found.append(["type": "aside", "content": blocks(in: node)])
        case "table":
            let rows = (node.children ?? []).flatMap { $0.name == "tr" ? [$0] : named(["tr"], in: $0) }
            found.append(["type": "table", "rows": rows.map { named(["td", "th"], in: $0).map(blocks) }])
        case "dl":
            found.append(["type": "termList", "items": zip(named(["dt"], in: node), named(["dd"], in: node)).map {
                ["term": ["inlineContent": ($0.children ?? []).map(inline)], "definition": ["content": blocks(in: $1)]]
            }])
        case "h1", "h2", "h3", "h4", "h5", "h6":
            found.append(["type": "heading", "level": Int(name.dropFirst()) ?? 2, "text": plainLine(node.stringValue ?? ""), "anchor": (node as? XMLElement)?.attribute(forName: "id")?.stringValue ?? ""])
        default: break
        }
    }
    flush()
    return found
}

private func inline(_ node: XMLNode) -> [String: Any] {
    let inside = (node.children ?? []).map(inline)
    switch node.kind == .text ? "text" : node.name ?? "" {
    case "text": return ["type": "text", "text": (node.stringValue ?? "").replacing(/\s+/, with: " ")]
    case "code": return ["type": "codeVoice", "code": node.stringValue ?? ""]
    case "strong", "b": return ["type": "strong", "inlineContent": inside]
    case "a":
        let address = (node as? XMLElement)?.attribute(forName: "href")?.stringValue ?? ""
        return ["type": "link", "title": plainLine(node.stringValue ?? ""), "destination": address.hasPrefix("/") ? "https://www.swift.org" + address : address]
    default: return ["type": "other", "inlineContent": inside]
    }
}

/// Writes the blocks of DocC's pages as Markdown.
private struct Writer {
    let references: [String: Any]
    let archive: SwiftGuides.Archive?

    /// The opening and the sections: each heading of the second and third level begins one.
    func parts(of content: [[String: Any]], title: String, opening: String) -> [SwiftGuides.Part] {
        var parts = [SwiftGuides.Part(anchor: nil, title: title, text: opening)]
        for block in content {
            let isHeading = block["type"] as? String == "heading", name = plainLine(block["text"] as? String ?? "")
            if isHeading, name == "Overview" { continue }
            if isHeading, (block["level"] as? Int ?? 2) < 4 {
                parts.append(.init(anchor: block["anchor"] as? String ?? name.replacing(" ", with: "-"), title: name, text: ""))
                continue
            }
            let text = self.block(block)
            if !text.isEmpty { parts[parts.count - 1].text += (parts[parts.count - 1].text.isEmpty ? "" : "\n\n") + text }
        }
        return parts
    }

    private func blocks(_ nodes: Any?) -> String {
        (nodes as? [[String: Any]] ?? []).map(block).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private func block(_ node: [String: Any]) -> String {
        /// `mark` before the first line, and as much room before the others.
        func marked(_ text: String, _ mark: String) -> String {
            mark + text.split(separator: "\n", omittingEmptySubsequences: false).joined(separator: "\n" + String(repeating: " ", count: mark.count)).replacing(/\n +(?=\n)/, with: "\n")
        }
        let items = node["items"] as? [[String: Any]] ?? []
        switch node["type"] as? String {
        case "heading": return "#### " + plainLine(node["text"] as? String ?? "")
        case "codeListing": return "```\n" + seen((node["code"] as? [String] ?? []).joined(separator: "\n")) + "\n```"
        case "unorderedList": return items.map { marked(blocks($0["content"]), "- ") }.joined(separator: "\n")
        case "orderedList": return items.enumerated().map { marked(blocks($1["content"]), "\($0 + 1). ") }.joined(separator: "\n")
        case "termList":
            return items.map { marked("\(inline(($0["term"] as? [String: Any])?["inlineContent"])): \(blocks(($0["definition"] as? [String: Any])?["content"]))", "- ") }.joined(separator: "\n")
        case "aside":
            return ((node["name"] as? String).map { $0 + ": " } ?? "").appending(blocks(node["content"])).split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
        case "table":
            let rows = (node["rows"] as? [[Any]] ?? []).map { row in "| " + row.map { plainLine(blocks($0)) }.joined(separator: " | ") + " |" }
            let columns = (node["rows"] as? [[Any]])?.first?.count ?? 0
            return (rows.prefix(1) + ["|" + String(repeating: "---|", count: columns)] + rows.dropFirst()).joined(separator: "\n")
        default: return inline(node["inlineContent"])
        }
    }

    func inline(_ nodes: Any?) -> String { line(nodes).trimmingCharacters(in: .whitespaces) }

    private func line(_ nodes: Any?) -> String {
        (nodes as? [[String: Any]] ?? []).map { node in
            let inside = line(node["inlineContent"])
            switch node["type"] as? String {
            case "text": return seen(node["text"] as? String ?? "")
            case "codeVoice": return "`\(seen(node["code"] as? String ?? ""))`"
            case "strong": return inside.isEmpty ? "" : "**\(inside)**"
            case "link": return link(node["title"] as? String, to: node["destination"] as? String)
            case "reference":
                let page = references[node["identifier"] as? String ?? ""] as? [String: Any]
                return link(node["overridingTitle"] as? String ?? page?["title"] as? String, to: page?["url"] as? String)
            case "image":
                let words = (references[node["identifier"] as? String ?? ""] as? [String: Any])?["alt"] as? String ?? ""
                return words.isEmpty ? "" : "[picture: \(plainLine(words))]"
            default: return inside
            }
        }.joined()
    }

    private func link(_ title: String?, to address: String?) -> String {
        let title = plainLine(title ?? ""), address = plainLine(address ?? "")
        if let archive, address.hasPrefix("/documentation/") {
            let end = address.firstIndex(of: "#") ?? address.endIndex
            return "[\(title)](\(SwiftGuides.address(address[..<end], of: archive))\(address[end...]))"
        }
        return address.hasPrefix("https://") ? "[\(title)](\(address))" : title
    }

    /// A text without characters that steer a terminal or cannot be seen.
    private func seen(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.isWhitespace || ![.control, .format].contains($0.properties.generalCategory) }))
    }
}

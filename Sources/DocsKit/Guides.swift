public import Foundation
public import ToolKit

// Apple's articles, framework overviews and Human Interface Guidelines, read from the documentation
// Xcode keeps on this Mac. Apple documents neither where it is nor how it is laid out. Everything this
// program takes for granted about it is in this file, and an answer is refused, with what to do instead,
// when the documentation is not there or no longer has this form.

/// A page longer than this is given as its opening and the list of its sections. Nine guides in ten are shorter.
private let longPage = 16_000
/// No answer is longer: a client cuts one that is, and does not say where.
private let longestAnswer = 60_000

/// One stored piece of a page: its opening, or one of its sections.
private struct Section {
    var address: String
    var title: String
    var text: String
    var isTopic: Bool
    var row: Int
    var anchor: String? { address.firstIndex(of: "#").map { String(address[address.index(after: $0)...]) } }
}

/// Where Apple's documentation has its frameworks and their types, all names in small letters.
struct Documented {
    var frameworks: Set<String>
    /// For a type's name, the frameworks that have a page for it.
    var homes: [String: Set<String>]
}

/// A framework, library or service as Apple's documentation presents it.
struct Subject {
    var address: String
    var title: String
    /// What it is for, in a sentence or two.
    var about: String
    var overview: String
}

/// A name's words as they are typed, for matching one title: `iOS` stays one word.
func plainWords(_ text: String) -> [String] {
    text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
}

/// The ending Apple gives an address to tell two pages of one name apart: `-swift.struct`, or a few letters and digits.
private func isEnding(_ text: Substring) -> Bool { text.wholeMatch(of: /-(?:swift\.[a-z.]+|[0-9a-z]{1,5})/) != nil }

public struct Guides: Sendable {
    let directory: URL
    /// Where Swift's own guides are, which are read by the same addresses and in the same form as Apple's.
    var home: IndexHome?

    func with(_ home: IndexHome) -> Guides {
        var guides = self
        guides.home = home
        return guides
    }

    public init(directory: URL? = nil) {
        self.directory = directory ?? URL(fileURLWithPath: "/System/Library/AssetsV2/com_apple_MobileAsset_AppleDeveloperDocumentation")
    }

    // MARK: Apple's store

    static let changed = "Apple's documentation on this Mac no longer has the form this version of ios-docs reads. "
        + "Use Xcode's DocumentationSearch, or the page at https://developer.apple.com, and look for a newer ios-docs."

    /// The newest documentation on this Mac. It is opened for each answer, since macOS replaces it as a whole.
    func open() throws -> (Database, release: Int, xcode: String) {
        let assets = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "asset" }
            .compactMap { asset -> (file: URL, release: Int, xcode: String)? in
                let file = asset.appendingPathComponent("AssetData/documentation-db/index.sql")
                guard FileManager.default.isReadableFile(atPath: file.path) else { return nil }
                let info = (try? Data(contentsOf: asset.appendingPathComponent("Info.plist")))
                    .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
                let about = info?["MobileAssetProperties"] as? [String: Any]
                return (file, Int(about?["DocumentationRelease"] as? String ?? "") ?? 0, about?["XcodeVersion"] as? String ?? "?")
            }
        guard let newest = assets.max(by: { $0.release < $1.release }) else {
            throw Refusal("Apple's documentation is not on this Mac. Xcode keeps it: open Xcode's Developer Documentation window (Help menu) "
                + "once, then ask again. Until then, read the page at https://developer.apple.com.")
        }
        let database = try Database(path: newest.file.path, readOnly: true, immutable: true, what: "Apple's documentation")
        let columns = Set(try database.rows("SELECT 'd.' || name AS c FROM pragma_table_info('documents') "
            + "UNION SELECT 'a.' || name FROM pragma_table_info('attributes')").compactMap { $0["c"] as? String })
        guard columns.isSuperset(of: ["d.asset_id", "d.document", "a.asset_id", "a.title"]) else { throw Refusal(Self.changed) }
        return (database, newest.release, newest.xcode)
    }

    /// The frameworks and types Apple documents; nil when that cannot be read.
    func documented() -> Documented? {
        guard let (database, _, _) = try? open(),
              let rows = try? database.rows("SELECT DISTINCT asset_id FROM attributes WHERE asset_id > '/documentation/' AND asset_id < '/documentation0' "
                  + "AND instr(asset_id, '#') = 0"), !rows.isEmpty
        else { return nil }
        var found = Documented(frameworks: [], homes: [:])
        for row in rows {
            let parts = (row["asset_id"] as? String ?? "").dropFirst(15).lowercased().split(separator: "/")
            if parts.count == 1 { found.frameworks.insert(String(parts[0])) }
            guard parts.count == 2 else { continue }
            var name = parts[1]
            if let dash = name.lastIndex(of: "-"), isEnding(name[dash...]) { name = name[..<dash] }
            found.homes[String(name), default: []].insert(String(parts[0]))
        }
        return found
    }

    /// What Apple says each framework, library or service is for, by the last part of its address in small letters;
    /// empty when that cannot be read.
    func subjects() -> [String: Subject] {
        guard let (database, _, _) = try? open(),
              let rows = try? database.rows("SELECT asset_id, document FROM documents WHERE asset_id > '/documentation/' AND asset_id < '/documentation0' "
                  + "AND instr(asset_id, '#') = 0 AND instr(substr(asset_id, 16), '/') = 0")
        else { return [:] }
        var found: [String: Subject] = [:]
        for row in rows {
            guard let address = row["asset_id"] as? String, let stored = row["document"] as? String,
                  let document = try? JSONSerialization.jsonObject(with: Data(stored.utf8)) as? [String: Any],
                  let title = document["title"] as? String, let content = document["content"] as? String else { continue }
            // The title, for most pages `Framework of documentation`, and then a paragraph of what it is for.
            let lines = content.components(separatedBy: "\n").dropFirst().drop { $0.hasSuffix(" of documentation") || $0.isEmpty }
            let about = Self.readable(lines.prefix { !$0.isEmpty }.joined(separator: " "))
            found[address.dropFirst(15).lowercased()] = Subject(address: address, title: title, about: ["Overview", "Discussion"].contains(about) ? "" : about, overview: content)
        }
        return found
    }

    /// One line for `status`.
    func about() -> String {
        do {
            let (_, release, xcode) = try open()
            return "guides: Apple's documentation for Xcode \(xcode), release \(release)"
        } catch {
            return "guides: none. \(error)"
        }
    }

    /// A page's opening, its sections, and the lists of pages it links to, `See Also` last. Within those, the order
    /// is that in which Apple's store was written: the page's own, but for a page Apple changed in parts (`inParts`).
    private func sections(of page: String, _ database: Database) throws -> [Section] {
        try database.rows("SELECT rowid AS row, asset_id, document FROM documents WHERE asset_id = ? OR (asset_id > ? AND asset_id < ?) ORDER BY rowid",
                          [page, page + "#", page + "$"]).map { row in
            guard let address = row["asset_id"] as? String, let stored = row["document"] as? String,
                  let document = try? JSONSerialization.jsonObject(with: Data(stored.utf8)) as? [String: Any],
                  let title = document["title"] as? String, let content = document["content"] as? String
            else { throw Refusal(Self.changed) }
            // The text opens with the title on a line of its own; a section's title has the page's before it.
            var text = content
            if text.hasPrefix(title) { text = String(text.dropFirst(title.count)) }
            return Section(address: address, title: title, text: Self.readable(text), isTopic: document["type"] as? String == "topic", row: row["row"] as? Int ?? 0)
        }.map { ($0, $0.anchor == nil ? 0 : $0.anchor == "See-Also" ? 3 : $0.isTopic ? 2 : 1) }
            .sorted { ($0.1, $0.0.row) < ($1.1, $1.0.row) }.map(\.0)
    }

    /// Whether the sections of a page were written at different times, from the distance between their rows.
    private static func inParts(_ sections: [Section]) -> Bool {
        [false, true].contains { topics in
            let rows = sections.filter { $0.isTopic == topics && $0.anchor != "See-Also" }.map(\.row).sorted()
            return zip(rows, rows.dropFirst()).contains { $1 - $0 > 1000 }
        }
    }

    // MARK: what is printed

    /// A text with each link as the words it shows.
    static func unlinked(_ text: String) -> String {
        text.replacing(/\[(`[^`]*`|[^\]]*)\]\((?:[^()\s]|\([^()\s]*\))+\)/) { String($0.1) }.replacing("`", with: "")
    }

    /// A page's text with pictures as their descriptions, and Apple's internal links as addresses `read-guide` takes.
    static func readable(_ text: String) -> String {
        text.replacing(/!\[([^\]]*)\]\([^)\s]*\)/) { $0.1.isEmpty ? "" : "[picture: \($0.1)]" }
            .replacing(/(?:<|``)doc:\/\/[^\/>\s]+(\/[^>`\s]+)(?:>|``)/) { String($0.1) }
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The pages a text links to, each once, with the words it gives them.
    private static func links(in text: String) -> [(address: String, words: String)] {
        var seen = Set<String>()
        // An address may hold one pair of brackets, as init(_:) does, and a label in code any, as `init([Int])` does.
        return text.matches(of: /\[(`[^`]*`|[^\]]*)\]\((\/(?:[^()\s]|\([^()\s]*\))+)\)|^\s*(\/(?:documentation|design|tutorials)\/\S+)\s*$/.anchorsMatchLineEndings())
            .compactMap { match in
                let address = String(match.2 ?? match.3 ?? "")
                return seen.insert(address).inserted ? (address, String(match.1 ?? "").trimmingCharacters(in: ["`"])) : nil
            }
    }

    /// The answer from its character `from`, as much as one answer holds, and how to read on.
    private static func answer(_ text: String, from: Int) throws -> ToolAnswer {
        let length = text.count
        guard from == 0 || from < length else { throw Refusal("offset: this answer has \(length) characters") }
        let end = from + longestAnswer
        return .text(text.dropFirst(from).prefix(longestAnswer)
            + (length > end ? "\n\n… \(length - end) more characters: ask again with offset: \(end)" : ""))
    }

    // MARK: addresses

    /// What a caller typed, as the store writes an address: a page of developer.apple.com, a link of a guide, or `Vision/some-article`.
    static func address(_ typed: String) throws -> (page: String, section: String?) {
        var path = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        // No page of Apple's has an address as long as this.
        guard path.count <= 600 else { throw Refusal("address: 600 characters at most, and this one \(path.count)") }
        let place = path.replacing(/^(?:https?:\/)?\//.ignoresCase(), with: "").split(maxSplits: 1, omittingEmptySubsequences: false) { "?#".contains($0) }
        if let page = SwiftGuides.address(String(place.first ?? "")) {
            return (page, path.firstIndex(of: "#").map { String(path[path.index(after: $0)...]) }.flatMap { $0.isEmpty ? nil : $0.removingPercentEncoding ?? $0 })
        }
        if path.lowercased().hasPrefix("developer.apple.com") { path = "https://" + path }
        if let scheme = path.range(of: "://") {
            let kind = path[..<scheme.lowerBound].lowercased(), rest = path[scheme.upperBound...]
            let host = rest.prefix { $0 != "/" && $0 != ":" }.lowercased()
            guard kind == "doc" || (["https", "http"].contains(kind) && host == "developer.apple.com") else {
                throw Refusal("address: only Apple's documentation and Swift's guides are here, and \(jsonText(typed)) is not an address of developer.apple.com or swift.org")
            }
            path = String(rest.drop { $0 != "/" })
        }
        let fragment = path.firstIndex(of: "#").map { String(path[$0...]) } ?? ""
        path = path.prefix { $0 != "?" && $0 != "#" } + fragment
        path = path.removingPercentEncoding ?? path
        let parts = path.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        var page = "/" + (parts.first ?? "").trimmingCharacters(in: ["/", " "])
        if !["/documentation", "/design", "/tutorials"].contains(where: { page.lowercased() == $0 || page.lowercased().hasPrefix($0 + "/") }) {
            page = "/documentation" + page
        }
        return (page, parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil)
    }

    /// The page of an address: as written, then in any case, then with the ending Apple tells two pages of one name apart by.
    private func find(_ page: String, _ database: Database) throws -> [String] {
        func pages(_ condition: String, _ values: [Any?]) throws -> [String] {
            try database.rows("SELECT DISTINCT asset_id FROM attributes WHERE \(condition)", values).compactMap { $0["asset_id"] as? String }
        }
        for found in [try pages("asset_id = ?", [page]), try pages("asset_id = ? COLLATE NOCASE", [page])] where !found.isEmpty { return found }
        // Only a declaration's page has such an ending: Model-data is an article, and no answer to Model.
        return try pages("substr(asset_id, 1, ?) = ? COLLATE NOCASE AND type = 'symbol' AND instr(substr(asset_id, ?), '/') = 0 AND instr(asset_id, '#') = 0",
                         [page.count + 1, page + "-", page.count + 2])
            .filter { isEnding($0.dropFirst(page.count)) }.sorted()
    }

    /// Articles whose title holds every one of the words, those of the framework that was named first.
    private func near(_ page: String, _ database: Database) throws -> [(address: String, title: String)] {
        let words = searchTerms(page.split(separator: "/").last.map(String.init) ?? "").split(separator: " ").prefix(8).map(String.init)
        guard !words.isEmpty else { return [] }
        let framework = "/" + page.split(separator: "/").prefix(2).joined(separator: "/") + "/"
        return try database.rows(
            "SELECT DISTINCT asset_id, title FROM attributes WHERE instr(asset_id, '#') = 0 AND type IN ('article', 'tutorial')"
                + words.map { _ in " AND instr(' ' || lower(title), ' ' || ?) > 0" }.joined()
                + " ORDER BY substr(asset_id, 1, ?) = ? COLLATE NOCASE DESC, length(title), asset_id LIMIT 8",
            words + [framework.count, framework]).map { ($0["asset_id"] as? String ?? "", $0["title"] as? String ?? "") }
    }

    /// A page of Swift's own guides, its sections as Apple's store would have them, and where it is on the web.
    private func swiftPage(_ page: String) throws -> (sections: [Section], web: String) {
        guard let home else { throw Downloads.none("Swift's guides are") }
        guard let found = try SwiftGuides.kept(in: home).pages.first(where: { $0.address.lowercased() == page.lowercased() }) else {
            throw Refusal("Swift's guides on this Mac have no page \(page). `list-sections \(SwiftGuides.root)` lists them, and with the address of one its pages. `search-guides` finds a page by what it is about.")
        }
        return (found.parts.enumerated().map { row, part in
            Section(address: found.address + (part.anchor.map { "#" + $0 } ?? ""), title: part.anchor == nil ? part.title : "\(found.title): \(part.title)", text: part.text, isTopic: part.isList, row: row)
        }, found.web)
    }

    /// The one page of an address, or nil when there is none.
    private func only(_ page: String, _ database: Database) throws -> String? {
        let found = try find(page, database)
        if found.count > 1 { throw Refusal("several pages have this address; name one:\n" + found.joined(separator: "\n")) }
        return found.first
    }

    private func missing(_ page: String, _ database: Database) throws -> Refusal {
        let near = try near(page, database)
        return Refusal("Apple's documentation on this Mac has no page \(page)."
            + (near.isEmpty ? "" : "\nArticles with these words in their title:\n" + near.map { "  \($0.address)  \($0.title)" }.joined(separator: "\n"))
            + "\nFor a type or a member, `show-api` reads the SDK. `search-guides` finds a page by what it is about.")
    }

    /// The beginnings by which words are found in another form: `recogni` finds `recognizing` for `recognize`.
    static func stems(_ words: Set<String>) -> Set<String> { Set(words.filter { $0.count > 3 }.map { String($0.prefix(max(4, $0.count - 3))) }) }

    /// A page whole when it has up to `most` characters, else those of the named sections that fit, with the one
    /// that holds most of `words`, and the list of the others.
    func excerpt(_ address: String, sections wanted: [String], words: Set<String>, most: Int) throws -> String {
        let page = String(address.prefix { $0 != "#" })
        let all = SwiftGuides.address(String(page.dropFirst())) == nil ? try sections(of: page, try open().0) : try swiftPage(page).sections
        guard let opening = all.first(where: { $0.anchor == nil }) else { throw Refusal(Self.changed) }
        func headed(_ section: Section) -> String {
            section.anchor == nil ? section.text : "## \(section.title.replacing("\(opening.title): ", with: "", maxReplacements: 1))\n\n\(section.text)"
        }
        var shown = all.filter { $0.anchor != "See-Also" }
        if shown.reduce(0, { $0 + $1.text.count }) > most {
            // The best section always, cut when it is long itself, and others after it while there is room.
            var room = most
            var chosen = wanted.compactMap { address in shown.first { $0.address == address } }
            let held = shown.map { section in (section: section, count: Self.stems(words).count { stem in plainWords(section.title + " " + section.text).contains { $0.hasPrefix(stem) } }) }
            if let best = held.max(by: { $0.count < $1.count }), !chosen.contains(where: { $0.address == best.section.address }) { chosen.insert(best.section, at: min(1, chosen.count)) }
            shown = chosen.enumerated().compactMap { rank, section in
                guard rank == 0 || section.text.count <= room else { return nil }
                var section = section
                if section.text.count > most { section.text = section.text.prefix(most) + "…\n(\(section.text.count - most) more characters: read-guide \(section.address))" }
                room -= section.text.count
                return section
            }
        }
        let left = all.filter { section in !section.text.isEmpty && section.anchor != "See-Also" && !shown.contains { $0.address == section.address } }
        let rest = left.isEmpty ? "" : left.count > 20 ? "This page has \(left.count) more sections: `list-sections` lists them." : "Not shown of this page, with their characters:\n"
            + left.map { "  \($0.anchor.map { "#" + $0 } ?? "its opening")  (\($0.text.count))" }.joined(separator: "\n")
        return (["# \(opening.title)\n\(page)"] + shown.map(headed) + [rest]).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    // MARK: read-guide

    /// Whether the last part of an address can be a declaration's name. An article's is words with dashes between.
    private static func isName(_ page: String) -> Bool {
        let parts = page.split(separator: "/")
        guard parts.first == "documentation", parts.count > 2, let name = parts.last?.prefix(while: { $0 != "(" }) else { return false }
        return name.lastIndex(of: "-").map { isEnding(name[$0...]) && name[$0...].contains { $0.isNumber || $0 == "." } } ?? true
    }

    /// `record` gives what the SDK says of an address that has no page here: Apple's store lacks many declarations'.
    public func guide(_ input: Input, sectionsOnly contents: Bool = false, record: (String) -> String? = { _ in nil }) throws -> ToolAnswer {
        guard let typed = input.string("address"), !typed.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw Refusal("address: a page of Apple's documentation: /documentation/Vision, or /design/Human-Interface-Guidelines/buttons#Style")
        }
        let whole = try input.flag("full", says: "true for a long page in full") ?? false
        let from = try input.whole("offset", default: 0, from: 0, to: 10_000_000)
        var asked = try Self.address(typed)
        if let section = input.string("section") { asked.section = String(section.trimmingPrefix("#")) }
        let page: String, all: [Section], web: String?
        if SwiftGuides.address(String(asked.page.dropFirst())) != nil {
            let found = try swiftPage(asked.page)
            (page, all, web) = (found.sections.first?.address ?? asked.page, found.sections, found.web)
        } else {
            let (database, _, _) = try open()
            guard let found = try only(asked.page, database) else {
                if Self.isName(asked.page), let record = record(asked.page) {
                    return .text("Apple's documentation on this Mac has no page \(asked.page). The iOS SDK declares it, and this is its record:\n\n\(record)")
                }
                throw try missing(asked.page, database)
            }
            (page, all, web) = (found, try sections(of: found, database), nil)
        }
        guard let opening = all.first(where: { $0.anchor == nil }) else { throw Refusal(Self.changed) }
        let rest = all.filter { $0.anchor != nil }
        func name(_ section: Section) -> String {
            section.title.hasPrefix(opening.title + ": ") ? String(section.title.dropFirst(opening.title.count + 2)) : section.title
        }
        func listed(_ sections: [Section]) -> String {
            sections.map { "  #\($0.anchor ?? "")  \(name($0))  (\($0.text.count))" }.joined(separator: "\n")
        }

        /// At most a hundred: the C libraries' pages have thousands.
        func some(_ sections: [Section]) -> String {
            listed(Array(sections.prefix(100)))
                + (sections.count > 100 ? "\n  … \(sections.count - 100) more: `list-sections` lists them all, and `section` takes words of a title" : "")
        }

        if let wanted = asked.section {
            var matching = rest.filter { $0.anchor == wanted }
            if matching.isEmpty { matching = rest.filter { $0.anchor?.lowercased() == wanted.lowercased() } }
            if matching.isEmpty {
                // Words of its title, for a section whose address is not known.
                let words = plainWords(wanted)
                func holding(_ matches: (String, String) -> Bool) -> [Section] {
                    rest.filter { section in
                        let title = plainWords(name(section))
                        return !words.isEmpty && words.allSatisfy { word in title.contains { matches($0, word) } }
                    }
                }
                matching = holding(==)
                if matching.isEmpty { matching = holding { $0.hasPrefix($1) } }
            }
            if matching.count == 1 {
                return try Self.answer("# \(opening.title): \(name(matching[0]))\n\(matching[0].address)\n\n\(matching[0].text)", from: from)
            }
            // The web's #overview and #return-value are headings inside the opening, and no sections here.
            let inOpening = opening.text.split(separator: "\n").contains { plainWords(String($0)) == plainWords(wanted) }
            guard inOpening else {
                throw Refusal("\(page) has \(matching.isEmpty ? "no section" : "\(matching.count) sections for") \(jsonText(wanted)). "
                    + (rest.isEmpty ? "It has no sections: ask for the page." : "Its sections, with their characters:\n"
                        + some(matching.isEmpty ? rest : matching)))
            }
        }

        let head = "# \(opening.title)\n\(page)" + (web.map { "\n" + $0 } ?? "")
            + (Self.inParts(rest) ? "\nApple changed this page in parts: the order of its sections here may not be the page's." : "")
        if contents {
            let lines = rest.map { section -> String in
                let links = section.isTopic ? Self.links(in: section.text) : []
                return listed([section]) + links.map { "\n      \($0.address)" + ($0.words.isEmpty ? "" : "  \($0.words)") }.joined()
            }
            return try Self.answer(([head] + (lines.isEmpty ? ["It has no sections."] : lines)).joined(separator: "\n"), from: from)
        }
        let length = all.reduce(0) { $0 + $1.text.count }
        if length <= longPage || whole || rest.isEmpty {
            return try Self.answer(([head, opening.text] + rest.map { "## \(name($0))\n\n\($0.text)" })
                .map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n"), from: from)
        }
        return try Self.answer([
            head, opening.text,
            "The page goes on, \(length) characters in all. Read one section with `section`, or the whole page with `full`. "
                + "Its sections, with their characters:\n" + some(rest),
        ].joined(separator: "\n\n"), from: from)
    }
}

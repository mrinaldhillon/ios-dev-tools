import Foundation
public import ToolKit

// Which guides cover a subject. SQLite's full-text index is made here from the documentation Xcode keeps on this
// Mac, of the pages that explain: articles, tutorials, the Human Interface Guidelines, and the opening of each
// framework and collection. The pages of the types are a table of their own, since among the guides they crowd them
// out. They say things the SDK's comments leave out, such as that an API does not work in Simulator.
//
// Words find a page when they are the page's own. The caller is a model that knows how Apple writes, so it is asked for
// phrases in Apple's terms, and what they find is merged. `docs/design/ios-docs.md` has the measurements.

/// Raised when what the index holds changes: a file of another number is made again.
private let finderSchema = 1

public struct GuideFinder: Sendable {
    let guides: Guides
    let home: IndexHome

    // MARK: the index

    private enum Table: String { case guides, apis }

    /// Whether a section holds something to read: many of the design guidelines' have a title alone, or only links.
    private static func says(_ address: String, _ title: String, _ text: String) -> Bool {
        guard address.contains("#") else { return true }
        return text.dropFirst(text.hasPrefix(title) ? title.count : 0).split(separator: "\n").contains {
            let line = $0.trimmingCharacters(in: .whitespaces)
            return !line.isEmpty && !line.hasPrefix("<doc:") && !(line.hasPrefix("[") && line.hasSuffix(")"))
        }
    }

    private func fill(_ index: Database, from store: Database) throws {
        func pages(_ condition: String) throws -> [(address: String, title: String, text: String)] {
            try store.rows("""
                SELECT asset_id, json_extract(CAST(document AS TEXT), '$.title') AS title, json_extract(CAST(document AS TEXT), '$.content') AS text
                FROM documents WHERE \(condition)
                """).compactMap { row in
                guard let address = row["asset_id"] as? String, let title = row["title"] as? String, let text = row["text"] as? String else { return nil }
                return (address, title, text)
            }
        }
        func of(_ types: String) -> String { "asset_id IN (SELECT asset_id FROM attributes WHERE type IN (\(types)))" }
        let guides = try pages(of("'article', 'tutorial', 'supplementary'") + " OR (instr(asset_id, '#') = 0 AND asset_id NOT LIKE '%-Implementations' AND \(of("'topic'")))")
        // The page of a type is one step under its framework's: /documentation/Vision/OCRTool.
        let apis = try pages("asset_id LIKE '/documentation/%/%' AND asset_id NOT LIKE '/documentation/%/%/%' AND instr(asset_id, '#') = 0 AND " + of("'symbol'"))
        guard !guides.isEmpty else { throw Refusal(Guides.changed) }
        // Swift's own guides stand among Apple's, so that one search ranks them all. Their lists of pages are not searched.
        let swift = ((try? SwiftGuides.kept(in: home))?.pages ?? []).filter { $0.address != SwiftGuides.root }.flatMap { page in
            page.parts.filter { !$0.isList && !$0.text.isEmpty }.map { part in
                (address: page.address + (part.anchor.map { "#" + $0 } ?? ""), title: part.anchor == nil ? page.title : "\(page.title): \(part.title)", text: part.text)
            }
        }
        for (table, pages) in [(Table.guides, guides + swift), (.apis, apis)] {
            try index.execute("CREATE VIRTUAL TABLE \(table) USING fts5(address, title, text, tokenize='porter unicode61'); BEGIN;")
            for page in pages where Self.says(page.address, page.title, page.text) {
                try index.run("INSERT INTO \(table)(address, title, text) VALUES (?,?,?)", [page.address, page.title, page.text])
            }
            try index.execute("COMMIT;")
        }
    }

    /// The index for the documentation on this Mac, made when there is none yet: that takes a second or two. Where it
    /// cannot be written, as in a sandbox or on a full disk, it is made in memory for this one answer.
    private func index(again: Bool = false) throws -> Database {
        let (store, release, _) = try guides.open()
        // Another edition of Swift's guides is known by when its file was written.
        let swift = try? FileManager.default.attributesOfItem(atPath: home.directory.appendingPathComponent(SwiftGuides.file).path)[.modificationDate] as? Date
        let place = home.directory.appendingPathComponent("guides-\(finderSchema)-\(release)\(swift.map { "-\(Int($0.timeIntervalSince1970 * 1000))" } ?? "").sqlite")
        if again { try? FileManager.default.removeItem(at: place) }
        if FileManager.default.fileExists(atPath: place.path) || (try? make(place, from: store)) != nil {
            return try Database(path: place.path, readOnly: true)
        }
        let memory = try Database(path: ":memory:", readOnly: false)
        try fill(memory, from: store)
        return memory
    }

    /// Writes the index beside its place and puts it there whole. Another session may be doing the same: the first
    /// one's file stays, since SQLite gives up on a file that is replaced while it is read.
    private func make(_ place: URL, from store: Database) throws {
        let files = FileManager.default, building = home.directory.appendingPathComponent("building-\(UUID().uuidString).sqlite")
        defer { for end in ["", "-journal"] { try? files.removeItem(atPath: building.path + end) } }
        try files.createDirectory(at: home.directory, withIntermediateDirectories: true)
        let file = try Database(path: building.path, readOnly: false)
        try fill(file, from: store)
        file.close()
        guard renamex_np(building.path, place.path, UInt32(RENAME_EXCL)) == 0 || errno == EEXIST else { throw Refusal(String(cString: strerror(errno))) }
        for old in try files.contentsOfDirectory(at: home.directory, includingPropertiesForKeys: [.contentModificationDateKey]) {
            let name = old.lastPathComponent
            // The index of another release, and what a program that was stopped left behind.
            let left = name.hasPrefix("building-")
                && ((try? old.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()) < Date(timeIntervalSinceNow: -3600)
            if left || (name.hasPrefix("guides-") && name != place.lastPathComponent) { try? files.removeItem(at: old) }
        }
    }

    // MARK: finding

    struct Hit { var address: String, title: String, text: String }

    /// The condition that keeps what lies under an address, and the values it takes.
    private static func inside(_ under: [String]) -> (String, [Any?]) {
        guard !under.isEmpty else { return ("1", []) }
        return ("(" + under.map { _ in "address = ? COLLATE NOCASE OR address LIKE ? ESCAPE '\\' OR address LIKE ? ESCAPE '\\'" }.joined(separator: " OR ") + ")",
                under.flatMap { [$0, like($0) + "/%", like($0) + "#%"] as [Any?] })
    }

    /// The pages of one table that the searches find, best first.
    private static func find(_ searches: [[String]], in table: Table, _ index: Database, under: [String], most: Int) throws -> [Hit] {
        let (inside, place) = inside(under)
        var score: [String: Double] = [:], found: [String: Hit] = [:]
        for words in searches {
            // Any word counts, a rare one more than a common one, and one in the title five times one in the text.
            let rows = try index.rows("SELECT address, title, text FROM \(table) WHERE \(table) MATCH ? AND \(inside) ORDER BY bm25(\(table), 1.0, 5.0, 1.0), address LIMIT 50",
                                      [words.map { "\"\($0)\"" }.joined(separator: " OR ")] + place)
            for (rank, row) in rows.enumerated() {
                guard let address = row["address"] as? String else { continue }
                // Reciprocal rank fusion: what several phrases find comes before what a single one finds.
                score[address, default: 0] += 1 / Double(60 + rank)
                found[address] = Hit(address: address, title: row["title"] as? String ?? "", text: row["text"] as? String ?? "")
            }
        }
        // A page is listed once, by its best piece: `read-guide` reads the rest of it.
        var pages = Set<Substring>()
        let best = score.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.filter { pages.insert($0.key.prefix { $0 != "#" }).inserted }
        return best.prefix(most).compactMap { found[$0.key] }
    }

    // MARK: what is printed

    /// The line of a page that has most of the words, without its links and pictures, and cut around the first of them.
    static func line(of text: String, title: String, words: Set<String>) -> String {
        let body = text.hasPrefix(title) ? String(text.dropFirst(title.count)) : text
        let stems = Guides.stems(words).sorted()
        let lines = Guides.unlinked(Guides.readable(body))
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        func held(_ line: String) -> Int {
            let has = plainWords(line)
            return stems.count { stem in has.contains { $0.hasPrefix(stem) } }
        }
        var best = lines.first ?? "", most = 0
        for line in lines {
            let count = held(line)
            if count > most { (best, most) = (line, count) }
        }
        guard best.count > 200 else { return best }
        let first = stems.compactMap { best.range(of: $0, options: .caseInsensitive)?.lowerBound }.min() ?? best.startIndex
        let from = min(max(0, best.distance(from: best.startIndex, to: first) - 60), best.count - 200)
        return (from > 0 ? "…" : "") + best.dropFirst(from).prefix(200) + (from + 200 < best.count ? "…" : "")
    }

    /// Up to `most` guides and three pages of types, and what the search was limited to.
    private func found(_ searches: [[String]], under: [String], most: Int) throws -> (guides: [Hit], apis: [Hit], index: Database) {
        func search(_ index: Database) throws -> (guides: [Hit], apis: [Hit], index: Database) {
            (try Self.find(searches, in: .guides, index, under: under, most: most), try Self.find(searches, in: .apis, index, under: under, most: 3), index)
        }
        // An index that cannot be read is damaged, and is made once more.
        let index = try index()
        do { return try search(index) } catch { return try search(self.index(again: true)) }
    }

    /// What `search-guides` finds, in its order.
    func hits(_ searches: [[String]], frameworks: [String]) throws -> [Hit] {
        let found = try found(searches, under: frameworks.map { try Guides.address($0).page }, most: 8)
        return found.guides + found.apis
    }

    /// The page of a type by its name, whatever its words are; nil when there is none, or when several frameworks have one.
    func page(of type: String, frameworks: [String]) throws -> Hit? {
        let (inside, place) = Self.inside(try frameworks.map { try Guides.address($0).page })
        let rows = try index().rows("SELECT address, title, text FROM apis WHERE apis MATCH ? AND title = ? AND \(inside) LIMIT 2", ["title:\"\(type)\"", type] + place)
        guard rows.count == 1, let address = rows[0]["address"] as? String else { return nil }
        return Hit(address: address, title: type, text: rows[0]["text"] as? String ?? "")
    }

    /// Whether Apple's documentation has pages under a framework's address.
    func has(framework: String) throws -> Bool {
        let (inside, place) = Self.inside([try Guides.address(framework).page]), index = try index()
        return try !index.rows("SELECT 1 AS n FROM guides WHERE \(inside) LIMIT 1", place).isEmpty || !index.rows("SELECT 1 AS n FROM apis WHERE \(inside) LIMIT 1", place).isEmpty
    }

    // MARK: guides

    public func guides(_ input: Input) throws -> ToolAnswer {
        let asked = "phrases: one to three phrases, each in the words Apple's page would use: [\"recognizing text in images\", \"text recognition request\"]"
        guard let phrases = input.strings("phrases"), (1...3).contains(phrases.count), phrases.allSatisfy({ $0.count <= 300 }) else { throw Refusal(asked) }
        let searches = phrases.map { plainWords($0) }
        guard searches.allSatisfy({ !$0.isEmpty }) else { throw Refusal(asked) }
        let most = try input.whole("limit", default: 8, from: 1, to: 50)
        let framework = input.string("framework")
        let under = try input.flag("higOnly", says: "true for the Human Interface Guidelines alone") ?? false ? "/design" : framework.map { try Guides.address($0).page }
        let found = try found(searches, under: under.map { [$0] } ?? [], most: most), index = found.index

        guard !found.0.isEmpty || !found.1.isEmpty else {
            let (inside, place) = Self.inside(under.map { [$0] } ?? [])
            if let under, try index.rows("SELECT 1 AS n FROM guides WHERE \(inside) LIMIT 1", place).isEmpty {
                throw Refusal("framework: no guide has an address under \(under)")
            }
            throw Refusal("no guide\(under.map { " under \($0)" } ?? "") holds any of these words. Try the words Apple's documentation would use"
                + (under == nil ? "" : ", or search all frameworks"))
        }
        let words = Set(searches.joined())
        func listed(_ hits: [Hit]) -> String {
            hits.map { "\($0.address)  \($0.title)\n    \(Self.line(of: $0.text, title: $0.title, words: words))" }.joined(separator: "\n")
        }
        return .text([listed(found.0), found.1.isEmpty ? "" : "Pages of APIs with these words:\n" + listed(found.1)]
            .filter { !$0.isEmpty }.joined(separator: "\n\n"))
    }
}

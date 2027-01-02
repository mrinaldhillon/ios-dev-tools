public import Foundation
public import ToolKit

// One question, taken through the look-ups a reader would make one after another: the APIs it names, the pages that
// cover it, the best of them read, and the release notes on those APIs. What it cannot do is judge whether the page
// answers the question, so it stops after the first page and lists the next.
//
// Xcode's DocumentationSearch finds pages by meaning, and this program by words. The plugin's hook passes the answer of
// the first through here, where the two lists are merged. `docs/design/ios-docs.md` has the measurements.

struct LookUp: Sendable {
    /// A page up to this length comes whole, which nine in ten do; of a longer one, the sections that were found.
    static let page = 16_000
    static let others = 9
    /// The SDK's comment on a type or a member that the question names comes whole up to this length, which nineteen in twenty of the types' do; of a longer one, its first paragraph.
    static let comment = 2_000

    let docs: Docs, guides: Guides, finder: GuideFinder, downloads: Downloads

    init(run: @escaping Runner, home: IndexHome, guides: Guides) {
        docs = Docs(run: run, home: home, guides: guides)
        finder = GuideFinder(guides: guides, home: home)
        downloads = Downloads(home: home, run: run)
        self.guides = guides.with(home)
    }

    private static func pageOf(_ address: String) -> String { address.prefix { $0 != "#" }.lowercased() }

    /// The words of a question that are written as code: `LanguageModelSession`, `Tool.name`, `.padding(_:)`, `ignoresSafeArea`, and
    /// whatever stands in backticks, which is how a type of one word (List) is told from the word. One small letter before a
    /// capital is how products are spelled (iPad), so such a word counts in backticks only.
    static func names(in question: String) -> [String] {
        var seen = Set<String>()
        return question.matches(of: /`[.@]?([A-Za-z_][^`\s]*)`|([A-Za-z_][A-Za-z0-9_]*(?:[.\/][A-Za-z_][A-Za-z0-9_]*)*(?:\((?:[A-Za-z_][A-Za-z0-9_]*:)*\))?)/).compactMap { match in
            if let code = match.1 { return String(code) }
            guard let word = match.2, word.contains(/[a-z0-9][A-Z]|[A-Z]{2}[a-z]|[A-Za-z][.\/][A-Za-z]|\(/), word.wholeMatch(of: /[a-z][A-Z][A-Za-z0-9]*/) == nil else { return nil }
            return String(word)
        }.filter { seen.insert($0).inserted }
    }

    /// What the SDK says of the names, and the names that it knows.
    private func records(_ names: [String], frameworks: [String]) -> (text: [String], known: [String]) {
        let found = names.prefix(6).compactMap { name in docs.named(name, frameworks: frameworks, prose: Self.comment).map { (name, $0) } }
        // A name that could not be looked up is not to pass for one that the SDK does not have.
        return (found.map(\.1) + (names.isEmpty ? [] : [docs.caveat()].compactMap { $0 }), found.map(\.0))
    }

    /// Refuses a framework that neither the SDK nor the documentation has.
    func check(framework: String) throws {
        guard try docs.has(framework: framework) || finder.has(framework: framework) else {
            throw Refusal("framework: neither the SDK nor Apple's documentation has \(jsonText(framework)) (search-frameworks lists the names)")
        }
    }

    /// `found` is what another search gave, best first.
    func answer(_ question: String, frameworks: [String], found: [GuideFinder.Hit] = []) throws -> String {
        let words = Array(plainWords(question).prefix(60))
        guard !words.isEmpty else { throw Refusal("question: a question, or the words of one") }
        let own: [GuideFinder.Hit]
        do { own = try finder.hits([words], frameworks: frameworks) } catch where !found.isEmpty { own = [] }

        // A page counts once in each list, by its place there; one that both have comes before one that a single list has.
        var score: [String: Double] = [:], pieces: [String: [GuideFinder.Hit]] = [:], order: [String] = []
        for list in [found, own] {
            var rank = 0.0, seen = Set<String>()
            for hit in list {
                let page = Self.pageOf(hit.address)
                if pieces[page] == nil { order.append(page) }
                if !(pieces[page] ?? []).contains(where: { $0.address == hit.address }) { pieces[page, default: []].append(hit) }
                guard seen.insert(page).inserted else { continue }
                score[page, default: 0] += 1 / (60 + rank)
                rank += 1
            }
        }
        var ranked = order.enumerated().sorted { (score[$1.element]!, $0.offset) < (score[$0.element]!, $1.offset) }.map(\.element)
        let (records, known) = records(Self.names(in: question), frameworks: frameworks)
        // The own page of a type that the question names comes second. Words may not bring it up, since pages that show the type
        // in use hold its name more often. Not first: a question that names a type is more often answered by a guide.
        for name in known where name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
            guard let own = try? finder.page(of: name, frameworks: frameworks), pieces[Self.pageOf(own.address)] == nil else { continue }
            pieces[Self.pageOf(own.address)] = [own]
            ranked.append(Self.pageOf(own.address))
        }
        let named = ranked.dropFirst().filter { page in pieces[page]!.contains { !$0.address.contains("#") && known.contains($0.title) } }
        ranked = ranked.prefix(1) + named + ranked.dropFirst().filter { !named.contains($0) }
        var parts = records.isEmpty ? [] : ["The iOS SDK on what the question names:\n\n" + records.joined(separator: "\n\n")]

        if let best = ranked.first, let first = pieces[best]?.first {
            if let text = try? guides.excerpt(first.address, sections: pieces[best]!.map(\.address), words: Set(words), most: Self.page) {
                parts.append("The page that fits best:\n\n" + text)
            } else {
                parts.append("The passage that fits best:\n\n# \(first.title)\n\(first.address)\n\n" + Guides.readable(String(first.text.prefix(Self.page))) + (first.text.count > Self.page ? "…" : ""))
            }
        }
        let samples = Set((try? downloads.samples().samples.map { $0.address.lowercased() }) ?? [])
        let rest = ranked.dropFirst().prefix(Self.others).compactMap { page in
            pieces[page]?.first.map { "\($0.address)  \($0.title)\(samples.contains(page) ? "  (sample project)" : "")\n    \(GuideFinder.line(of: $0.text, title: $0.title, words: Set(words)))" }
        }
        if !rest.isEmpty { parts.append("If that page does not answer it, the next ones, best first; `read-guide` reads one. When none does, give `search-guides` three guesses at Apple's wording:\n\n" + rest.joined(separator: "\n")) }
        let notes = downloads.notes(naming: known, words: words)
        if !notes.isEmpty { parts.append("Release notes that name these APIs; `search-release-notes` has more:\n\n" + notes.joined(separator: "\n")) }
        guard !parts.isEmpty else { throw Refusal("nothing in the SDK or in Apple's guides\(frameworks.isEmpty ? "" : " of " + frameworks.joined(separator: ", ")) holds these words. Ask in the words Apple's documentation would use") }
        if let note = downloads.swiftNote(on: parts.joined()) { parts.append(note) }
        return parts.joined(separator: "\n\n")
    }

    // MARK: the hook

    private struct Passages: Decodable {
        struct Document: Decodable { var uri: String, title: String?, contents: String? }
        var documents: [Document]
    }

    /// The text of a tool's answer in any of the forms a client passes it on in.
    private static func text(_ answer: Any?) -> String? {
        if let text = answer as? String { return text }
        if let blocks = answer as? [[String: Any]] { return blocks.compactMap { $0["text"] as? String }.joined() }
        guard let answer = answer as? [String: Any] else { return nil }
        if answer["documents"] != nil { return (try? JSONSerialization.data(withJSONObject: answer)).map { String(decoding: $0, as: UTF8.self) } }
        return text(answer["structuredContent"]) ?? text(answer["content"])
    }

    /// Claude Code runs this after Xcode's DocumentationSearch, with the call and its answer, and shows the model what it
    /// returns in place of that answer. Nil leaves the answer as it is, which is what every doubt comes to.
    func refined(_ call: Data) -> Data? {
        guard let call = try? JSONSerialization.jsonObject(with: call) as? [String: Any], let input = call["tool_input"] as? [String: Any],
              let question = input["query"] as? String, let raw = Self.text(call["tool_response"]),
              let passages = try? JSONDecoder().decode(Passages.self, from: Data(raw.utf8)), !passages.documents.isEmpty else { return nil }
        let frameworks = input["frameworks"] as? [String] ?? []
        let hits = passages.documents.map { GuideFinder.Hit(address: $0.uri, title: $0.title ?? "", text: String(($0.contents ?? "").prefix(Self.page + 1))) }
        guard let merged = try? answer(question, frameworks: frameworks, found: hits) else { return nil }
        let answer = "ios-docs has merged the \(hits.count) passages of this search with its own.\n\n" + merged
        guard answer.count < raw.count else { return nil }
        return try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": [
            "hookEventName": "PostToolUse", "updatedToolOutput": [["type": "text", "text": answer]],
        ]], options: .withoutEscapingSlashes)
    }
}

/// `ios-docs refine-xcode-search`: reads the hook's input, and prints its output or nothing.
public func refineXcodeSearch(_ call: Data, run: @escaping Runner, home: IndexHome = IndexHome(), guides: Guides = Guides()) -> Data? {
    LookUp(run: run, home: home, guides: guides).refined(call)
}

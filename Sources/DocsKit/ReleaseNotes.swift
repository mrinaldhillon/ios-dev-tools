import Foundation
import ToolKit

/// Apple's release notes of Xcode and of iOS, as `download-data` keeps them.
struct ReleaseNotes: Codable {
    struct Item: Codable { var product: String, release: [Int], title: String, area: String, kind: String, text: String }
    var downloaded: String
    /// The iOS SDK's release they were downloaded for. Xcode has the same number.
    var sdk: String
    var items: [Item]
}

/// Apple's headings for what kind of note follows, and one word for each.
private let kinds = ["New Features": "new", "Deprecations": "deprecated", "Known Issues": "known", "Resolved Issues": "resolved"]

extension Downloads {
    func notes() throws -> ReleaseNotes { try kept(ReleaseNotes.self, "release-notes.json", what: "Apple's release notes are") }

    /// The notes of the installed SDK's major release up to the installed one, and of the major release before it.
    func getNotes() throws -> String {
        guard let sdk = installedSDKVersion(run: run) else { throw Refusal("xcrun finds no iOS SDK, so it is not known which releases to get") }
        let installed = Self.numbers(sdk)
        var items: [ReleaseNotes.Item] = [], pages = 0
        for (product, folder, prefix) in [("Xcode", "xcode-release-notes", "xcode"), ("iOS", "ios-ipados-release-notes", "ios-ipados")] {
            let references = try json(Self.pages + folder + ".json")["references"] as? [String: Any] ?? [:]
            let page = try Regex("/documentation/\(folder)/(\(prefix)-([0-9]{1,3}(?:_[0-9]{1,3}){0,3})-release-notes)", as: (Substring, Substring, Substring).self)
            // A page's name is all that is taken from the list into an address.
            let named = Set(references.values.compactMap { (($0 as? [String: Any])?["url"] as? String)?.wholeMatch(of: page).map { String($0.output.1) } })
            let releases = named.map { (name: $0, release: Self.numbers($0.dropFirst(prefix.count + 1).dropLast("-release-notes".count).replacing("_", with: "."))) }
            let before = releases.map { $0.release[0] }.filter { $0 < installed[0] }.max()
            let wanted = releases.filter { ($0.release[0] == installed[0] && !installed.lexicographicallyPrecedes($0.release)) || $0.release[0] == before }
            guard !wanted.isEmpty else { throw Refusal("Apple's list names no release notes of \(product) \(installed[0])") }
            for (name, release) in wanted.sorted(by: { $1.release.lexicographicallyPrecedes($0.release) }) {
                let read = Self.items(of: try json(Self.pages + "\(folder)/\(name).json"), product: product, release: release)
                guard !read.isEmpty else { throw Refusal("\(name) no longer has the form this version of ios-docs reads") }
                items += read
                pages += 1
            }
        }
        try keep(ReleaseNotes(downloaded: Self.today, sdk: sdk, items: items), as: "release-notes.json")
        return "\(items.count) notes on \(pages) pages, of Xcode and iOS up to \(sdk)"
    }

    /// `27.0` is 27, as Apple's page is named.
    private static func numbers(_ text: some StringProtocol) -> [Int] {
        var numbers = text.split(separator: ".").map { Int($0) ?? 0 }
        while numbers.count > 1, numbers.last == 0 { numbers.removeLast() }
        return numbers.isEmpty ? [0] : numbers
    }

    /// A page's notes: under a heading of level 3, the area, and one of level 4, the kind, each entry of a list is one.
    static func items(of page: [String: Any], product: String, release: [Int]) -> [ReleaseNotes.Item] {
        let references = page["references"] as? [String: Any] ?? [:]
        let title = ((page["metadata"] as? [String: Any])?["title"] as? String ?? "").firstMatch(of: /[0-9][0-9.]*(?: (?:Beta|RC)(?: [0-9]+)?)?/).map { String($0.0) }
        var area: String?, kind = "", items: [ReleaseNotes.Item] = []
        for section in page["primaryContentSections"] as? [[String: Any]] ?? [] {
            for block in section["content"] as? [[String: Any]] ?? [] {
                if block["type"] as? String == "heading" {
                    let text = plainLine(block["text"] as? String ?? ""), level = block["level"] as? Int ?? 0
                    if level == 3 { (area, kind) = (text, "") } else if level < 3 { area = nil } else if level == 4 { kind = kinds[text] ?? text.lowercased() }
                    continue
                }
                guard let area else { continue }
                for entry in (block["items"] as? [[String: Any]]) ?? [block] {
                    let text = plainLine(Self.words(entry, references))
                    if !text.isEmpty {
                        items.append(.init(product: product, release: release, title: title ?? release.map(String.init).joined(separator: "."), area: area, kind: kind, text: text))
                    }
                }
            }
        }
        return items
    }

    /// The text of a block of Apple's pages: words, code, and what a link shows.
    private static func words(_ node: Any?, _ references: [String: Any]) -> String {
        if let nodes = node as? [Any] { return nodes.map { words($0, references) }.joined() }
        guard let node = node as? [String: Any] else { return "" }
        var text = node["text"] as? String ?? ""
        switch node["type"] as? String {
        case "codeVoice": text += "`\(node["code"] as? String ?? "")`"
        case "codeListing": text += " `" + (node["code"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ") + "` "
        case "reference": text += node["overridingTitle"] as? String ?? (references[node["identifier"] as? String ?? ""] as? [String: Any])?["title"] as? String ?? ""
        case "link": text += node["title"] as? String ?? ""
        case "paragraph": text += " "
        default: break
        }
        return text + ["inlineContent", "content", "items"].map { words(node[$0], references) }.joined()
    }

    /// Up to two notes that name one of these APIs and hold two more of the question's words, those with most of them first.
    /// A note names `Tool.name` when it has both words, and a name that is also an English word (`scale`) when it has it as code.
    func notes(naming names: [String], words: [String]) -> [String] {
        guard !names.isEmpty, let notes = try? notes() else { return [] }
        let named = names.map { $0.prefix { $0 != "(" }.split { "./".contains($0) }.map(String.init) }.filter { !$0.isEmpty }
        let stems = Guides.stems(Set(words).subtracting(named.joined().map { $0.lowercased() }))
        let chosen = notes.items.enumerated().compactMap { place, item -> (held: Int, place: Int, item: ReleaseNotes.Item)? in
            let has = Set(plainWords(item.text))
            guard named.contains(where: { parts in
                parts.allSatisfy { has.contains($0.lowercased()) } && (parts.count > 1 || parts[0].contains(/[a-z0-9][A-Z]/) || item.text.contains("`\(parts[0])"))
            }) else { return nil }
            let held = stems.count { stem in has.contains { $0.hasPrefix(stem) } }
            return held > 1 ? (held, place, item) : nil
        }.sorted { ($1.held, $0.place) < ($0.held, $1.place) }.prefix(2).map(\.item).map { "\($0.product) \($0.title)  \($0.kind)  \($0.area)\n    \($0.text.prefix(400))\($0.text.count > 400 ? "…" : "")" }
        return chosen.isEmpty ? [] : chosen + [late(notes)].compactMap { $0 }
    }

    /// That the notes were downloaded for another SDK than the installed one.
    private func late(_ notes: ReleaseNotes) -> String? {
        installedSDKVersion(run: run).flatMap { $0 == notes.sdk ? nil : "These notes were downloaded for \(notes.sdk), and the installed SDK is \($0): ios-docs download-data gets the newer ones." }
    }

    // MARK: search-release-notes

    func searchNotes(_ input: Input) throws -> ToolAnswer {
        let notes = try notes()
        let kind = input.has("kind") ? try input.matching("kind", kinds.values.sorted().joined(separator: "|"), says: "one of new, deprecated, known, resolved") : nil
        let named = try input.text("framework"), framework = named.map(frameworkKey), words = try input.text("words")
        let filed = notes.items.filter { framework == nil || frameworkKey($0.area) == framework }
        guard !filed.isEmpty else { throw Refusal("no release note is filed under \(named ?? "")\(words == nil ? ". Ask with `words`, or with nothing for the areas" : ": ask without `framework`")") }
        var items = filed.filter { kind == nil || $0.kind == kind }
        // What was searched, for an answer that finds nothing.
        let searched = "release note" + (named.map { " under \($0)" } ?? "") + (kind.map { " of kind \($0)" } ?? "")
        guard !items.isEmpty else { throw Refusal("there is no \(searched); of other kinds there \(filed.count == 1 ? "is 1" : "are \(filed.count)")") }
        let late = late(notes).map { "\n\n" + $0 } ?? ""
        var opening = ""
        if let words {
            let (found, every) = try wordSearch(words, in: items.map { ("\($0.area) \(frameworkKey($0.area))", $0.text) })
            guard !found.isEmpty else { throw Refusal("no \(searched) holds any of these words") }
            // Of notes that hold every word, the newest release's come first; in one release the best match does.
            items = found.map { items[$0] }
            if every { items = items.enumerated().sorted { ($0.element.release == $1.element.release) ? $0.offset < $1.offset : $1.element.release.lexicographicallyPrecedes($0.element.release) }.map(\.element) } else { opening = someWords }
        } else if framework == nil, kind == nil {
            let areas = Dictionary(grouping: items, by: \.area).map { area, notes in
                let counts = ["new", "deprecated", "known", "resolved"].compactMap { kind in let n = notes.count { $0.kind == kind }; return n > 0 ? "\(n) \(kind)" : nil }
                return "\(area)  \(counts.isEmpty ? "\(notes.count)" : counts.joined(separator: ", "))"
            }
            return .text("Areas of the release notes of Xcode and iOS, each with its notes. Ask with `words`, or `framework` for one area:\n\n" + (try listed(areas.sorted(), input, most: 200)) + late)
        }
        let rows = items.map { "\($0.product) \($0.title)  \($0.kind)  \($0.area)\n    \($0.text)" }
        return .text(opening + (try listed(rows, input, most: 20)) + late)
    }
}

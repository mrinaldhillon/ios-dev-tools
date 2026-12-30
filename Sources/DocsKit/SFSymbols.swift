import Foundation
import ToolKit

// Apple's own list of SF Symbols, read where the system keeps it: in the newest iOS simulator on this Mac, or else in macOS.

struct SFSymbols {
    let source: String
    private let releases: [String: String], terms: [String: [String]], categories: [String: [String]], restrictions: [String: String]
    private let renamed: [String: String], filled: [String: String]

    init(run: Runner) throws {
        var bundle = URL(fileURLWithPath: "/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources"), source = "macOS, since this Mac has no iOS simulator"
        if let done = try? run(["/usr/bin/xcrun", "simctl", "list", "runtimes", "-j"], 60), done.status == 0,
           let runtimes = (try? JSONSerialization.jsonObject(with: done.stdout) as? [String: Any])?["runtimes"] as? [[String: Any]],
           let newest = runtimes.filter({ $0["platform"] as? String == "iOS" && $0["isAvailable"] as? Bool == true })
               .max(by: { ($0["version"] as? String ?? "").compare($1["version"] as? String ?? "", options: .numeric) == .orderedAscending }),
           let root = newest["runtimeRoot"] as? String {
            bundle = URL(fileURLWithPath: root).appendingPathComponent("System/Library/CoreServices/CoreGlyphs.bundle")
            source = "\(newest["name"] as? String ?? "iOS") (\(newest["buildversion"] as? String ?? "?"))"
        }
        func read<Value>(_ name: String, as type: Value.Type) -> Value? {
            guard let data = try? Data(contentsOf: bundle.appendingPathComponent(name)) else { return nil }
            return try? PropertyListSerialization.propertyList(from: data, format: nil) as? Value
        }
        guard let names = read("name_availability.plist", as: [String: Any].self), let years = names["symbols"] as? [String: String],
              let known = names["year_to_release"] as? [String: [String: String]], !years.isEmpty
        else { throw Refusal("the list of SF Symbols in \(source) no longer has the form this version of ios-docs reads. Apple's SF Symbols app shows them") }
        self.source = source
        releases = years.mapValues { known[$0]?["iOS"] ?? "?" }
        terms = read("symbol_search.plist", as: [String: [String]].self) ?? [:]
        categories = read("symbol_categories.plist", as: [String: [String]].self) ?? [:]
        restrictions = read("symbol_restrictions.strings", as: [String: String].self) ?? [:]
        renamed = read("name_aliases.strings", as: [String: String].self) ?? [:]
        filled = read("nofill_to_fill.strings", as: [String: String].self) ?? [:]
    }

    /// A symbol redrawn for one language: `character.ar`. The system chooses it, so it is found by its name only.
    private func isForOneLanguage(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: "."), releases[String(name[..<dot])] != nil else { return false }
        return Self.languages.contains(String(name[name.index(after: dot)...]))
    }
    /// Codes of two letters, and the two of three letters that Apple draws for. Of the others, `car` and `pro` are also words.
    private static let languages = Set(Locale.LanguageCode.isoLanguageCodes.map(\.identifier).filter { $0.count == 2 } + ["mni", "sat"])

    func search(_ input: Input) throws -> ToolAnswer {
        guard let words = try input.text("words"), words.count <= 100 else { throw Refusal("words: a symbol's name, heart.fill, or what it shows, in up to 100 characters") }
        let ending = "\n\nFrom \(source)."
        if let release = releases[words] {
            let kinds = categories[words] ?? []
            let lines = ["\(words)  [iOS \(release)+]",
                         renamed[words].map { "an old name of \($0), which is the one to use" }, restrictions[words].map { "restricted: \($0)" },
                         filled[words].map { "filled: \($0)" }, filled.first { $0.value == words }.map { "outline: \($0.key)" },
                         kinds.contains("variable") ? "draws a variable value" : nil,
                         terms[words].map { "shows: \($0.joined(separator: ", "))" }]
            return .text(lines.compactMap { $0 }.joined(separator: "\n    ") + ending)
        }
        let names = releases.keys.filter { renamed[$0] == nil && !isForOneLanguage($0) }.sorted()
        if words.wholeMatch(of: /[a-z0-9]+(\.[a-z0-9]+)+/) != nil {
            // Asked for by a name that does not exist: the names that differ from it least.
            let near = names.map { ($0.difference(from: words).count, $0) }.sorted { $0 < $1 }.prefix(5).map { "\($0.1)  [iOS \(releases[$0.1] ?? "?")+]" }
            throw Refusal("there is no SF Symbol named \(words). The nearest names:\n" + near.joined(separator: "\n") + ending)
        }
        let (found, every) = try wordSearch(words, in: names.map { ($0, ((terms[$0] ?? []) + (categories[$0] ?? [])).joined(separator: " ")) })
        guard !found.isEmpty else { throw Refusal("no SF Symbol has any of these words in its name or in Apple's words for it" + ending) }
        let rows = found.map { "\(names[$0])  [iOS \(releases[names[$0]] ?? "?")+]\(restrictions[names[$0]] == nil ? "" : "  restricted")" }
        return .text((every ? "" : someWords) + (try listed(rows, input, most: 20)) + ending)
    }
}

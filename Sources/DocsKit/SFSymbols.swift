import Foundation
import ToolKit

// Apple's own list of SF Symbols, read where the system keeps it: in the newest iOS simulator on this Mac, or else in macOS.

struct SFSymbols {
    let source: String
    let releases: [String: String], terms: [String: [String]], categories: [String: [String]], restrictions: [String: String]
    let renamed: [String: String], filled: [String: String]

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

    /// The names to choose from: no old one, and none that the system chooses itself.
    /// Found anew at each use, and written over as Swift's own texts: one out of a property list is slow to compare.
    private func names() -> [String] {
        releases.keys.filter { renamed[$0] == nil && !isForOneLanguage($0) }.sorted().map { String(decoding: Array($0.utf8), as: UTF8.self) }
    }

    /// The names by how little they differ from one that does not exist.
    private func nearest(_ name: String, among names: [String]) -> [(name: String, by: Int)] {
        names.map { ($0, $0.difference(from: name).count) }.sorted { ($0.1, $0.0) < ($1.1, $1.0) }
    }

    /// What to say of an old name: an iOS that is older than the new one draws nothing for it.
    private func newName(_ now: String) -> String { "an old name of \(now), which is the one to use from iOS \(releases[now] ?? "?") on" }

    func search(_ input: Input) throws -> ToolAnswer {
        guard let words = try input.text("words"), words.count <= 100 else { throw Refusal("words: a symbol's name, heart.fill, or what it shows, in up to 100 characters") }
        let ending = "\n\nFrom \(source)."
        if let release = releases[words] {
            let kinds = categories[words] ?? []
            let lines = ["\(words)  [iOS \(release)+]",
                         renamed[words].map(newName), restrictions[words].map { "restricted: \($0)" },
                         filled[words].map { "filled: \($0)" }, filled.first { $0.value == words }.map { "outline: \($0.key)" },
                         kinds.contains("variable") ? "draws a variable value" : nil,
                         terms[words].map { "shows: \($0.joined(separator: ", "))" }]
            return .text(lines.compactMap { $0 }.joined(separator: "\n    ") + ending)
        }
        if let now = renamed[words] { return .text("\(words)\n    \(newName(now))" + ending) }
        let names = names()
        if words.wholeMatch(of: /[a-z0-9]+(\.[a-z0-9]+)+/) != nil {
            // Asked for by a name that does not exist: the names that differ from it least.
            let near = nearest(words, among: names).prefix(5).map { "\($0.name)  [iOS \(releases[$0.name] ?? "?")+]" }
            throw Refusal("there is no SF Symbol named \(words). The nearest names:\n" + near.joined(separator: "\n") + ending)
        }
        let (found, every) = try wordSearch(words, in: names.map { ($0, ((terms[$0] ?? []) + (categories[$0] ?? [])).joined(separator: " ")) })
        guard !found.isEmpty else { throw Refusal("no SF Symbol has any of these words in its name or in Apple's words for it" + ending) }
        let rows = found.map { "\(names[$0])  [iOS \(releases[names[$0]] ?? "?")+]\(restrictions[names[$0]] == nil ? "" : "  restricted")" }
        return .text((every ? "" : someWords) + (try listed(rows, input, most: 20)) + ending)
    }
}

// MARK: the symbols that a project names

extension SFSymbols {
    /// A symbol's name is a text, so the compiler cannot check it: a wrong one builds and draws nothing. Held to Apple's list is every
    /// text that an argument for a symbol's name takes, and any other text with a dot that is a symbol's name or is one but for a slip.
    func check(_ input: Input) throws -> ToolAnswer {
        let most = try input.whole("limit", default: 40, from: 1, to: 500), given = input.strings("names") ?? []
        let repository = try Repository(input.string("project") ?? FileManager.default.currentDirectoryPath), files = try repository.files()
        let oldest = try input.text("ios") ?? deploymentTarget(of: repository, files)
        guard oldest.map({ $0.wholeMatch(of: /[0-9]+(\.[0-9]+)*/) != nil }) ?? true else { throw Refusal("ios: the oldest iOS the app runs on: 26 or 26.4") }
        let names = names()
        var faults: [String] = [], remarks: [String] = [], met: Set<String> = [], read = 0
        func isNewer(_ release: String, than oldest: String) -> Bool { release.compare(oldest, options: .numeric) == .orderedDescending && release != oldest + ".0" }

        /// What is wrong with a name at a place. `isMeant` when only a symbol's name can stand there.
        func judge(_ name: String, at place: String, isMeant: Bool, asks: String? = nil) {
            if let now = renamed[name] {
                met.insert(name)
                let since = releases[now] ?? "?"
                if let oldest, !isNewer(since, than: oldest) { faults.append("\(place): \(name) is an old name of \(now)"); return }
                // The new name draws nothing on an iOS that does not have it yet.
                remarks.append("\(place): \(name) is an old name of \(now), which came with iOS \(since): the old one is right for as long as the app runs on an older iOS")
                if releases[name] == nil { return }
            }
            guard let release = releases[name] else {
                let near = isMeant ? nearest(name, among: names).prefix(3).filter { $0.by < 8 }.map(\.name) : slip(in: name, among: names).map { [$0] } ?? []
                if isMeant || !near.isEmpty {
                    met.insert(name)
                    let said = "\(place): there is no SF Symbol \(shown(String(name.prefix(100))))" + (near.isEmpty ? "" : ". The nearest: \(near.joined(separator: ", "))")
                    if isMeant { faults.append(said) } else { remarks.append(said + ", if this text is meant as one") }
                }
                return
            }
            met.insert(name)
            if let why = restrictions[name] { remarks.append("\(place): \(name) is restricted: \(why)") }
            guard let oldest, isNewer(release, than: oldest) else { return }
            let said = "\(place): \(name) came with iOS \(release): nothing is drawn on an older iOS"
            if let asks, asks.compare(release, options: .numeric) != .orderedAscending || asks + ".0" == release {
                remarks.append(said + ", unless the `#available` in this file keeps it from there")
            } else { faults.append(said) }
        }

        for name in files where name.hasSuffix(".swift") {
            guard let data = FileManager.default.contents(atPath: repository.path(of: name)), data.count <= longestFile else {
                remarks.append("\(shown(name)) was not read: it is over \(longestFile >> 20) MB, a link or not there")
                continue
            }
            read += 1
            let text = plain(data), bytes = Array(text.utf8)
            var reader = SwiftReader(text)
            let code = reader.read()
            guard !reader.texts.isEmpty else { continue }
            // The newest iOS that the file asks for before it goes on.
            let asks = String(decoding: code, as: UTF8.self).matches(of: /[#@]available\s*\([^)\n]*?iOS\s+([0-9]+(?:\.[0-9]+)*)/).map { String($0.1) }
                .max { $0.compare($1, options: .numeric) == .orderedAscending }
            var line = 1, at = 0
            for (range, built) in reader.texts.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
                while at < range.lowerBound { line += bytes[at] == 10 ? 1 : 0; at += 1 }
                let named = String(decoding: bytes[range], as: UTF8.self), place = "\(shown(name)):\(line)"
                if isSymbolArgument(range, in: code) {
                    if !built, !isJoined(range, in: code) { if !named.isEmpty { judge(named, at: place, isMeant: true, asks: asks) } } else if given.isEmpty {
                        remarks.append("\(place): \"\(shown(String(named.prefix(100))))\" is put together at run time: pass what it can become as `names`")
                    }
                } else if !built, named.utf8.count <= 100, named.wholeMatch(of: /[a-z0-9]+(\.[a-z0-9]+)+/) != nil {
                    judge(named, at: place, isMeant: false, asks: asks)
                }
            }
        }
        for name in given { judge(name, at: "names", isMeant: true) }
        if oldest == nil { remarks.append("No project file here says which iOS the app is built for, so none was held to it: pass `ios`") }

        func listed(_ lines: [String]) -> String { lines.prefix(most).joined(separator: "\n") + (lines.count > most ? "\n… \(lines.count - most) more (raise limit)" : "") }
        func some(_ count: Int, _ one: String) -> String { "\(count) \(one)\(count == 1 ? "" : "s")" }
        let looked = remarks.isEmpty ? "" : "\n\nTo look at:\n" + listed(remarks)
        let target = oldest.map { "iOS \($0), the oldest the project is built for" }
        guard faults.isEmpty else {
            throw Refusal("\(some(faults.count, "fault")) in the SF Symbols that \(some(read, "Swift file")) name\(read == 1 ? "s" : ""), held to \(source)\(target.map { " and to \($0)" } ?? ""):\n" + listed(faults) + looked)
        }
        return .text("\(some(met.count, "SF Symbol")) \(met.count == 1 ? "is" : "are") named in \(some(read, "Swift file")). Each is in \(source), by the name it has there"
            + (target.map { ", and in \($0)" } ?? "") + "." + looked)
    }

    /// The symbol a text with dots is but for one or two letters. Anything else is no symbol's name.
    private func slip(in name: String, among names: [String]) -> String? {
        guard name.utf8.count >= 8 else { return nil }
        return names.first { abs($0.utf8.count - name.utf8.count) <= 2 && ($0.hasPrefix(name.prefix(3)) || $0.hasSuffix(name.suffix(3))) && $0.difference(from: name).count <= 2 }
    }

    /// The lowest iOS that a project file, a file of build settings or, where there is neither, a package names.
    private func deploymentTarget(of repository: Repository, _ files: [String]) -> String? {
        func lowest(_ ends: [String], _ setting: Regex<(Substring, Substring)>) -> String? {
            var found: [String] = []
            for name in files where ends.contains(where: { name.hasSuffix($0) }) {
                guard let data = FileManager.default.contents(atPath: repository.path(of: name)) else { continue }
                var text = String(decoding: data, as: UTF8.self)
                if !name.contains(".xcodeproj/") { text.replace(/(?:^|[ \t])\/\/.*/.anchorsMatchLineEndings(), with: "") }  // what is commented out is no setting
                found += text.matches(of: setting).map { String($0.output.1).replacing("_", with: ".") }
            }
            return found.min { $0.compare($1, options: .numeric) == .orderedAscending }
        }
        // A project.xcproj writes "KEY": "26.0", the older form and an .xcconfig KEY = 26.0; a condition in brackets may follow the key.
        let setting = /\bIPHONEOS_DEPLOYMENT_TARGET(?:\[[^\]\n]*\])*"?\s*[:=]\s*"?([0-9]+(?:\.[0-9]+)*)\b/
        return lowest([".xcodeproj/project.pbxproj", ".xcodeproj/project.xcproj", ".xcconfig"], setting)
            ?? lowest(["Package.swift"], /\.iOS\(\s*(?:\.v|")([0-9]+(?:[._][0-9]+)*)/)
    }
}

private func next(_ places: some Sequence<Int>, in code: [UInt8]) -> [UInt8] { Array(places.lazy.map { code[$0] }.filter { $0 != 32 && $0 != 10 && $0 != 9 }.prefix(2)) }

/// Whether a text is added to another one: "chevron." + side.
private func isJoined(_ text: Range<Int>, in code: [UInt8]) -> Bool {
    let plus = UInt8(ascii: "+")
    return next(text.upperBound..<min(code.count, text.upperBound + 80), in: code).first == plus
        || next((max(0, text.lowerBound - 80)..<text.lowerBound).reversed(), in: code).first == plus
}

/// Whether a text is what an argument such as `systemImage:` takes, also as one of two after a `?`, and not one that something is compared with.
private func isSymbolArgument(_ text: Range<Int>, in code: [UInt8]) -> Bool {
    let equal = UInt8(ascii: "=")
    let after = next(text.upperBound..<min(code.count, text.upperBound + 80), in: code), before = next((max(0, text.lowerBound - 80)..<text.lowerBound).reversed(), in: code)
    if after.count == 2, after[1] == equal, [equal, UInt8(ascii: "!")].contains(after[0]) { return false }
    if before.count == 2, before[0] == equal, [equal, UInt8(ascii: "!"), UInt8(ascii: "~")].contains(before[1]) { return false }
    var depth = 0, start = text.lowerBound
    scan: while start > max(0, text.lowerBound - 500) {
        switch code[start - 1] {
        case UInt8(ascii: ")"), UInt8(ascii: "]"), UInt8(ascii: "}"): depth += 1
        case UInt8(ascii: "("), UInt8(ascii: "["), UInt8(ascii: "{"):
            if depth == 0 { break scan }
            depth -= 1
        case UInt8(ascii: ","), UInt8(ascii: ";"): if depth == 0 { break scan }
        default: break
        }
        start -= 1
    }
    // As the SDK names them: systemImage, systemName, systemImageName, minimumValueSystemImage, forSystemImageNamed, symbolName.
    return String(decoding: code[start..<text.lowerBound], as: UTF8.self)
        .prefixMatch(of: /\s*(?:(?:system|\w*System)(?:Image|Name|ImageNamed?)|symbolName|\w*SymbolName)\s*:/) != nil
}

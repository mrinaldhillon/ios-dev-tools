import CryptoKit
import Foundation
public import ToolKit

// The look-ups a change owes: a type that Apple added in the last two releases, or has deprecated, is
// what a model is least likely to remember rightly.

private let program = "/usr/bin/git"
/// A Swift file longer than this is generated, and is named and not read.
let longestFile = 1 << 20

/// A Swift file with lines that were not there before, and their numbers from 0.
struct ChangedFile {
    var name: String
    var text: String
    var added: [Int]
}

/// A git repository, read without starting a program that its own configuration names: `git diff` would run the
/// filters of a repository on its files, so the files are compared here, and git gives only names and stored texts.
struct Repository {
    let root: String

    /// What the comparison found, and the files it could not make it for.
    struct Change {
        var files: [ChangedFile] = []
        var tooLong: [String] = []
        /// Not all of a partial clone's texts are on this Mac, and a question must not reach the network for them.
        var missing: [String] = []
        /// Every Swift file of the project.
        var names: [String] = []
    }

    private static func said(in directory: String, _ words: [String], input: Data = Data()) -> Data? {
        guard let done = try? SystemCommand.run([program, "-C", directory, "--no-pager", "--no-optional-locks", "--no-lazy-fetch",
                                                 "-c", "core.fsmonitor=false"] + words, timeout: 60, input: input), done.status == 0 else { return nil }
        return done.stdout
    }

    init(_ directory: String) throws {
        guard directory.hasPrefix("/"), let said = Self.said(in: directory, ["rev-parse", "--show-toplevel"]) else {
            throw Refusal("project: \(jsonText(directory)) is not in a git repository; give the absolute path of a project that is")
        }
        root = String(decoding: said, as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    private func git(_ words: [String], input: Data = Data()) throws -> Data {
        guard let said = Self.said(in: root, words, input: input) else { throw Refusal("git could not read \(root): git \(words.joined(separator: " "))") }
        return said
    }

    private func names(_ output: Data) -> [String] { output.split(separator: 0).map { String(decoding: $0, as: UTF8.self) } }

    /// The commit a change since `base` begins at: where this branch left it.
    func start(of base: String) throws -> String {
        func commit(_ words: String...) -> String? {
            Self.said(in: root, words).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .newlines) }
                .flatMap { $0.wholeMatch(of: /[0-9a-f]{40,64}/) == nil ? nil : $0 }
        }
        guard let named = commit("rev-parse", "--verify", "--quiet", "--end-of-options", base + "^{commit}") else {
            throw Refusal("base: \(jsonText(base)) names no commit of this repository")
        }
        return commit("merge-base", named, "HEAD") ?? named
    }

    /// The stored texts of these names, in one call; a text that is not on this Mac is left out.
    private func stored(_ hashes: Set<String>) throws -> [String: Data] {
        guard !hashes.isEmpty else { return [:] }
        let said = try git(["cat-file", "--batch"], input: Data((hashes.sorted().joined(separator: "\n") + "\n").utf8))
        var found: [String: Data] = [:], at = said.startIndex
        // `<hash> blob <size>`, the text and a line's end; or `<hash> missing`.
        while let end = said[at...].firstIndex(of: UInt8(ascii: "\n")) {
            let head = String(decoding: said[at..<end], as: UTF8.self).split(separator: " ")
            at = end + 1
            guard head.count == 3, let size = Int(head[2]), size >= 0, at + size < said.endIndex else { continue }
            found[String(head[0])] = said[at..<at + size]
            at += size + 1
        }
        return found
    }

    func path(of name: String) -> String { root + "/" + name }

    /// The files git knows or would add, by their paths from the root.
    func files() throws -> [String] { Set(names(try git(["ls-files", "-z", "--cached", "--others", "--exclude-standard"]))).sorted() }

    /// What the working tree's Swift files have that they did not have at `commit`. A line that only moved, in its
    /// file or to another, was there before, and is not the change's.
    func change(since commit: String) throws -> Change {
        var before: [String: String] = [:]
        for entry in names(try git(["ls-tree", "-r", "-z", "--full-tree", commit])) {
            // 100644 blob <hash>\t<name>; a link's mode begins with 12, a submodule's with 16.
            let parts = entry.split(separator: "\t", maxSplits: 1)
            if parts.count == 2, parts[0].hasPrefix("100"), parts[1].hasSuffix(".swift") { before[String(parts[1])] = parts[0].split(separator: " ").last.map(String.init) }
        }
        var change = Change(), now: [(name: String, data: Data)] = []
        for name in try files() where name.hasSuffix(".swift") {
            guard let about = try? FileManager.default.attributesOfItem(atPath: path(of: name)), about[.type] as? FileAttributeType == .typeRegular else { continue }
            change.names.append(name)
            let size = about[.size] as? Int ?? 0
            guard size <= 64 * longestFile, let data = FileManager.default.contents(atPath: path(of: name)) else { change.tooLong.append(name); continue }
            if let hash = before[name], hash == Self.hash(of: data, like: hash) { continue }
            if size > longestFile { change.tooLong.append(name) } else { now.append((name, data)) }
        }
        let here = Set(change.names), gone = before.keys.filter { !here.contains($0) }
        let texts = try stored(Set((now.map(\.name) + gone).compactMap { before[$0] }))

        var removed: [String: Int] = [:]
        func lines(_ text: String) -> [String] { text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }
        for name in gone { for line in before[name].flatMap({ texts[$0] }).map({ lines(plain($0)) }) ?? [] { removed[line, default: 0] += 1 } }
        for (name, data) in now {
            var old: [String: Int] = [:]
            if let hash = before[name] {
                guard let text = texts[hash] else { change.missing.append(name); continue }
                for line in lines(plain(text)) { old[line, default: 0] += 1 }
            }
            let text = plain(data)
            let added = lines(text).enumerated().compactMap { number, line -> Int? in
                guard let left = old[line], left > 0 else { return number }
                old[line] = left - 1
                return nil
            }
            old = old.filter { $0.value > 0 }
            removed.merge(old, uniquingKeysWith: +)
            // A file that differs in its line endings alone is not changed.
            if !added.isEmpty || !old.isEmpty { change.files.append(ChangedFile(name: name, text: text, added: added)) }
        }
        for index in change.files.indices {
            let all = lines(change.files[index].text)
            change.files[index].added.removeAll { number in
                guard let left = removed[all[number]], left > 0 else { return false }
                removed[all[number]] = left - 1
                return true
            }
        }
        return change
    }

    /// The name git stores a text under, by the kind of hash this repository uses.
    private static func hash(of data: Data, like other: String) -> String {
        let whole = Data("blob \(data.count)\0".utf8) + data
        let bytes = other.count == 64 ? Array(SHA256.hash(data: whole)) : Array(Insecure.SHA1.hash(data: whole))
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// A file's name is the repository's to give: no character of it may act on a terminal.
func shown(_ name: String) -> String { String(name.map { $0.unicodeScalars.contains { $0.properties.generalCategory == .control } ? "?" : $0 }) }

/// A file's text with every line ended as git counts them, and without a byte order mark.
func plain(_ data: Data) -> String {
    let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    return text.unicodeScalars.first == "\u{FEFF}" ? String(text.unicodeScalars.dropFirst()) : text
}

/// Reads Swift far enough to tell code from comments, texts and regular expressions, which it blanks.
struct SwiftReader {
    var code: [UInt8]
    /// The texts between quotation marks, without the marks: where each stands, and whether `\(` puts something into it.
    private(set) var texts: [(range: Range<Int>, built: Bool)] = []
    private var at = 0
    /// How many texts the reader is inside: `"\(f("\(x)"))"`. Past a depth no one writes, a text is all text.
    private var depth = 0
    /// The last byte of code that is no space, and whether a space or a line's end came after it.
    private var last: UInt8 = 0, spaced = true, word: [UInt8] = []

    private static let quote = UInt8(ascii: "\""), slash = UInt8(ascii: "/"), star = UInt8(ascii: "*"), sign = UInt8(ascii: "#")
    private static let newline = UInt8(ascii: "\n"), space = UInt8(ascii: " "), backslash = UInt8(ascii: "\\"), tab = UInt8(ascii: "\t")
    private static let open = UInt8(ascii: "("), close = UInt8(ascii: ")")
    /// A `/` after one of these begins an expression, and so a regular expression; after a name or a `)` it divides.
    private static let before = Set("(,=:[{&|;<>+-*%^~".utf8), words: Set<[UInt8]> = Set(["return", "in", "case", "where", "try", "await", "throw", "yield", "else", "is", "as"].map { Array($0.utf8) })

    init(_ text: String) { code = Array(text.utf8) }

    private func byte(_ offset: Int) -> UInt8? { at + offset < code.count ? code[at + offset] : nil }

    private func holds(_ bytes: [UInt8], at place: Int) -> Bool {
        place + bytes.count <= code.count && code[place..<place + bytes.count].elementsEqual(bytes)
    }

    private mutating func blank(_ count: Int) {
        for _ in 0..<count where at < code.count {
            if code[at] != Self.newline { code[at] = Self.space }
            at += 1
        }
    }

    mutating func read() -> [UInt8] {
        while at < code.count { readCode(untilClosed: false) }
        return code
    }

    /// Code to the end of the file, or to the `)` that closes what a text opened.
    private mutating func readCode(untilClosed: Bool) {
        var parentheses = 0
        (last, spaced, word) = (Self.open, false, [])
        while let now = byte(0) {
            if now == Self.slash, byte(1) == Self.slash {
                while let next = byte(0), next != Self.newline { blank(1) }
            } else if now == Self.slash, byte(1) == Self.star {
                readComment()
            } else if now == Self.quote {
                readText(signs: 0)
            } else if now == Self.sign {
                var signs = 1
                while byte(signs) == Self.sign { signs += 1 }
                if byte(signs) == Self.quote { readText(signs: signs) } else if byte(signs) == Self.slash { readExpression(signs: signs) } else { at += signs }
            } else if now == Self.slash, let end = endOfExpression() {
                blank(end - at)
                (last, spaced, word) = (Self.close, false, [])
            } else {
                if untilClosed {
                    if now == Self.open { parentheses += 1 }
                    if now == Self.close {
                        parentheses -= 1
                        if parentheses == 0 { at += 1; return }
                    }
                }
                if [Self.space, Self.newline, Self.tab].contains(now) {
                    spaced = true
                } else {
                    let isName = now >= 0x80 || now == UInt8(ascii: "_") || (0x30...0x39).contains(now) || (0x41...0x5A).contains(now) || (0x61...0x7A).contains(now)
                    word = isName ? (spaced ? [now] : word.count < 8 ? word + [now] : word) : []
                    (last, spaced) = (now, false)
                }
                at += 1
            }
        }
    }

    private mutating func readComment() {
        var open = 0
        while at < code.count {
            if byte(0) == Self.slash, byte(1) == Self.star { open += 1; blank(2) } else if byte(0) == Self.star, byte(1) == Self.slash {
                open -= 1; blank(2)
                if open == 0 { return }
            } else { blank(1) }
        }
    }

    /// `"text"` or `"""text"""`, either between # signs. What `\(` puts into a text is code.
    private mutating func readText(signs: Int) {
        blank(signs)
        let ending = [UInt8](repeating: Self.sign, count: signs)
        var end = [Self.quote] + ending, long = false
        if holds([Self.quote, Self.quote, Self.quote], at: at) {
            // `#"""#` is a text of one quotation mark: a long text ends on a later line than it begins on.
            var place = at + 1
            while place < code.count, code[place] != Self.newline, !holds(end, at: place) { place += 1 }
            long = signs == 0 || !holds(end, at: place)
        }
        if long { end = [Self.quote, Self.quote, Self.quote] + ending }
        blank(long ? 3 : 1)
        let escape = [Self.backslash] + ending
        depth += 1
        let start = at
        var built = false
        defer { depth -= 1; (last, spaced, word) = (Self.close, false, []) }
        while let now = byte(0) {
            if holds(end, at: at) {
                texts.append((start..<at, built))
                blank(end.count)
                return
            }
            if !long, now == Self.newline { return }
            if now == Self.backslash, holds(escape, at: at) {
                blank(escape.count)
                if byte(0) == Self.open, depth < 32 { built = true; readCode(untilClosed: true) } else if byte(0) != Self.newline { blank(1) }
            } else { blank(1) }
        }
    }

    /// `#/…/#`, on one line or on many.
    private mutating func readExpression(signs: Int) {
        let end = [Self.slash] + [UInt8](repeating: Self.sign, count: signs)
        blank(signs + 1)
        let long = byte(0) == Self.newline
        while let now = byte(0) {
            if holds(end, at: at) { blank(end.count); break }
            if !long, now == Self.newline { break }
            blank(now == Self.backslash && byte(1) != Self.newline ? 2 : 1)
        }
        (last, spaced, word) = (Self.close, false, [])
    }

    /// Where the regular expression that begins here ends, or nil when this `/` divides. Swift has none that begins or
    /// ends with a space, or that goes on after its line.
    private func endOfExpression() -> Int? {
        let begins = Self.before.contains(last) || Self.words.contains(word) || (spaced && (last == UInt8(ascii: "!") || last == UInt8(ascii: "?")))
        guard begins, let first = byte(1), ![Self.space, Self.tab, Self.newline].contains(first) else { return nil }
        var place = at + 1
        while place < code.count, code[place] != Self.newline {
            if code[place] == Self.slash { return code[place - 1] == Self.space ? nil : place + 1 }
            place += code[place] == Self.backslash ? 2 : 1
        }
        return nil
    }
}

/// Swift source with its comments, texts and regular expressions blanked, line for line: a name in prose is no use of it.
func swiftCode(_ text: String) -> [String] {
    var reader = SwiftReader(text)
    return String(decoding: reader.read(), as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
}

private let declaring: Set<Substring> = ["struct", "class", "enum", "protocol", "actor", "typealias"]

/// The names of a line of code that can be a type's: not a member's, which has a dot before it, unless that follows a
/// module's name; and not one that is declared there.
private func typeNames(in line: String, modules: Set<String>) -> [String] {
    var found: [String] = [], before: Substring = "", end = line.startIndex
    for match in line.matches(of: /[\p{L}_][\p{L}\p{N}_]*/) {
        let between = line[end..<match.range.lowerBound].trimmingCharacters(in: .whitespaces)
        // `...Dial` and `..<Dial` are ranges; `Kit.Dial` is Kit's type.
        let member = between.hasSuffix(".") && !between.hasSuffix("..") && !(between == "." && modules.contains(String(before)))
        let declared = between.isEmpty && (declaring.contains(before) || ["case", "func", "let", "var", "associatedtype"].contains(before))
        if !member && !declared { found.append(String(match.output)) }
        before = match.output
        end = match.range.upperBound
    }
    return found
}

/// Where the project declares a type of one of these names, each once.
private func declared(_ names: Set<String>, in repository: Repository, _ files: [String]) -> [String: (file: String, line: Int)] {
    var found: [String: (file: String, line: Int)] = [:]
    for file in files {
        guard found.count < names.count, let data = FileManager.default.contents(atPath: repository.path(of: file)), data.count <= longestFile else { continue }
        for name in names where found[name] == nil {
            // Most files do not hold the name at all.
            guard data.range(of: Data(" \(name)".utf8)) != nil else { continue }
            let line = swiftCode(plain(data)).firstIndex { line in
                let words = line.contains(name) ? line.matches(of: /[\p{L}_][\p{L}\p{N}_]*/).map(\.output) : []
                return zip(words, words.dropFirst()).contains { declaring.contains($0) && $1 == name[...] }
            }
            if let line { found[name] = (file, line + 1) }
        }
    }
    return found
}

extension Docs {
    /// The modules a file's code can name a type of: those it imports, what Apple split them into, the overlays
    /// between two of them, and Swift's own.
    private func inScope(_ code: [String], _ database: Database) throws -> Set<String> {
        var scope: Set<String> = ["Swift", "_Concurrency"]
        let imports = /\s*(?:(?:@\w+(?:\([^)]*\))?|public|package|internal|private|fileprivate)\s+)*import\s+(?:(?:class|struct|enum|protocol|typealias|func|var|let)\s+)?([A-Za-z_]\w*)/
        for line in code where line.contains("import") {
            for statement in line.split(separator: ";") { if let match = try imports.prefixMatch(in: statement) { scope.insert(String(match.1)) } }
        }
        for row in try database.rows("SELECT module, part FROM parts") {
            if let module = row["module"] as? String, let part = row["part"] as? String, scope.contains(module) { scope.insert(part) }
        }
        for row in try database.rows("SELECT name FROM modules WHERE substr(name, 1, 1) = '_'") {
            if let name = row["name"] as? String, scope.isSuperset(of: name.split(separator: "_").map(String.init)) { scope.insert(name) }
        }
        return scope
    }

    public func owed(_ input: Input) throws -> ToolAnswer {
        let base = input.string("base") ?? "HEAD"
        guard !base.isEmpty, !base.hasPrefix("-") else { throw Refusal("base: a commit or a branch: HEAD, main") }
        let most = try limit(input, default: 40)
        let repository = try Repository(input.string("project") ?? FileManager.default.currentDirectoryPath)
        let change = try repository.change(since: repository.start(of: base)), files = change.files
        func some(_ names: [String]) -> String { names.prefix(20).map(shown).joined(separator: ", ") + (names.count > 20 ? " and \(names.count - 20) more" : "") }
        let ending = (change.tooLong.isEmpty ? [] : ["Not read, over 1 MB: " + some(change.tooLong)])
            + (change.missing.isEmpty ? [] : ["Not compared, because this partial clone does not hold their earlier text (`git diff \(shown(base))` fetches it): " + some(change.missing)])
        guard !files.isEmpty else { return .text((["No Swift file differs from \(base)."] + ending).joined(separator: "\n\n")) }

        let (database, stale) = try index()
        let version = try database.rows("SELECT value FROM meta WHERE key = 'sdk_version'").first?["value"] as? String
        guard let release = version.flatMap({ Int($0.prefix { $0 != "." }) }) else { throw Refusal("the index names no version of the SDK: build it again with `ios-docs update-data`") }
        let recent = "(CAST(ios AS INTEGER) >= \(release - 1) OR deprecated = 1)"
        let types = "parent IS NULL AND kind IN ('struct', 'class', 'enum', 'protocol', 'actor', 'typealias', 'macro')"

        // Each such name, and the modules that declare it.
        var candidates: [String: Set<String>] = [:]
        for row in try database.rows("SELECT path, module, also FROM symbols WHERE \(types) AND \(recent)") {
            guard let path = row["path"] as? String else { continue }
            for module in [row["module"], row["also"]].compactMap({ $0 as? String }) { candidates[String(path.prefix { $0 != "(" }), default: []].insert(module) }
        }
        var found: [(name: String, row: [String: Any], place: String)] = [], met: Set<String> = []
        for file in files {
            let code = swiftCode(file.text), scope = try inScope(code, database)
            for number in file.added where number < code.count {
                for name in typeNames(in: code[number], modules: scope) {
                    for module in candidates[name, default: []].intersection(scope).sorted() where met.insert("\(module).\(name)").inserted {
                        // `#Preview` has a new form beside its old one, and a use does not say which it is.
                        let all = try database.rows("SELECT *, \(recent) AS recent FROM symbols WHERE \(types) AND (module = ? OR also = ?) "
                            + "AND (path = ? OR (path > ? AND path < ?)) ORDER BY path", [module, module, name, name + "(", name + ")"])
                        guard let row = all.first, all.allSatisfy({ $0["recent"] as? Int == 1 }) else { continue }
                        // An overlay's type is held under both of its modules' names.
                        if let home = row["module"] as? String, home != module, !met.insert("\(home).\(name)").inserted { continue }
                        found.append((name, row, "\(shown(file.name)):\(number + 1)"))
                    }
                }
            }
        }
        let what = "that iOS \(release - 1) or a later release added, or that"
        guard !found.isEmpty else {
            return answer(["The lines added since \(base), in \(files.count) Swift file\(files.count == 1 ? "" : "s"), use no type of the iOS SDK \(what) is deprecated."] + ending, stale)
        }
        let more = found.count > most ? ["… \(found.count - most) more (raise limit)"] : []
        let own = declared(Set(found.prefix(most).map(\.name)), in: repository, change.names)
        let listed = found.prefix(most).map { name, row, place in
            render(row, .first, note: "first at \(place)" + (own[name].map { "\n    this project declares a \(name) too, at \(shown($0.file)):\($0.line): see which one is meant" } ?? ""))
        }
        return answer(["# Types of the iOS SDK in the lines added since \(base) \(what) are deprecated: \(found.count)"] + listed + more + ending, stale)
    }
}

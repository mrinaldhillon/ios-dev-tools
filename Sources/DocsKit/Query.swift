import Foundation
public import ToolKit

private let typeKinds: Set<String> = ["struct", "class", "enum", "protocol", "actor", "extension"]
private let kindsOfType = "('struct', 'class', 'enum', 'protocol', 'actor', 'extension')"

/// How much of a declaration's documentation comment an answer carries; `upTo`: whole when it has no more characters, else its first paragraph.
enum Prose: Equatable { case whole, first, none, upTo(Int) }

/// A text for LIKE, in which only the text itself matches; the statement says ESCAPE '\'.
func like(_ text: String) -> String {
    text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
        .replacingOccurrences(of: "_", with: "\\_")
}

/// One declaration as an answer prints it: where and since when on the first line, then the
/// declaration, a deprecation, and its comment.
func render(_ row: [String: Any], _ prose: Prose, note: String? = nil) -> String {
    func text(_ name: String) -> String? { row[name] as? String }
    var since = text("ios").map { "iOS \($0)+" } ?? "iOS"
    // Apple stamps a declaration it means to deprecate, in no release named yet, with version 100000.
    let later = text("dep_since")?.hasPrefix("100000") == true
    if row["deprecated"] as? Int == 1 { since += later ? " · to be deprecated" : " · deprecated" + (text("dep_since").map { " \($0)" } ?? "") }
    var lines = ["\(text("path") ?? "?")  \(text("kind") ?? "?")  \(text("module") ?? "?")"
        + (text("extends").map { "  on \($0)" } ?? "") + "  [\(since)]"]
    if let note { lines.append("    \(note)") }
    lines.append("    " + (text("decl") ?? "").replacingOccurrences(of: "\n", with: " "))
    if row["deprecated"] as? Int == 1 {
        let why = [text("dep_message"), text("dep_renamed").map { "use \($0)" }, text("dep_obsoleted").map { "removed in iOS \($0)" }]
            .compactMap { $0 }.joined(separator: "; ")
        lines.append("    " + (later ? "to be deprecated" : "deprecated") + (why.isEmpty ? "" : ": \(why)"))
    }
    guard let doc = text("doc"), prose != .none else { return lines.joined(separator: "\n") }
    let short = if case .upTo(let most) = prose { doc.count > most } else { prose == .first }
    if short {
        let first = doc.components(separatedBy: "\n\n")[0].replacingOccurrences(of: "\n", with: " ")
        lines.append("  | " + (first.count > 240 ? first.prefix(240) + "…" : first))
    } else {
        let all = doc.components(separatedBy: "\n")
        lines += all.prefix(80).map { "  | \($0)" }
        if all.count > 80 { lines.append("  | … \(all.count - 80) more lines") }
    }
    return lines.joined(separator: "\n")
}

/// Facts about Apple's APIs, from the index of the installed iOS SDK.
public struct Docs: Sendable {
    let run: Runner
    public let home: IndexHome
    let guides: Guides

    public init(run: @escaping Runner, home: IndexHome = IndexHome(), guides: Guides = Guides()) {
        self.run = run
        self.home = home
        self.guides = guides
    }

    /// The index to answer from, and a line to end the answer with when it is not the installed SDK's.
    func index() throws -> (Database, stale: String?) {
        let installed = installedSDKBuild(run: run)
        let built = home.builds()
        if let installed, built.contains(installed) {
            return (try open(installed), nil)
        }
        guard let other = built.first else {
            throw Refusal("there is no index of the iOS SDK on this Mac yet. Make it once, in a shell: `ios-docs update-data` "
                + "(about half a minute; it needs Xcode). Until then, look the fact up in Xcode's DocumentationSearch.")
        }
        let why = installed.map { "the installed SDK is \($0)" } ?? "no Xcode is selected"
        return (try open(other),
                "note: this answer is from the index of SDK \(other), and \(why). `ios-docs update-data` brings it up to date.")
    }

    private func open(_ build: String) throws -> Database {
        let database = try Database(path: home.file(for: build).path, readOnly: true)
        guard try database.rows("SELECT value FROM meta WHERE key = 'schema'").first?["value"] as? String == String(indexSchema) else {
            throw Refusal("the index of SDK \(build) was built by another version of ios-docs, and this one does not read it. "
                + "Make it again, in a shell: `ios-docs update-data` (about half a minute).")
        }
        return database
    }

    /// A module as the index spells it, with the modules Apple split it into: its own name first.
    private func family(_ module: String, _ database: Database, _ stale: String?) throws -> [String] {
        guard let name = try database.rows("SELECT name FROM modules WHERE name = ? COLLATE NOCASE ORDER BY name = ? DESC LIMIT 1", [module, module])
            .first?["name"] as? String
        else { throw Refusal("the index has no framework \(jsonText(module)) (search-frameworks lists the names)" + (stale.map { "\n\($0)" } ?? "")) }
        return [name] + (try database.rows("SELECT part FROM parts WHERE module = ? ORDER BY part", [name]).compactMap { $0["part"] as? String })
    }

    /// `, with its parts …` for a heading, when a framework has any.
    private func withParts(_ family: [String]) -> String {
        family.count == 1 ? "" : " (with its part\(family.count == 2 ? "" : "s") \(family.dropFirst().joined(separator: ", ")))"
    }

    /// The condition that keeps what one of the modules declares, and the values it takes.
    private func declared(by family: [String]) -> (String, [Any?]) {
        let marks = "(" + family.map { _ in "?" }.joined(separator: ", ") + ")"
        return ("(module IN \(marks) OR also IN \(marks))", family + family)
    }

    func answer(_ parts: [String], _ stale: String?) -> ToolAnswer {
        .text((parts + [stale].compactMap { $0 }).joined(separator: "\n\n"))
    }

    func limit(_ input: Input, default fallback: Int) throws -> Int {
        try input.whole("limit", default: fallback, from: 1, to: 200)
    }

    /// The entries of a list that one answer has room for, after those the caller has, and how to read on.
    private func part(_ rows: [[String: Any]], _ input: Input, _ prose: Prose) throws -> [String] {
        try part(rows, input) { render($0, prose) }
    }

    private func part(_ rows: [[String: Any]], _ input: Input, line: ([String: Any]) -> String) throws -> [String] {
        let most = try limit(input, default: 40), offset = try input.whole("offset", default: 0, from: 0, to: 1_000_000)
        guard offset == 0 || offset < rows.count else { throw Refusal("offset: this list has \(rows.count) entries") }
        let left = rows.count - offset - most
        return rows.dropFirst(offset).prefix(most).map(line) + (left > 0 ? ["… \(left) more: ask again with offset: \(offset + most)"] : [])
    }

    /// One way to read the name a caller typed. `family` is the module they named and its parts, and `asked`
    /// the module's name, once these are known not to declare it.
    private struct Spelling {
        var name: String
        var family: [String]?
        var address = false
        var asked: String?
    }

    /// The ways to read a name, in the order to try them: as typed, then as the index writes it. Swift
    /// writes `UIImage.Orientation`; a page of Apple's documentation has the module in front, may end a
    /// name with `-swift.struct` or `-4k623` to tell it from another, and is all in small letters.
    ///
    /// The module comes last as a hint only: `SwiftUI.View` is declared in SwiftUICore and `UIKit.NSRange`
    /// in Foundation, and to say that they do not exist would be false.
    private func spellings(_ typed: String, _ module: String?, _ database: Database, _ stale: String?) throws -> [Spelling] {
        let named = try module.map { try family($0, database, stale) }
        var plain = typed, address = false
        if let start = plain.range(of: "documentation/") {
            address = true
            plain = String(plain[start.upperBound...].prefix { $0 != "?" && $0 != "#" })
            plain = plain.removingPercentEncoding ?? plain
        }
        plain = plain.split(separator: "/", omittingEmptySubsequences: false).map {
            $0.replacingOccurrences(of: "-swift\\.[a-z.]+$", with: "", options: .regularExpression)
                .replacingOccurrences(of: "(?<=[\\w)])-[0-9a-z]{1,5}$", with: "", options: .regularExpression)
        }.joined(separator: "/")
        // A dot after a name joins it to the next one. The dots of an operator, `...` and `..<`, are its own.
        let labels = plain.firstIndex(of: "(") ?? plain.endIndex
        plain = plain[..<labels].replacingOccurrences(of: "(?<=\\w)\\.", with: "/", options: .regularExpression) + plain[labels...]

        address = address && plain == plain.lowercased()
        var all = [Spelling(name: typed, family: named)]
        if plain != typed { all.append(Spelling(name: plain, family: named, address: address)) }
        var elsewhere = named.map { family in all.map { Spelling(name: $0.name, family: nil, address: $0.address, asked: family[0]) } } ?? []
        let words = plain.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        if words.count == 2, !words[1].isEmpty,
           let inFront = try? family(words[0], database, stale) {
            let family = named ?? inFront
            all.append(Spelling(name: words[1], family: family, address: address))
            elsewhere.append(Spelling(name: words[1], family: nil, address: address, asked: family[0]))
        }
        return all + elsewhere
    }

    /// A name without the slash a caller may leave at either end. The one in `Int./` is an operator.
    private func trimmed(_ name: String) -> String {
        var name = name.trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("/") { name.removeFirst() }
        if name.hasSuffix("/"), let before = name.dropLast().last, before.isLetter || before.isNumber || before == ")" { name.removeLast() }
        return name
    }

    // MARK: show-api

    /// The declarations of one name: in its own case before any case, and without its argument labels when it has none.
    private func declarations(_ database: Database, _ spelled: Spelling) throws -> ([[String: Any]], note: String?) {
        let name = spelled.name, within = spelled.family.map(declared(by:))
        func rows(_ condition: String, _ values: [Any?]) throws -> [[String: Any]] {
            try database.rows("SELECT * FROM symbols WHERE \(condition)" + (within.map { " AND " + $0.0 } ?? "")
                + " ORDER BY path, module, decl LIMIT 200", values + (within?.1 ?? []))
        }
        func elsewhere(_ found: [[String: Any]]) throws -> String? {
            guard let asked = spelled.asked, !found.isEmpty else { return nil }
            let homes = Set(found.compactMap { $0["module"] as? String }).sorted()
            return "\(asked) does not declare this itself; \(homes.joined(separator: " and ")) \(homes.count == 1 ? "does" : "do"):"
        }
        // An address of the web is all in small letters, so `group` there is no more the C struct than SwiftUI's Group.
        var found = spelled.address ? [] : try rows("path = ?", [name])
        if found.isEmpty {
            // `sequence` is the function sequence(first:next:) and, in small letters, the protocol Sequence: both are
            // given, the type among the first. An address is all in small letters, and names a function by its labels.
            let anyCase = try rows("path = ? COLLATE NOCASE", [name])
            let calls = spelled.address && !anyCase.isEmpty ? [] : try rows("path > ? AND path < ?", [name + "(", name + ")"])
            found = Array(calls.prefix(3)) + anyCase + calls.dropFirst(3)
        }
        if found.isEmpty { found = try rows("path LIKE ? ESCAPE '\\' COLLATE NOCASE", [like(name) + "(%"]) }
        if found.isEmpty, let shape = name.firstMatch(of: /^(.*\/)([-_=&*+!~.]*_[-_=&*+!~.]*)(\(.*)$/) {
            // An address has `_` where an operator has a character an address cannot: `_=(_:_:)` is /=, <=, %= and so on.
            let start = String(shape.1), sign = String(shape.2)
            found = try rows("kind = 'func.op' AND path LIKE ? ESCAPE '\\'",
                             [like(start) + sign.map { $0 == "_" ? "_" : like(String($0)) }.joined() + like(String(shape.3))])
                .filter { row in zip(sign, (row["path"] as? String ?? "").dropFirst(start.count)).allSatisfy { $0 != "_" || !"-=&*+!~.".contains($1) } }
        }
        guard found.isEmpty, let slash = name.lastIndex(of: "/") else { return (found, try elsewhere(found)) }
        // A member a protocol's extension gives the type: stored once, where it is declared.
        let owner = String(name[..<slash]), member = String(name[name.index(after: slash)...])
        found = try database.rows(
            "SELECT DISTINCT s.* FROM inherited i JOIN symbols s ON s.usr = i.usr WHERE i.owner = ? COLLATE NOCASE "
                + "AND (s.name = ? COLLATE NOCASE OR s.name LIKE ? ESCAPE '\\')" + (spelled.family.map { " AND i.module IN (" + $0.map { _ in "?" }.joined(separator: ", ") + ")" } ?? "")
                + " ORDER BY s.path, s.decl LIMIT 200",
            [owner, member, like(member) + "(%"] + (spelled.family ?? []))
        return (found, found.isEmpty ? nil : "\(owner) has this through a protocol it conforms to; it is declared here:")
    }

    public func show(_ input: Input) throws -> ToolAnswer { try show(input, asPage: false) }

    /// In short what the SDK says of a name in a question: a type or `Type.member`, or else the members of that name when
    /// they are few and of one framework: `iPhone` is a case of several types, and a question that says it means none of them.
    /// Nil for a name the SDK does not have. That the index is of an earlier SDK is for the caller to say, once.
    func named(_ name: String, frameworks: [String], prose most: Int) -> String? {
        guard let (database, stale) = try? index() else { return nil }
        for framework in frameworks.map(Optional.some) + [nil] {
            if case .text(let text)? = try? show(Input(["api": name, "limit": 2].merging(framework.map { ["framework": $0] } ?? [:]) { $1 }), asPage: false, prose: .upTo(most)) {
                return stale.map { text.replacing("\n\n\($0)", with: "") } ?? text
            }
        }
        guard !name.contains("/"), !name.contains(".") else { return nil }
        let modules = frameworks.flatMap { (try? family($0, database, stale)) ?? [] }
        guard frameworks.isEmpty || !modules.isEmpty,
              let near = try? database.rows("SELECT DISTINCT * FROM symbols WHERE (name = ? OR name LIKE ? ESCAPE '\\')"
                  + (modules.isEmpty ? "" : " AND module IN (" + modules.map { _ in "?" }.joined(separator: ", ") + ")") + " ORDER BY path LIMIT 5", [name, like(name) + "(%"] + modules),
              (1...4).contains(near.count), Set(near.map { $0["module"] as? String }).count == 1 else { return nil }
        return near.map { render($0, .upTo(most)) }.joined(separator: "\n\n")
    }

    /// Why the SDK cannot be asked, or that the index is of an earlier one. Nil when all is well.
    func caveat() -> String? {
        do { return try index().stale } catch { return "The SDK was not asked: \(error)" }
    }

    func has(framework: String) -> Bool { (try? index()).map { (try? family(framework, $0.0, nil)) != nil } ?? false }

    /// `asPage` is for an address that a guide was asked for by: then only the framework it names counts.
    func show(_ input: Input, asPage: Bool, prose: Prose? = nil) throws -> ToolAnswer {
        guard let name = input.string("api").map(trimmed), !name.isEmpty else {
            throw Refusal("api: a type or a member, as Type or Type/member: List, View/listRowSpacing(_:)")
        }
        let brief = try input.flag("brief", says: "true for the first paragraph of the comment only") ?? false
        let most = try limit(input, default: 6)
        let (database, stale) = try index()
        let module = input.string("framework")
        let spelled = try spellings(name, module, database, stale).filter { !asPage || ($0.family != nil && $0.asked == nil) }
        var found: [[String: Any]] = [], note: String?
        for way in spelled where found.isEmpty { (found, note) = try declarations(database, way) }
        guard !found.isEmpty else {
            // The nearest names: of the same type when one was named, since a like-named member elsewhere is no help.
            let parts = (spelled.last?.name ?? name).split(separator: "/").map(String.init)
            let owner = parts.count > 1 ? parts.dropLast().joined(separator: "/") : nil
            let near = try search(database, words: parts.last ?? name, family: nil, kind: nil, limit: 200, namesOnly: true)
                .filter { owner == nil || ($0["parent"] as? String)?.lowercased() == owner?.lowercased() }.prefix(5)
            throw Refusal("the iOS SDK index has no \(jsonText(name))" + (module.map { " in \($0)" } ?? "")
                + ". It is not a public declaration of this SDK under that name."
                + (near.isEmpty ? "" : "\nNearest by name:\n" + near.map { "  \($0["path"] as? String ?? "")  (\($0["module"] as? String ?? ""))" }.joined(separator: "\n"))
                + (stale.map { "\n\($0)" } ?? ""))
        }
        var parts = try found.prefix(most).map { try record(database, $0, prose ?? (brief ? .first : .whole), note: note) }
        if found.count > most { parts.append("… \(found.count - most) more of this name (" + (asPage ? "`show-api` with this address lists them)" : "raise limit, or name the framework)")) }
        return answer(parts, stale)
    }

    /// A declaration as `show-api` prints it: a type with the count of its members and the call that lists them.
    private func record(_ database: Database, _ row: [String: Any], _ prose: Prose, note: String? = nil) throws -> String {
        let text = render(row, prose, note: note)
        guard typeKinds.contains(row["kind"] as? String ?? ""), let path = row["path"] as? String else { return text }
        let module = (row["extends"] ?? row["module"]) as? String ?? ""
        let shared = try homes(database, of: path).count > 1
        let (own, inherited) = try memberCounts(database, path, shared ? module : nil)
        return text + "\n# \(own) own members" + (inherited > 0 ? ", \(inherited) through protocols" : "")
            + ": ios-docs list-members \(shared ? module + "." : "")\(path)"
    }

    // MARK: list-members

    /// The modules whose types have this path, one inside another module's type counted as that module's.
    /// MusicKit and NowPlaying each have an `Artwork`.
    private func homes(_ database: Database, of path: String) throws -> [String] {
        try database.rows("SELECT DISTINCT coalesce(extends, module) AS home FROM symbols WHERE path = ? AND kind IN \(kindsOfType) ORDER BY home", [path])
            .compactMap { $0["home"] as? String }
    }

    /// What picks a type's members: every one of its path, or with `module` those of that module's type,
    /// which are what the module declares and what others add to it.
    private func memberFilter(_ path: String, _ module: String?) -> (String, String, [Any?], [Any?]) {
        guard let module else { return ("parent = ?", "i.owner = ?", [path], [path]) }
        return ("parent = ? AND (extends = ? OR (extends IS NULL AND module = ?))", "i.owner = ? AND i.module = ?", [path, module, module], [path, module])
    }

    private func memberCounts(_ database: Database, _ path: String, _ module: String?) throws -> (own: Int, given: Int) {
        let (own, given, ownValues, givenValues) = memberFilter(path, module)
        return (try database.rows("SELECT count(*) AS n FROM symbols WHERE \(own)", ownValues)[0]["n"] as? Int ?? 0,
                try database.rows("SELECT count(DISTINCT s.id) AS n FROM inherited i JOIN symbols s ON s.usr = i.usr WHERE \(given)", givenValues)[0]["n"] as? Int ?? 0)
    }

    public func members(_ input: Input) throws -> ToolAnswer {
        guard let typed = input.string("type").map(trimmed), !typed.isEmpty else {
            throw Refusal("type: a type's name, as show-api prints it: Gauge, XCUIDevice")
        }
        let inherited = try input.flag("includeInherited", says: "true to list what protocols give the type too") ?? false
        let (database, stale) = try index()
        var type: (path: String, home: String?)?
        for way in try spellings(typed, nil, database, stale) where type == nil {
            let within = way.family.map(declared(by:))
            let row = try database.rows("SELECT path, coalesce(extends, module) AS home FROM symbols WHERE path = ? COLLATE NOCASE"
                + (within.map { " AND " + $0.0 } ?? "") + " ORDER BY kind IN \(kindsOfType) DESC, path = ? DESC, module LIMIT 1",
                [way.name] + (within?.1 ?? []) + [way.name]).first
            type = (row?["path"] as? String).map { ($0, way.family == nil ? nil : row?["home"] as? String) }
        }
        guard let path = type?.path else {
            throw Refusal("the iOS SDK index has no type \(jsonText(typed)): find it with search-apis" + (stale.map { "\n\($0)" } ?? ""))
        }
        // Two types of one name are two answers: with no module named, which one is meant is the caller's to say.
        let homes = try homes(database, of: path)
        let module = homes.count > 1 ? type?.home.flatMap { homes.contains($0) ? $0 : nil } : nil
        if homes.count > 1, module == nil {
            let types = try database.rows("SELECT * FROM symbols WHERE path = ? AND kind IN \(kindsOfType) AND extends IS NULL ORDER BY module", [path])
            return answer(["\(types.count) types are named \(path), each in a framework of its own. Ask for the one you mean:"]
                + (try types.map { try record(database, $0, .first) }), stale)
        }
        let filter = memberFilter(path, module)
        let own = try database.rows("SELECT * FROM symbols WHERE \(filter.0) ORDER BY name, decl", filter.2)
        let given = try database.rows(
            "SELECT DISTINCT s.* FROM inherited i JOIN symbols s ON s.usr = i.usr WHERE \(filter.1) ORDER BY s.name, s.decl", filter.3)
        var parts = ["# \(path)\(module.map { " (\($0))" } ?? ""): \(own.count) own members, \(given.count) through protocols"
            + (given.isEmpty || inherited ? "" : " (`includeInherited` lists those)")]
        let listed = inherited ? own + given : own
        parts += try part(listed, input, .first)
        return answer(parts, stale)
    }

    // MARK: search-apis

    private func search(_ database: Database, words: String, family: [String]?, kind: String?, limit: Int,
                        namesOnly: Bool = false) throws -> [[String: Any]] {
        let terms = searchTerms(words).split(separator: " ")
        guard !terms.isEmpty else { return [] }
        var filter = "", values: [Any?] = []
        if let family {
            let within = declared(by: family)
            filter += " AND " + within.0
            values += within.1
        }
        if let kind { filter += " AND s.kind = ?"; values.append(kind) }
        // A name typed as it is spelled comes first; then every word; then, if that finds nothing, any word.
        let name = words.trimmingCharacters(in: .whitespaces)
        var found = try database.rows(
            "SELECT s.* FROM symbols s WHERE (s.name = ? COLLATE NOCASE OR s.name LIKE ? ESCAPE '\\')\(filter) ORDER BY length(s.path), s.path LIMIT ?",
            [name, like(name) + "(%"] + values + [limit])
        for joiner in [" ", " OR "] where found.count < limit {
            // For the nearest names of a miss, only names count: a comment that holds the word is no near name.
            let match = (namesOnly ? "{name terms} : " : "") + "(" + terms.map { "\"\($0)\"*" }.joined(separator: joiner) + ")"
            let more = try database.rows(
                "SELECT s.* FROM words JOIN symbols s ON s.id = words.rowid WHERE words MATCH ?\(filter) "
                    + "ORDER BY bm25(words, 10.0, 6.0, 3.0, 1.0, 0.5) LIMIT ?", [match] + values + [limit])
            let have = Set(found.compactMap { $0["id"] as? Int })
            found += more.filter { !have.contains($0["id"] as? Int ?? -1) }
            if !more.isEmpty { break }
        }
        return Array(found.prefix(limit))
    }

    public func search(_ input: Input) throws -> ToolAnswer {
        guard let words = input.string("words"), !searchTerms(words).isEmpty else {
            throw Refusal("words: a name or a few words: listRowSpacing, or: gauge current value label")
        }
        let most = try limit(input, default: 10)
        let (database, stale) = try index()
        let family = try input.string("framework").map { try family($0, database, stale) }
        let found = try search(database, words: words, family: family, kind: input.string("kind"), limit: most)
        guard !found.isEmpty else {
            throw Refusal("no declaration of the iOS SDK matches \(jsonText(words)). Rephrase once in Apple's own terms; "
                + "then it is a question for the documentation, not for the SDK." + (stale.map { "\n\($0)" } ?? ""))
        }
        return answer(found.map { render($0, .first) }, stale)
    }

    // MARK: list-new-apis, list-deprecated-apis, search-frameworks, status

    public func new(_ input: Input) throws -> ToolAnswer {
        let (database, stale) = try index()
        let own = try database.rows("SELECT value FROM meta WHERE key = 'sdk_version'").first?["value"] as? String ?? ""
        let release = input.has("ios") ? try input.matching("ios", "[0-9]{1,2}(\\.[0-9]{1,2}){0,2}", says: "an iOS release: 27, or 27.2") : String(own.prefix { $0 != "." })
        let added = "(ios = ? OR ios LIKE ?)", values: [Any?] = [release, release + ".%"]
        guard let module = input.string("framework") else {
            let rows = try database.rows("SELECT module, count(*) AS n FROM symbols WHERE \(added) GROUP BY module ORDER BY n DESC, module", values)
            guard !rows.isEmpty else { throw Refusal("the index holds no declaration that iOS \(release) added" + (stale.map { "\n\($0)" } ?? "")) }
            return answer(["# iOS \(release) added declarations in \(rows.count) modules (with `framework`: that one's declarations)\n"
                + (try part(rows, input) { "\($0["module"] as? String ?? "?")  \($0["n"] as? Int ?? 0)" }).joined(separator: "\n")], stale)
        }
        let family = try family(module, database, stale)
        let rows = try database.rows("SELECT * FROM symbols WHERE \(declared(by: family).0) AND \(added) ORDER BY path, decl", declared(by: family).1 + values)
        guard !rows.isEmpty else {
            throw Refusal("the index holds nothing that iOS \(release) added to \(family[0])\(withParts(family))" + (stale.map { "\n\($0)" } ?? ""))
        }
        return answer(["# iOS \(release) added \(rows.count) declarations to \(family[0])\(withParts(family))"] + (try part(rows, input, .none)), stale)
    }

    public func deprecated(_ input: Input) throws -> ToolAnswer {
        guard let module = input.string("framework"), !module.isEmpty else { throw Refusal("framework: its name, as search-frameworks lists it: UIKit") }
        let (database, stale) = try index()
        let family = try family(module, database, stale)
        let rows = try database.rows("SELECT * FROM symbols WHERE \(declared(by: family).0) AND deprecated = 1 ORDER BY path, decl", declared(by: family).1)
        guard !rows.isEmpty else {
            throw Refusal("the index holds nothing deprecated in \(family[0])\(withParts(family))" + (stale.map { "\n\($0)" } ?? ""))
        }
        return answer(["# \(family[0])\(withParts(family)) deprecates \(rows.count) declarations"] + (try part(rows, input, .none)), stale)
    }

    public func modules(_ input: Input) throws -> ToolAnswer {
        let (database, stale) = try index()
        let holding = input.string("words") ?? ""
        let words = holding.lowercased().split(whereSeparator: \.isWhitespace)
        // The list of every module has names alone: with what each is for it is eight times as long.
        let subjects = words.isEmpty ? [:] : guides.subjects()
        let rows = try database.rows("SELECT * FROM modules ORDER BY name")
        let names = Set(rows.compactMap { ($0["name"] as? String)?.lowercased() })
        func holds(_ texts: String?...) -> Bool {
            let text = texts.compactMap { $0 }.joined(separator: " ").lowercased()
            return words.allSatisfy { text.contains($0) }
        }
        var modules: [String] = [], others: [String] = []
        // By name and description; when none holds the words, by the overview Apple gives each.
        for whole in [false, true] where modules.isEmpty && others.isEmpty {
            modules = rows.compactMap { row -> String? in
                let name = row["name"] as? String ?? "?", status = row["status"] as? String ?? "?", subject = subjects[name.lowercased()]
                guard holds(name, subject?.title, whole ? subject?.overview : subject?.about) else { return nil }
                return "\(name)  " + (status == "ok" ? "\(row["declarations"] as? Int ?? 0) declarations" : "\(status): \(row["reason"] as? String ?? "")")
                    + (subject.map { $0.about.isEmpty ? "" : "  \($0.about)" } ?? "")
            }
            others = subjects.filter { !names.contains($0.key) && holds($0.value.address, $0.value.title, whole ? $0.value.overview : $0.value.about) }
                .values.sorted { $0.address < $1.address }.map { "\($0.address)  \($0.about)" }
        }
        let namesOnly = !words.isEmpty && subjects.isEmpty
            ? ["note: only names were searched: Apple's documentation, which says what each is for, cannot be read on this Mac."] : []
        guard !modules.isEmpty || !others.isEmpty else {
            throw Refusal((["no framework's name or description holds \(jsonText(holding)): try fewer words, or `search-guides`"] + namesOnly)
                .joined(separator: "\n"))
        }
        return answer((modules.isEmpty ? [] : [modules.joined(separator: "\n")])
            + (others.isEmpty ? [] : ["Documented by Apple, and not in this index:\n" + others.joined(separator: "\n")]) + namesOnly, stale)
    }

    public func status() throws -> ToolAnswer {
        let installed = installedSDKBuild(run: run)
        let built = home.builds()
        var lines = ["installed iOS SDK: \(installed ?? "none: no Xcode is selected")"]
        guard let build = installed.flatMap({ built.contains($0) ? $0 : nil }) ?? built.first else {
            return .text((lines + ["index: none. Make it once, in a shell: ios-docs update-data (about half a minute)", guides.about()]).joined(separator: "\n"))
        }
        let database: Database
        do { database = try open(build) } catch { return .text((lines + ["index: \(error)", guides.about()]).joined(separator: "\n")) }
        let meta = Dictionary(uniqueKeysWithValues: try database.rows("SELECT key, value FROM meta").compactMap { row in
            (row["key"] as? String).flatMap { key in (row["value"] as? String).map { (key, $0) } }
        })
        let counts = try database.rows("SELECT status, count(*) AS n, sum(declarations) AS d FROM modules GROUP BY status")
        func count(_ status: String, _ column: String) -> Int { counts.first { $0["status"] as? String == status }?[column] as? Int ?? 0 }
        lines.append("index: SDK \(build), iOS \(meta["sdk_version"] ?? "?"), as \(meta["target"] ?? "?") sees it; built by ios-docs \(meta["suite"] ?? "?")")
        let held = try database.rows("SELECT count(*) AS n FROM symbols")[0]["n"] as? Int ?? 0
        lines.append("holds: \(held) declarations of \(count("ok", "n")) modules; \(count("skip", "n")) modules hold none; \(count("fail", "n")) failed")
        lines.append(build == installed ? "current: yes" : "current: no. `ios-docs update-data` brings it up to date")
        lines.append("file: \(home.file(for: build).path)")
        lines.append(guides.about())
        return .text(lines.joined(separator: "\n"))
    }
}

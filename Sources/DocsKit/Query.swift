import Foundation
import ToolKit

private let typeKinds: Set<String> = ["struct", "class", "enum", "protocol", "actor", "extension"]

/// How much of a declaration's documentation comment an answer carries.
private enum Prose { case whole, first, none }

private func like(_ text: String) -> String {
    text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
        .replacingOccurrences(of: "_", with: "\\_")
}

/// One declaration as an answer prints it: where and since when on the first line, then the
/// declaration, a deprecation, and its comment.
private func render(_ row: [String: Any], _ prose: Prose, note: String? = nil) -> String {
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
    if prose == .first {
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
public struct Docs {
    let run: Runner
    public let home: IndexHome

    public init(run: @escaping Runner, home: IndexHome = IndexHome()) {
        self.run = run
        self.home = home
    }

    /// The index to answer from, and a line to end the answer with when it is not the installed SDK's.
    private func index() throws -> (Database, stale: String?) {
        let installed = installedSDKBuild(run: run)
        let built = home.builds()
        if let installed, built.contains(installed) {
            return (try Database(path: home.file(for: installed).path, readOnly: true), nil)
        }
        guard let other = built.first else {
            throw Refusal("there is no index of the iOS SDK on this Mac yet. Build it once, in a shell: `ios-docs build` "
                + "(a few minutes; it needs Xcode). Until then, look the fact up in Xcode's DocumentationSearch.")
        }
        let why = installed.map { "the installed SDK is \($0)" } ?? "no Xcode is selected"
        return (try Database(path: home.file(for: other).path, readOnly: true),
                "note: this answer is from the index of SDK \(other), and \(why). `ios-docs build` brings it up to date.")
    }

    private func answer(_ parts: [String], _ stale: String?) -> ToolAnswer {
        .text((parts + [stale].compactMap { $0 }).joined(separator: "\n\n"))
    }

    private func limit(_ input: Input, default fallback: Int) throws -> Int {
        try input.whole("limit", default: fallback, from: 1, to: 200)
    }

    /// The names to try for one a caller typed: as typed, then as the index writes it. Swift writes
    /// `UIImage.Orientation`; a page of Apple's documentation has the module in front, and may end a
    /// name with `-swift.struct` or `-4k623` to tell it from another.
    private func spellings(_ name: String, _ module: String?, _ database: Database) throws -> [(name: String, module: String?)] {
        var plain = name
        if let address = plain.range(of: "documentation/") { plain = String(plain[address.upperBound...]) }
        plain = plain.split(separator: "/").map {
            $0.replacingOccurrences(of: "-swift\\.[a-z.]+$", with: "", options: .regularExpression)
                .replacingOccurrences(of: "(?<=[\\w)])-[0-9a-z]{4,5}$", with: "", options: .regularExpression)
        }.joined(separator: "/")
        let labels = plain.firstIndex(of: "(") ?? plain.endIndex
        plain = plain[..<labels].replacingOccurrences(of: ".", with: "/") + plain[labels...]
        var all = [(name: name, module: module)]
        if plain != name { all.append((plain, module)) }
        let parts = plain.split(separator: "/", maxSplits: 1).map(String.init)
        if parts.count == 2, let named = try database.rows("SELECT name FROM modules WHERE name = ? COLLATE NOCASE", [parts[0]]).first?["name"] as? String,
           module == nil || module == named {
            all.append((parts[1], named))
        }
        return all
    }

    // MARK: show

    /// The declarations of one name: in its own case before any case, and without its argument labels when it has none.
    private func declarations(_ database: Database, _ name: String, _ module: String?) throws -> ([[String: Any]], note: String?) {
        func rows(_ condition: String, _ values: [Any?]) throws -> [[String: Any]] {
            try database.rows("SELECT * FROM symbols WHERE \(condition)" + (module == nil ? "" : " AND module = ?")
                + " ORDER BY path, module, decl LIMIT 200", values + (module.map { [$0] } ?? []))
        }
        var found = try rows("path = ?", [name])
        if found.isEmpty { found = try rows("path > ? AND path < ?", [name + "(", name + ")"]) }
        if found.isEmpty { found = try rows("path = ? COLLATE NOCASE", [name]) }
        if found.isEmpty { found = try rows("path LIKE ? ESCAPE '\\' COLLATE NOCASE", [like(name) + "(%"]) }
        guard found.isEmpty, let slash = name.lastIndex(of: "/") else { return (found, nil) }
        // A member a protocol's extension gives the type: stored once, where it is declared.
        let owner = String(name[..<slash]), member = String(name[name.index(after: slash)...])
        found = try database.rows(
            "SELECT s.* FROM inherited i JOIN symbols s ON s.usr = i.usr WHERE i.owner = ? COLLATE NOCASE "
                + "AND (s.name = ? COLLATE NOCASE OR s.name LIKE ? ESCAPE '\\') ORDER BY s.path, s.decl LIMIT 200",
            [owner, member, like(member) + "(%"])
        return (found, found.isEmpty ? nil : "\(owner) has this through a protocol it conforms to; it is declared here:")
    }

    public func show(_ input: Input) throws -> ToolAnswer {
        guard let name = input.string("name")?.trimmingCharacters(in: CharacterSet(charactersIn: " /")), !name.isEmpty else {
            throw Refusal("name: a type or a member, as Type or Type/member: List, View/listRowSpacing(_:)")
        }
        let brief = try input.flag("brief", says: "true for the first paragraph of the comment only") ?? false
        let most = try limit(input, default: 6)
        let (database, stale) = try index()
        let module = input.string("module")
        let spelled = try spellings(name, module, database)
        var found: [[String: Any]] = [], note: String?
        for (name, module) in spelled where found.isEmpty {
            (found, note) = try declarations(database, name, module)
        }
        guard !found.isEmpty else {
            // The nearest names: of the same type when one was named, since a like-named member elsewhere is no help.
            let parts = (spelled.last?.name ?? name).split(separator: "/").map(String.init)
            let owner = parts.count > 1 ? parts.dropLast().joined(separator: "/") : nil
            let near = try search(database, words: parts.last ?? name, module: nil, kind: nil, limit: 200, namesOnly: true)
                .filter { owner == nil || ($0["parent"] as? String)?.lowercased() == owner?.lowercased() }.prefix(5)
            throw Refusal("the iOS SDK index has no \(jsonText(name))" + (module.map { " in \($0)" } ?? "")
                + ". It is not a public declaration of this SDK under that name."
                + (near.isEmpty ? "" : "\nNearest by name:\n" + near.map { "  \($0["path"] as? String ?? "")  (\($0["module"] as? String ?? ""))" }.joined(separator: "\n"))
                + (stale.map { "\n\($0)" } ?? ""))
        }
        var parts = try found.prefix(most).map { row -> String in
            var text = render(row, brief ? .first : .whole, note: note)
            if typeKinds.contains(row["kind"] as? String ?? ""), let path = row["path"] as? String {
                let own = try database.rows("SELECT count(*) AS n FROM symbols WHERE parent = ?", [path])[0]["n"] as? Int ?? 0
                let inherited = try database.rows("SELECT count(*) AS n FROM inherited WHERE owner = ?", [path])[0]["n"] as? Int ?? 0
                text += "\n# \(own) own members" + (inherited > 0 ? ", \(inherited) through protocols" : "") + ": ios-docs members \(path)"
            }
            return text
        }
        if found.count > most { parts.append("… \(found.count - most) more of this name (raise limit, or narrow with module)") }
        return answer(parts, stale)
    }

    // MARK: members

    public func members(_ input: Input) throws -> ToolAnswer {
        guard let type = input.string("type")?.trimmingCharacters(in: CharacterSet(charactersIn: " /")), !type.isEmpty else {
            throw Refusal("type: a type's name, as show prints it: Gauge, XCUIDevice")
        }
        let inherited = try input.flag("inherited", says: "true to list what protocols give the type too") ?? false
        let most = try limit(input, default: 40)
        let (database, stale) = try index()
        var named: String?
        for (name, module) in try spellings(type, nil, database) where named == nil {
            named = try database.rows("SELECT path FROM symbols WHERE path = ? COLLATE NOCASE" + (module == nil ? "" : " AND module = ?")
                + " ORDER BY path = ? DESC LIMIT 1", [name] + (module.map { [$0] } ?? []) + [name]).first?["path"] as? String
        }
        guard let path = named else {
            throw Refusal("the iOS SDK index has no type \(jsonText(type)): find it with search" + (stale.map { "\n\($0)" } ?? ""))
        }
        let own = try database.rows("SELECT * FROM symbols WHERE parent = ? ORDER BY name, decl", [path])
        let given = try database.rows(
            "SELECT s.* FROM inherited i JOIN symbols s ON s.usr = i.usr WHERE i.owner = ? ORDER BY s.name, s.decl", [path])
        var parts = ["# \(path): \(own.count) own members, \(given.count) through protocols"
            + (given.isEmpty || inherited ? "" : " (inherited: true lists those)")]
        let listed = inherited ? own + given : own
        parts += listed.prefix(most).map { render($0, .first) }
        if listed.count > most { parts.append("… \(listed.count - most) more (raise limit; show reads one in full)") }
        return answer(parts, stale)
    }

    // MARK: search

    private func search(_ database: Database, words: String, module: String?, kind: String?, limit: Int,
                        namesOnly: Bool = false) throws -> [[String: Any]] {
        let terms = searchTerms(words).split(separator: " ")
        guard !terms.isEmpty else { return [] }
        var filter = "", values: [Any?] = []
        if let module { filter += " AND s.module = ?"; values.append(module) }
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
        let found = try search(database, words: words, module: input.string("module"), kind: input.string("kind"), limit: most)
        guard !found.isEmpty else {
            throw Refusal("no declaration of the iOS SDK matches \(jsonText(words)). Rephrase once in Apple's own terms; "
                + "then it is a question for the documentation, not for the SDK." + (stale.map { "\n\($0)" } ?? ""))
        }
        return answer(found.map { render($0, .first) }, stale)
    }

    // MARK: new, deprecated, modules, status

    public func new(_ input: Input) throws -> ToolAnswer {
        let release = try input.matching("release", "[0-9]{1,2}(\\.[0-9]{1,2}){0,2}", says: "an iOS release: 27, or 27.2")
        let most = try limit(input, default: 40)
        let (database, stale) = try index()
        let added = "(ios = ? OR ios LIKE ?)", values: [Any?] = [release, release + ".%"]
        guard let module = input.string("module") else {
            let rows = try database.rows("SELECT module, count(*) AS n FROM symbols WHERE \(added) GROUP BY module ORDER BY n DESC, module", values)
            guard !rows.isEmpty else { throw Refusal("the index holds no declaration that iOS \(release) added" + (stale.map { "\n\($0)" } ?? "")) }
            return answer(["# iOS \(release) added declarations in \(rows.count) modules (module: reads one)\n"
                + rows.prefix(most).map { "\($0["module"] as? String ?? "?")  \($0["n"] as? Int ?? 0)" }.joined(separator: "\n")], stale)
        }
        let rows = try database.rows("SELECT * FROM symbols WHERE module = ? AND \(added) ORDER BY path, decl", [module] + values)
        guard !rows.isEmpty else {
            throw Refusal("the index holds nothing that iOS \(release) added to \(module) (modules lists the names)" + (stale.map { "\n\($0)" } ?? ""))
        }
        var parts = ["# iOS \(release) added \(rows.count) declarations to \(module)"] + rows.prefix(most).map { render($0, .none) }
        if rows.count > most { parts.append("… \(rows.count - most) more (raise limit)") }
        return answer(parts, stale)
    }

    public func deprecated(_ input: Input) throws -> ToolAnswer {
        guard let module = input.string("module"), !module.isEmpty else { throw Refusal("module: a module's name, as modules lists it: UIKit") }
        let most = try limit(input, default: 40)
        let (database, stale) = try index()
        let rows = try database.rows("SELECT * FROM symbols WHERE module = ? AND deprecated = 1 ORDER BY path, decl", [module])
        guard !rows.isEmpty else {
            throw Refusal("the index holds nothing deprecated in \(module) (modules lists the names)" + (stale.map { "\n\($0)" } ?? ""))
        }
        var parts = ["# \(module) deprecates \(rows.count) declarations"] + rows.prefix(most).map { render($0, .none) }
        if rows.count > most { parts.append("… \(rows.count - most) more (raise limit)") }
        return answer(parts, stale)
    }

    public func modules(_ input: Input) throws -> ToolAnswer {
        let (database, stale) = try index()
        let holding = input.string("holding") ?? ""
        let rows = try database.rows("SELECT * FROM modules WHERE name LIKE ? ESCAPE '\\' ORDER BY name", ["%" + like(holding) + "%"])
        guard !rows.isEmpty else { throw Refusal("no module's name holds \(jsonText(holding))") }
        return answer([rows.map { row in
            let status = row["status"] as? String ?? "?"
            return "\(row["name"] as? String ?? "?")  " + (status == "ok" ? "\(row["declarations"] as? Int ?? 0) declarations"
                : "\(status): \(row["reason"] as? String ?? "")")
        }.joined(separator: "\n")], stale)
    }

    public func status() throws -> ToolAnswer {
        let installed = installedSDKBuild(run: run)
        let built = home.builds()
        var lines = ["installed iOS SDK: \(installed ?? "none: no Xcode is selected")"]
        guard let build = installed.flatMap({ built.contains($0) ? $0 : nil }) ?? built.first else {
            return .text((lines + ["index: none. Build it once, in a shell: ios-docs build (a few minutes)"]).joined(separator: "\n"))
        }
        let database = try Database(path: home.file(for: build).path, readOnly: true)
        let meta = Dictionary(uniqueKeysWithValues: try database.rows("SELECT key, value FROM meta").compactMap { row in
            (row["key"] as? String).flatMap { key in (row["value"] as? String).map { (key, $0) } }
        })
        let counts = try database.rows("SELECT status, count(*) AS n, sum(declarations) AS d FROM modules GROUP BY status")
        func count(_ status: String, _ column: String) -> Int { counts.first { $0["status"] as? String == status }?[column] as? Int ?? 0 }
        lines.append("index: SDK \(build), iOS \(meta["sdk_version"] ?? "?"), as \(meta["target"] ?? "?") sees it; built by ios-docs \(meta["suite"] ?? "?")")
        lines.append("holds: \(count("ok", "d")) declarations of \(count("ok", "n")) modules; \(count("skip", "n")) modules hold none; \(count("fail", "n")) failed")
        lines.append(build == installed ? "current: yes" : "current: no. `ios-docs build` brings it up to date")
        lines.append("file: \(home.file(for: build).path)")
        return .text(lines.joined(separator: "\n"))
    }
}

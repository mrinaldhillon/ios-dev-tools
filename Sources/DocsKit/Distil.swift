import Foundation

/// One public declaration of the iOS SDK.
struct Declaration: Sendable {
    var path: String
    var kind: String
    var module: String
    var extends: String?
    var decl: String
    var usr: String
    var ios: String?
    var deprecated = false
    var since: String?
    var obsoleted: String?
    var message: String?
    var renamed: String?
    var doc: String?

    var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    var parent: String? { path.contains("/") ? path.split(separator: "/").dropLast().joined(separator: "/") : nil }
}

/// What one module's symbol graphs hold, with what does not belong in an index taken out.
struct Distilled: Sendable {
    var declarations: [Declaration] = []
    /// A type, and the members a protocol's extension gives it, each by the member's own identifier.
    var inherited: [Owner: Set<String>] = [:]
}

/// A type by its path and the module it is declared in: two frameworks may each have an `Artwork`.
struct Owner: Hashable, Sendable {
    var path: String
    var module: String
}

/// The words of a name as a search would type them: `listRowSpacing(_:)` gives `list row spacing`.
func searchTerms(_ text: String) -> String {
    var words: [String] = []
    var word = ""
    var previous: Character?
    for character in text {
        guard character.isLetter || character.isNumber else {
            if !word.isEmpty { words.append(word); word = "" }
            previous = nil
            continue
        }
        // A capital after a small letter begins a word, and so does the last capital of a run before a small one.
        if let last = previous, character.isUppercase, last.isLowercase || last.isNumber, !word.isEmpty {
            words.append(word); word = ""
        }
        word.append(character)
        previous = character
    }
    if !word.isEmpty { words.append(word) }
    return words.map { $0.lowercased() }.joined(separator: " ")
}

private func version(_ value: Any?) -> String? {
    guard let parts = value as? [String: Any] else { return nil }
    let numbers = ["major", "minor", "patch"].compactMap { parts[$0] as? Int }
    return numbers.isEmpty ? nil : numbers.map(String.init).joined(separator: ".")
}

func versionOrder(_ version: String?) -> [Int] {
    version?.split(separator: ".").map { Int($0) ?? -1 } ?? [-1]
}

/// Reads the symbol graphs `swift symbolgraph-extract` wrote for one module.
///
/// Three things are taken out. A symbol marked unavailable on iOS is dropped. The same declaration
/// under two availability stamps is kept once, with the newer. And a member a protocol's extension
/// gives to every conforming type is not stored once for each type: the SDK's SwiftUI graph holds
/// about 80,000 such copies of 4,000 members. Each is stored once, where it is declared, and the
/// type only points at it.
func distil(graphs: [URL], module: String) throws -> Distilled {
    var out = Distilled()
    var seen: [String: Int] = [:]
    for graph in graphs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
        guard let data = try JSONSerialization.jsonObject(with: Data(contentsOf: graph)) as? [String: Any] else { continue }
        // `SwiftUI@SwiftUICore.symbols.json` holds what SwiftUI declares on SwiftUICore's types.
        let stem = graph.lastPathComponent.replacingOccurrences(of: ".symbols.json", with: "")
        let extends = stem.split(separator: "@", maxSplits: 1).dropFirst().first.map(String.init)

        for symbol in data["symbols"] as? [[String: Any]] ?? [] {
            guard let usr = (symbol["identifier"] as? [String: Any])?["precise"] as? String,
                  let components = symbol["pathComponents"] as? [String], !components.isEmpty
            else { continue }
            if let marker = usr.range(of: "::SYNTHESIZED::") {
                let owner = components.dropLast().joined(separator: "/")
                if !owner.isEmpty { out.inherited[Owner(path: owner, module: extends ?? module), default: []].insert(String(usr[..<marker.lowerBound])) }
                continue
            }
            var declaration = Declaration(
                path: components.joined(separator: "/"),
                kind: ((symbol["kind"] as? [String: Any])?["identifier"] as? String ?? "").replacingOccurrences(of: "swift.", with: ""),
                module: module, extends: extends,
                decl: (symbol["declarationFragments"] as? [[String: Any]] ?? [])
                    .compactMap { $0["spelling"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines),
                usr: usr)
            var unavailable = false
            for availability in symbol["availability"] as? [[String: Any]] ?? []
            where ["iOS", "iOSApplicationExtension"].contains(availability["domain"] as? String ?? "") {
                if availability["isUnconditionallyUnavailable"] as? Bool == true { unavailable = true }
                declaration.ios = declaration.ios ?? version(availability["introduced"])
                let since = version(availability["deprecated"]), obsoleted = version(availability["obsoleted"])
                if since != nil || obsoleted != nil || availability["isUnconditionallyDeprecated"] as? Bool == true {
                    declaration.deprecated = true
                    declaration.since = since
                    declaration.obsoleted = obsoleted
                    declaration.message = availability["message"] as? String
                    declaration.renamed = availability["renamed"] as? String
                }
            }
            if unavailable { continue }
            let lines = ((symbol["docComment"] as? [String: Any])?["lines"] as? [[String: Any]] ?? []).map { $0["text"] as? String ?? "" }
            let doc = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            declaration.doc = doc.isEmpty ? nil : doc

            let key = declaration.path + "\u{0}" + declaration.decl
            if let index = seen[key] {
                if versionOrder(declaration.ios).lexicographicallyPrecedes(versionOrder(out.declarations[index].ios)) == false,
                   versionOrder(declaration.ios) != versionOrder(out.declarations[index].ios) {
                    out.declarations[index] = declaration
                }
                continue
            }
            seen[key] = out.declarations.count
            out.declarations.append(declaration)
        }
    }
    out.declarations.sort { ($0.path, $0.usr) < ($1.path, $1.usr) }
    return out
}

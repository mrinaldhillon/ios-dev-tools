import Foundation

/// A tool's arguments from a command line: one JSON object, or a bare word for the tool's main
/// argument and `--name value` for the others. An argument that is a list takes several of
/// either. A flag is spelled as the argument is, or with dashes (`--keep-running` for `keepRunning`), and alone means true.
public func arguments(from words: [String], for tool: Tool) throws -> [String: Any] {
    if words.count == 1, words[0].hasPrefix("{") {
        guard let object = try? JSONSerialization.jsonObject(with: Data(words[0].utf8)) as? [String: Any] else {
            throw Refusal("the arguments are not a JSON object")
        }
        try tool.check(object)
        return object
    }
    let properties = tool.inputSchema["properties"] as? [String: Any] ?? [:]
    var found: [String: Any] = [:]
    var rest = words[...]
    func isList(_ name: String) -> Bool { (properties[name] as? [String: Any])?["type"] as? String == "array" }
    func add(_ word: String, to name: String) { found[name] = (found[name] as? [String] ?? []) + [word] }
    while let word = rest.popFirst() {
        guard word.hasPrefix("--"), word.count > 2 else {
            if let primary = tool.primary, isList(primary) { add(word, to: primary); continue }
            guard let primary = tool.primary, found[primary] == nil else {
                throw Refusal("\"\(word)\": \(tool.name) takes \(tool.primary.map { "one \($0)" } ?? "no bare word"); see \(tool.name) --help")
            }
            found[primary] = word
            continue
        }
        let parts = word.dropFirst(2).split(separator: "-")
        let name = ([String(parts[0])] + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }).joined()
        guard let property = properties[name] as? [String: Any] else {
            throw Refusal("\(word): \(tool.name) has no such argument. " + (properties.isEmpty ? "It takes none"
                : "It takes " + properties.keys.sorted().map(flag).joined(separator: ", ")))
        }
        switch property["type"] as? String {
        case "boolean":
            let value = rest.first.flatMap(Bool.init)
            if value != nil { rest.removeFirst() }
            found[name] = value ?? true
        case "integer", "number":
            guard let value = rest.popFirst(), let number = Double(value) else { throw Refusal("\(word) takes a number") }
            found[name] = number
        case "object":
            guard let value = rest.popFirst(), let object = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any] else {
                throw Refusal("\(word) takes a JSON object")
            }
            found[name] = object
        default:
            guard let value = rest.popFirst() else { throw Refusal("\(word) takes a value") }
            guard isList(name) || found[name] == nil else { throw Refusal("\(word): given twice, as \(jsonText(found[name] as? String ?? "")) and as \(jsonText(value))") }
            if isList(name) { add(value, to: name) } else { found[name] = value }
        }
    }
    return found
}

/// An argument as a shell spells it: `--keep-running` for `keepRunning`.
private func flag(_ name: String) -> String {
    "--" + name.map { $0.isUppercase ? "-" + $0.lowercased() : String($0) }.joined()
}

/// A tool's own help: what it does and what it takes, from its schema.
public func help(for tool: Tool, program: String) -> String {
    let properties = tool.inputSchema["properties"] as? [String: Any] ?? [:]
    let required = tool.inputSchema["required"] as? [String] ?? []
    let several = tool.primary.map { (properties[$0] as? [String: Any])?["type"] as? String == "array" } ?? false
    var lines = ["\(program) \(tool.name)\(tool.primary.map { " <\($0)>" } ?? "")\(several ? " ..." : "") [--argument value ...]", "", tool.description]
    if !properties.isEmpty { lines += ["", "Arguments:"] }
    for name in properties.keys.sorted(by: { (required.contains($0) ? 0 : 1, $0) < (required.contains($1) ? 0 : 1, $1) }) {
        let property = properties[name] as? [String: Any] ?? [:]
        var what = property["description"] as? String ?? ""
        if let values = property["enum"] as? [String] { what = (what.isEmpty ? "" : what + ": ") + values.joined(separator: ", ") }
        if what.isEmpty { what = property["type"] as? String ?? "" }
        lines.append("  \(flag(name))\(required.contains(name) ? " (needed)" : "")  \(what)")
    }
    return lines.joined(separator: "\n")
}

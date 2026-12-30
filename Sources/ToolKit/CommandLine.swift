import Foundation

/// A tool's arguments from a command line: one JSON object, or a bare word for the tool's main
/// argument and `--name value` for the others. An argument that is a list takes several of
/// either. A flag is spelled as the argument is, or with dashes (`--keep-running` for `keepRunning`).
public func arguments(from words: [String], for tool: Tool) throws -> [String: Any] {
    if words.count == 1, words[0].hasPrefix("{") {
        guard let object = try? JSONSerialization.jsonObject(with: Data(words[0].utf8)) as? [String: Any] else {
            throw Refusal("the arguments are not a JSON object")
        }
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
            throw Refusal("\(word): \(tool.name) has no such argument; see \(tool.name) --help")
        }
        switch property["type"] as? String {
        case "boolean":
            found[name] = true
        case "integer", "number":
            guard let value = rest.popFirst(), let number = Double(value) else { throw Refusal("\(word) takes a number") }
            found[name] = number
        default:
            guard let value = rest.popFirst() else { throw Refusal("\(word) takes a value") }
            if isList(name) { add(value, to: name) } else { found[name] = value }
        }
    }
    return found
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
        lines.append("  --\(name)\(required.contains(name) ? " (needed)" : "")  \(what)")
    }
    return lines.joined(separator: "\n")
}

/// A further name of a tool, for the shell only, so that commands written down under it still answer. It may be two
/// words, `page search`. `before` goes in front of the main argument, `adding` are arguments the name stands for, and
/// with `oneText` the words up to the first flag are one text, as they were typed without quotes.
public struct OtherName {
    let name: String, tool: String, before: String, adding: [String: Any], oneText: Bool

    public init(_ name: String, for tool: String, before: String = "", adding: [String: Any] = [:], oneText: Bool = false) {
        self.name = name; self.tool = tool; self.before = before; self.adding = adding; self.oneText = oneText
    }

    /// The tool that the words of a command line name, the words after its name, and the arguments the name adds:
    /// the longest name that fits.
    public static func resolve(_ words: [String], _ names: [OtherName]) -> (tool: String, rest: [String], adding: [String: Any]) {
        for count in [2, 1] where words.count >= count {
            guard let other = names.first(where: { $0.name == words.prefix(count).joined(separator: " ") }) else { continue }
            var rest = Array(words.dropFirst(count))
            if !other.before.isEmpty, let first = rest.first, !first.hasPrefix("-"), !first.hasPrefix("{") { rest[0] = other.before + first }
            let text = rest.prefix { !$0.hasPrefix("--") }
            if other.oneText, text.count > 1 { rest = [text.joined(separator: " ")] + rest.dropFirst(text.count) }
            return (other.tool, rest, other.adding)
        }
        return (words.first ?? "", Array(words.dropFirst()), [:])
    }
}

/// Runs a program that offers `server`'s tools as commands and as an MCP server, and never returns.
/// `commands` are the program's own, beside the tools: each takes the words after its name.
/// Exit status: 0 done, 1 the tool refused or failed (the reason is on standard error), 2 wrong usage.
public func commandLine(
    program: String, about: String, notes: String = "", server: MCPServer,
    commands: [(name: String, about: String, run: ([String]) throws -> Void)] = [],
    otherNames: [OtherName] = []
) -> Never {
    func fail(_ message: String, status: Int32) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(status)
    }
    let words = Array(CommandLine.arguments.dropFirst())
    switch words.first {
    case nil, "--help", "-h", "help":
        var lines = ["\(program): \(about)", "", "usage:",
                     "  \(program) <tool> [<main argument>] [--argument value ...]   run one tool and print its answer",
                     "  \(program) <tool> '{\"argument\": \"value\"}'                    the same, with the arguments as JSON",
                     "  \(program) <tool> --help                                     what one tool takes",
                     "  \(program) mcp                                               serve the tools as an MCP server",
                     "  \(program) --version"]
        lines += commands.map { "  \(program) \($0.name)".padding(toLength: 64, withPad: " ", startingAt: 0) + $0.about }
        lines += ["", "tools:"] + server.tools.map {
            "  \($0.name.padding(toLength: 12, withPad: " ", startingAt: 0)) \($0.description.split(separator: ". ").first.map(String.init) ?? "")"
        }
        if !otherNames.isEmpty {
            lines += ["", "other names: " + otherNames.map { "\($0.name) for \($0.tool)" + ($0.before.isEmpty ? "" : " \($0.before)…") }.joined(separator: ", ")]
        }
        if !notes.isEmpty { lines += ["", notes] }
        lines += ["", "Exit status: 0 done, 1 the tool refused or failed (the reason is on standard error), 2 wrong usage."]
        print(lines.joined(separator: "\n"))
    case "--version":
        print(server.version)
    case "mcp":
        server.serve()
    case let name?:
        if let command = commands.first(where: { $0.name == name }) {
            do { try command.run(Array(words.dropFirst())) } catch { fail("\(program) \(name): \(error)", status: 1) }
            break
        }
        let (meant, given, adding) = OtherName.resolve(words, otherNames)
        guard let tool = server.tools.first(where: { $0.name == meant }) else {
            fail("\(program): no tool is named \"\(name)\". `\(program) --help` lists them.", status: 2)
        }
        if words.dropFirst().contains(where: { $0 == "--help" || $0 == "-h" }) {
            print(help(for: tool, program: program))
            break
        }
        let input: [String: Any]
        do { input = adding.merging(try arguments(from: given, for: tool)) { $1 } } catch { fail("\(program) \(name): \(error)", status: 2) }
        do {
            switch try tool.call(input) {
            case .text(let text):
                print(text)
            case .jpeg(let data):
                // A terminal cannot show a picture: it is kept in a file, and the file is named.
                let file = FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(program)-\(name)-\(UUID().uuidString.prefix(8)).jpg")
                try data.write(to: file)
                print(file.path)
            }
        } catch {
            fail("\(program) \(name): \(error)", status: 1)
        }
    }
    exit(0)
}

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

extension Tool {
    /// Refuses an argument that a closed schema does not name: ignored, it would change what is answered and say nothing.
    func check(_ arguments: [String: Any]) throws {
        guard inputSchema["additionalProperties"] as? Bool == false else { return }
        let known = (inputSchema["properties"] as? [String: Any] ?? [:]).keys.sorted()
        guard let unknown = arguments.keys.sorted().first(where: { !known.contains($0) }) else { return }
        throw Refusal("\(unknown): \(name) has no such argument. It takes " + (known.isEmpty ? "none" : known.joined(separator: ", ")))
    }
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

/// Runs a program that offers `server`'s tools as commands and as an MCP server, and never returns.
/// `commands` are the program's own, beside the tools: each takes the words after its name.
/// Exit status: 0 done, 1 the tool refused or failed (the reason is on standard error), 2 wrong usage.
public func commandLine(
    program: String, about: String, notes: String = "", server: MCPServer,
    commands: [(name: String, about: String, run: ([String]) throws -> Void)] = []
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
            "  \($0.name.padding(toLength: 20, withPad: " ", startingAt: 0)) \($0.description.split(separator: ". ").first.map(String.init) ?? "")"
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
        guard let tool = server.tools.first(where: { $0.name == name }) else {
            fail("\(program): no tool is named \"\(name)\". There are: "
                + (server.tools.map(\.name) + commands.map(\.name)).joined(separator: ", "), status: 2)
        }
        if words.dropFirst().contains(where: { $0 == "--help" || $0 == "-h" }) {
            print(help(for: tool, program: program))
            break
        }
        let input: [String: Any]
        do { input = try arguments(from: Array(words.dropFirst()), for: tool) } catch { fail("\(program) \(name): \(error)", status: 2) }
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

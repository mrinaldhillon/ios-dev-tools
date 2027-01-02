import Foundation
import ToolKit

/// Runs a program that offers `server`'s tools as commands and as an MCP server, and never returns.
/// `commands` are the program's own, beside the tools: each takes the words after its name.
/// Exit status: 0 done, 1 the tool refused or failed (the reason is on standard error), 2 wrong usage.
public func commandLine(
    program: String, about: String, notes: String = "", server: MCPServer,
    commands: [(name: String, about: String, run: ([String]) throws -> Void)] = []
) async -> Never {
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
        do { try await server.serve() } catch { fail("\(program): \(error)", status: 1) }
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

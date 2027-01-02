import Foundation
import LanguageServerKit
import ServerKit
import SuiteVersion
import SymbolKit
import ToolKit

let help = """
    xcsym: who uses a Swift or Objective-C symbol, and what the compiler says of a file, for Claude Code.

    usage:
      xcsym mcp                  the MCP server: where a symbol is declared, who uses it and what a change affects, answered
                                 from the project's index, and the compiler's errors in the files it is asked about. It also
                                 keeps an index of the Xcode project up to date while it runs, or of the Swift packages that it
                                 was asked about or that have one
      xcsym lsp [ARGUMENT ...]   run `xcrun sourcekit-lsp` with these arguments between the two streams, told what Claude
                                 Code leaves out; what the plugin's language server runs
      xcsym get_diagnostics FILE ...
                                 the compiler's errors and warnings in these files of a Swift package or of an app target, as
                                 they are on disk now, from a server started for the question
      xcsym file_outline FILE    the declarations of a Swift file with their line ranges, read from the source alone
      xcsym status [DIRECTORY]   which program this is, what the language server would be told of a project, and how fresh the
                                 project's index is
      xcsym hook start|get_diagnostics|search [grep|rg|git-grep]
                                 what the plugin's hooks run: the note at the start of a session and of a subagent; the
                                 leave to call `get_diagnostics` without a question, unless the project names a build server or
                                 settings of its own for the language server; and the note before a text search for a
                                 symbol, by the Grep tool or by the one command of a shell line that is named
      xcsym --version

    settings, in the environment:
    \(settingNames.map { "  \($0.name)\n" + wrapped($0.about, indent: 8) }.joined(separator: "\n"))

    Exit status: the server's own from `lsp`; else 0 answered (also with issues found), 1 failed, 2 wrong usage.
    """

/// Text in lines of at most 110 characters.
func wrapped(_ text: String, indent: Int) -> String {
    var lines = [""]
    for word in text.split(separator: " ") {
        if lines[lines.count - 1].count + word.count + indent > 110 { lines.append("") }
        lines[lines.count - 1] += (lines[lines.count - 1].isEmpty ? "" : " ") + word
    }
    return lines.map { String(repeating: " ", count: indent) + $0 }.joined(separator: "\n")
}

func say(_ line: String) { FileHandle.standardError.write(Data("xcsym: \(line)\n".utf8)) }

/// The server's process, for the signal handler, which can read nothing but a plain global.
nonisolated(unsafe) var server: pid_t = 0

let words = Array(CommandLine.arguments.dropFirst())
let (settings, faults) = Settings.read(ProcessInfo.processInfo.environment)
if ["lsp", "get_diagnostics", "mcp", "status"].contains(words.first) || words == ["hook", "start"] {
    cacheFolder(ProcessInfo.processInfo.environment).replaceOld(["xcsym", "lsp"])
    tidy(settings.home)
}
switch words.first {
case "lsp":
    faults.forEach(say)
    do {
        exit(try relay(["/usr/bin/xcrun", "sourcekit-lsp"] + words.dropFirst(), settings: settings, started: { pid in
            server = pid
            for number in [SIGTERM, SIGINT, SIGHUP] { signal(number) { kill(server, $0) } }
        }, log: say))
    } catch {
        say("\(error)")
        exit(1)
    }
case "get_diagnostics" where words.count > 1 && !words.dropFirst().contains(where: { $0.hasPrefix("-") }):
    faults.forEach(say)
    do {
        print(try diagnostics(in: Array(words.dropFirst()), settings: settings))
    } catch {
        say("\(error)")
        exit(1)
    }
case "file_outline" where words.count == 2 && !words[1].hasPrefix("-"):
    do {
        print(try outline(of: words[1], as: words[1]))
    } catch {
        say("\(error)")
        exit(1)
    }
case "mcp" where words.count == 1:
    let keeper = Keeper(FileManager.default.currentDirectoryPath, settings: settings, log: say)
    let project = ProcessInfo.processInfo.environment["CLAUDE_PROJECT_DIR"] ?? FileManager.default.currentDirectoryPath
    let processor = RequestProcessor(keptFolder: settings.home, here: keeper?.here, sessionDirectory: project)
    // A closed database is saved, and the next start takes it over: so the end waits for it, also at a signal.
    let end: @Sendable () async -> Never = {
        await processor.shutdownAll()
        keeper?.stop()
        exit(0)
    }
    let stop: @Sendable () -> Void = { Task.detached { await end() } } // it is called off the main thread
    let signals = [SIGINT, SIGTERM].map { number in
        signal(number, SIG_IGN) // else the signal ends the process before the source sees it
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler(handler: stop)
        source.resume()
        return source
    }
    keeper?.start()
    // Opening a large index takes seconds: begun here, it is ready for the first question.
    Task.detached { await processor.warmUp() }
    let server = MCPServer(name: "xcsym", version: suiteVersion, instructions: serverInstructions(settings: settings),
                           tools: symbolTools(processor) + lspTools(settings: settings, keeper: keeper))
    try await server.serve()
    withExtendedLifetime(signals) {}
    await end()
case "hook" where words.dropFirst() == ["get_diagnostics"]:
    answerHook(diagnosticsDecision)
case "hook" where words.dropFirst() == ["start"]:
    answerHook { startNote($0) }
case "hook" where words.dropFirst() == ["search"] || words.count == 3 && words[1] == "search" && ["grep", "rg", "git-grep"].contains(words[2]):
    answerHook({ searchNote($0, for: words.count == 3 ? words[2] : nil) }, where: mayBeSearch)
case "status" where words.count <= 2 && words.last?.hasPrefix("-") != true:
    let directory = words.count == 2 ? words[1] : FileManager.default.currentDirectoryPath
    var folder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: directory, isDirectory: &folder), folder.boolValue else {
        say("\(directory) is no folder")
        exit(1)
    }
    print("program: xcsym \(suiteVersion), \(Bundle.main.executablePath ?? CommandLine.arguments[0])")
    print(status(of: directory, settings: settings, faults: faults))
    print("\n" + indexStatus(of: directory, settings: settings))
case nil, "--help", "-h", "help":
    print(help)
case "--version":
    print(suiteVersion)
default:
    say("takes mcp, lsp, get_diagnostics FILE ..., file_outline FILE, status [DIRECTORY], hook start, hook get_diagnostics, hook search, --version or --help")
    exit(2)
}

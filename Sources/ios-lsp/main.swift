import Foundation
import LanguageServerKit
import SuiteVersion
import ToolKit

let help = """
    ios-lsp: Xcode's Swift language server for Claude Code, told what Claude Code leaves out.

    usage:
      ios-lsp serve [ARGUMENT ...]   run `xcrun sourcekit-lsp` with these arguments between the two streams;
                                     what the plugin's language server runs
      ios-lsp issues FILE ...        the compiler's errors and warnings in these files of a Swift package, or with
                                     IOS_LSP_APP_FILES=1 of an app target, as they are on disk now, from a server
                                     started for the question
      ios-lsp mcp                    the same question as the MCP tool `issues`; with IOS_LSP_APP_FILES=1 it also keeps
                                     the project's index up to date while it runs, for programs that read that index
      ios-lsp hook                   what the plugin's hook before `issues` runs: a call needs no question, unless the
                                     project names a build server or settings of its own for the language server
      ios-lsp status [DIRECTORY]     what the server would be told of a project: its packages, and for which
                                     platform they are indexed
      ios-lsp --version

    settings, in the environment:
      IOS_LSP_PLATFORM   iphone, simulator or mac: what packages are indexed for. Unset, an iPhone where the
                         project's root holds an Xcode project for one, else this Mac
      IOS_LSP_ISSUES=0   switch `issues` off: the command refuses, and the MCP server offers no tool
      IOS_LSP_WATCH=0    do not tell the server of files that changed on disk
      IOS_LSP_DIAGNOSTICS=all  pass on every error, also the false ones of files outside a package
      IOS_LSP_FOLDERS=0  do not name the project's packages to the server
      IOS_LSP_APP_FILES=1  answer for the files of an Xcode project's targets too: Xcode is asked for their build
                         settings and builds the modules they import, into folders of this program's own (about 120 MB
                         a checkout, and 300 MB that all share). Off unless set. It runs the project's macros and
                         build plugins, as a build does: switch it on for a project you would build
      IOS_LSP_HOME       where the folders for app files are kept (default ~/Library/Application Support/ios-dev-tools/lsp)

    Exit status: the server's own from `serve`; else 0 answered (also with issues found), 1 failed, 2 wrong usage.
    """

func say(_ line: String) { FileHandle.standardError.write(Data("ios-lsp: \(line)\n".utf8)) }

/// The server's process, for the signal handler, which can read nothing but a plain global.
nonisolated(unsafe) var server: pid_t = 0

let words = Array(CommandLine.arguments.dropFirst())
let (settings, faults) = Settings.read(ProcessInfo.processInfo.environment)
switch words.first {
case "serve":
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
case "issues" where words.count > 1 && !words.dropFirst().contains(where: { $0.hasPrefix("-") }):
    faults.forEach(say)
    do {
        print(try issues(in: Array(words.dropFirst()), settings: settings))
    } catch {
        say("\(error)")
        exit(1)
    }
case "mcp" where words.count == 1:
    let keeper = Keeper(FileManager.default.currentDirectoryPath, settings: settings, log: say)
    keeper?.start()
    MCPServer(name: "ios-lsp", version: suiteVersion, instructions: lspInstructions(settings: settings), tools: lspTools(settings: settings)).serve()
    keeper?.stop()
case "hook" where words.count == 1:
    // When in doubt it says nothing, and the user's own rules decide.
    if let call = (try? JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile())) as? [String: Any], let decision = issuesDecision(call) {
        print(jsonText(["hookSpecificOutput": decision]))
    }
case "status" where words.count <= 2 && words.last?.hasPrefix("-") != true:
    let directory = words.count == 2 ? words[1] : FileManager.default.currentDirectoryPath
    var folder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: directory, isDirectory: &folder), folder.boolValue else {
        say("\(directory) is no folder")
        exit(1)
    }
    print(status(of: directory, settings: settings, faults: faults))
case nil, "--help", "-h", "help":
    print(help)
case "--version":
    print(suiteVersion)
default:
    say("takes serve, issues FILE ..., mcp, status [DIRECTORY], --version or --help")
    exit(2)
}

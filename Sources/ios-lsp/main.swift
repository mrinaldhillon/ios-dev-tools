import Foundation
import LanguageServerKit
import ToolKit

let help = """
    ios-lsp: Xcode's Swift language server for Claude Code, told what Claude Code leaves out.

    usage:
      ios-lsp serve [ARGUMENT ...]   run `xcrun sourcekit-lsp` with these arguments between the two streams;
                                     what the plugin's language server runs
      ios-lsp status [DIRECTORY]     what the server would be told of a project: its packages, and for which
                                     platform they are indexed
      ios-lsp --version

    settings, in the environment:
      IOS_LSP_PLATFORM   iphone, simulator or mac: what packages are indexed for. Unset, an iPhone where the
                         project's root holds an Xcode project for one, else this Mac
      IOS_LSP_WATCH=0    do not tell the server of files that changed on disk
      IOS_LSP_DIAGNOSTICS=all  pass on every error, also the false ones of files outside a package
      IOS_LSP_FOLDERS=0  do not name the project's packages to the server

    Exit status: the server's own from `serve`; 0 done, 1 failed, 2 wrong usage.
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
    say("takes serve, status [DIRECTORY], --version or --help")
    exit(2)
}

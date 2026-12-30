import Foundation
import LanguageServerKit
import ToolKit

let help = """
    ios-build-server: tells Apple's Swift language server of the files of an Xcode project's targets, from Xcode's own build
    service. `ios-lsp serve` has it started when IOS_LSP_APP_FILES=1; it is not for a person to run.

    usage: ios-build-server PROJECT FOLDER PLATFORM    the project and this program's folder for it as absolute paths;
                                                       iphone, simulator or mac
           ios-build-server --version
    """

let words = Array(CommandLine.arguments.dropFirst())
switch words.first {
case "--help", "-h": print(help)
case "--version": print(buildServerVersion)
default:
    guard words.count == 3, words[0].hasPrefix("/"), words[1].hasPrefix("/"), let platform = Platform(rawValue: words[2]) else {
        FileHandle.standardError.write(Data((help + "\n").utf8))
        exit(2)
    }
    let app = AppFiles(project: words[0], folder: words[1], platform: platform)
    exit(serveBuild(app, with: XcodeBuild(app)))
}

import DocsKit
import Foundation
import ToolKit

/// Builds the index of the installed iOS SDK. A person or a model runs it in a shell, since a
/// tool call should not start work that takes half a minute and 4 GB of memory: `ios-docs build [--jobs N] [--module NAME ...]`.
func build(_ words: [String]) throws {
    var jobs = 4
    var only: [String] = []
    var rest = words[...]
    while let word = rest.popFirst() {
        switch word {
        case "--jobs":
            guard let value = rest.popFirst().flatMap(Int.init), (1...16).contains(value) else { throw Refusal("--jobs takes a number from 1 to 16") }
            jobs = value
        case "--module":
            guard let name = rest.popFirst() else { throw Refusal("--module takes a module's name") }
            only.append(name)
        case "--help", "-h":
            print("""
                ios-docs build [--jobs N] [--module NAME ...]

                Reads every module of the installed iOS SDK with Apple's `swift symbolgraph-extract` and writes the
                index the other tools answer from. Run it once, and again after an Xcode update. It takes about
                half a minute and 4 GB of memory at --jobs 4 (the default); it needs no network.

                  --jobs N        how many modules are read at once (1 to 16)
                  --module NAME   only this module, for a trial: the index then holds nothing else
                """)
            return
        default:
            throw Refusal("\(word): build takes --jobs N and --module NAME; see build --help")
        }
    }
    let sdk = try installedSDK(run: SystemCommand.run)
    let names = only.isEmpty ? modules(of: sdk) : only
    let home = IndexHome()
    let started = Date()
    FileHandle.standardError.write(Data("building the index of iOS SDK \(sdk.build): \(names.count) modules\n".utf8))
    let summary = try buildIndex(sdk: sdk, modules: names, home: home, jobs: jobs, progress: { line in
        FileHandle.standardError.write(Data("  \(line)\n".utf8))
    })
    print("index of iOS SDK \(sdk.build) (iOS \(sdk.version)): \(summary.declarations) declarations of \(summary.ok) modules; "
        + "\(summary.skipped) modules hold none; \(summary.failed) failed; \(Int(Date().timeIntervalSince(started))) seconds")
    print("file: \(home.file(for: sdk.build).path)")
    if !summary.failures.isEmpty {
        throw Refusal("these modules could not be read, and are not in the index:\n" + summary.failures.sorted().joined(separator: "\n"))
    }
}

commandLine(
    program: "ios-docs",
    about: "facts about Apple's APIs, from the iOS SDK installed on this Mac.",
    notes: """
        The index is one file for each SDK build, under ~/Library/Application Support/ios-dev-tools/docs
        (IOS_DOCS_HOME names another directory). It holds what Apple's SDK declares, and is built on this Mac.
        """,
    server: MCPServer(name: "ios-docs", version: suiteVersion, instructions: docsInstructions, tools: docsTools(run: SystemCommand.run)),
    commands: [("build", "build the index of the installed iOS SDK (a few minutes)", build)],
    otherNames: [
        OtherName("frameworks", for: "modules"), OtherName("page", for: "guide"), OtherName("hig", for: "guide", before: "/design/Human-Interface-Guidelines/"),
        OtherName("page search", for: "guides", oneText: true), OtherName("ask", for: "guides", oneText: true),
        OtherName("hig search", for: "guides", adding: ["under": "design"], oneText: true),
    ])

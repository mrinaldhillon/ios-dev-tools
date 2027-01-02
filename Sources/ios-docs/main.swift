import DocsKit
import Foundation
import ServerKit
import SuiteVersion
import ToolKit

/// Builds the index of the installed iOS SDK. A person or a model runs it in a shell, since a
/// tool call should not start work that takes half a minute and 4 GB of memory: `ios-docs update-data`.
func build(_ words: [String]) throws {
    var jobs = 4
    var only: [String] = []
    var rest = words[...]
    while let word = rest.popFirst() {
        switch word {
        case "--jobs":
            guard let value = rest.popFirst().flatMap(Int.init), (1...16).contains(value) else { throw Refusal("--jobs takes a number from 1 to 16") }
            jobs = value
        case "--framework":
            guard let name = rest.popFirst() else { throw Refusal("--framework takes a framework's name") }
            only.append(name)
        case "--help", "-h":
            print("""
                ios-docs update-data [--jobs N] [--framework NAME ...]

                Reads every module of the installed iOS SDK with Apple's `swift symbolgraph-extract` and writes the
                index the other tools answer from. Run it once, and again after an Xcode update. It takes about
                half a minute and 4 GB of memory at --jobs 4 (the default); it needs no network.

                  --jobs N           how many modules are read at once (1 to 16)
                  --framework NAME   only this framework, for a trial: the index then holds nothing else
                """)
            return
        default:
            throw Refusal("\(word): update-data takes --jobs N and --framework NAME; see update-data --help")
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

/// Gets what the SDK and Xcode's documentation leave out. A command, and no tool of the MCP server, because it uses the network.
func download(_ words: [String]) throws {
    if words.contains(where: ["--help", "-h"].contains) {
        print("""
            ios-docs download-data [release-notes] [samples] [style-guide] [swift-guides]

            Downloads what is named, or all of it, for the tools search-release-notes, search-samples and search-style-guide, and
            Swift's own guides for search-guides and read-guide. Run it once, and again after an Xcode update. It asks
            developer.apple.com, help.apple.com, docs.swift.org and www.swift.org for about 20 MB in half a minute, over https, and
            sends nothing about you or your project. What fails leaves what was there before.
            """)
        return
    }
    try Downloads(run: SystemCommand.run).update(words) { print($0) }
}

/// For the plugin's hook. Whatever goes wrong, it prints nothing and succeeds: the model then gets Xcode's answer as it came.
func refine(_ words: [String]) throws {
    if words.contains(where: ["--help", "-h"].contains) {
        print("""
            ios-docs refine-xcode-search

            Claude Code runs this after Xcode's DocumentationSearch, by the plugin's hook. It reads the call and its answer on standard
            input, and prints a shorter answer in its place: the best page read, the next ones by address, and the SDK's record of
            the APIs that the question names. IOS_DOCS_REFINE=0 in the environment switches it off.
            """)
        return
    }
    guard ProcessInfo.processInfo.environment["IOS_DOCS_REFINE"] != "0", isatty(0) == 0,
          let call = try? FileHandle.standardInput.readToEnd(), let answer = refineXcodeSearch(call, run: SystemCommand.run) else { return }
    FileHandle.standardOutput.write(answer)
}

/// Gets one of Apple's sample projects, to read.
func downloadSample(_ words: [String]) throws {
    if words.contains(where: ["--help", "-h"].contains) {
        print("""
            ios-docs download-sample <address>

            Downloads one of Apple's sample projects and prints the folder its code and text are in. `ios-docs search-samples`
            gives the address. The zip comes from docs-assets.developer.apple.com, and can be hundreds of megabytes; pictures,
            sounds and models are not kept. Nothing of it is built or run.
            """)
        return
    }
    guard words.count == 1, !words[0].hasPrefix("-") else {
        FileHandle.standardError.write(Data("ios-docs download-sample: takes one address, as `ios-docs search-samples` prints it\n".utf8))
        exit(2)
    }
    print(try Downloads(run: SystemCommand.run).getSample(words[0]))
}

// All of it moves: the release notes, samples and Style Guide were downloaded, which only a person's command does.
if CommandLine.arguments.dropFirst().first?.hasPrefix("-") == false { IndexHome.cacheFolder(ProcessInfo.processInfo.environment).replaceOld(["docs"]) { _ in true } }

await commandLine(
    program: "ios-docs",
    about: "facts about Apple's APIs, from the iOS SDK installed on this Mac.",
    notes: """
        The index is one file for each SDK build, under ~/Library/Caches/ios-dev-tools/ios-docs
        (IOS_DOCS_HOME names another directory). It holds what Apple's SDK declares, and is built on this Mac.
        """,
    // Each tool only reads, and opens what it reads for its one answer.
    server: MCPServer(name: "ios-docs", version: suiteVersion, instructions: docsInstructions, tools: docsTools(run: SystemCommand.run)),
    commands: [("update-data", "make the data of the installed iOS SDK: once, and after an Xcode update (half a minute)", build),
               ("download-data", "get Apple's release notes, list of samples and Style Guide, and Swift's guides (network)", download),
               ("download-sample", "get the code of one of Apple's sample projects (network)", downloadSample),
               ("refine-xcode-search", "for the plugin's hook: a shorter answer in place of DocumentationSearch's", refine)])

import Foundation
import ToolKit

private let severities = [1: "error", 2: "warning", 3: "note", 4: "hint"]

private struct Asked { let name: String, place: String, text: String }

/// The compiler's issues in each of these files, as text. A server is started for the question, asked once its index is
/// ready, and ended: nothing is left running, and what it reads is what is on disk now. A file it cannot
/// answer for is named with the reason, since "no issues" would be read as checked. `patience` is for a package's first
/// index; one that is there already is ready in under a second.
/// With the files of app targets switched on, those and the files of the packages their project uses are asked about in
/// the project's index, the one a session's language server keeps.
/// `inside`: the folders that the files and their packages have to be in; nil for anywhere. A package can name programs
/// that the server starts, so a question about any file on the disk would run a stranger's.
public func issues(
    in files: [String], settings: Settings, directory: String = FileManager.default.currentDirectoryPath, inside: [String]? = nil,
    server argv: [String] = ["/usr/bin/xcrun", "sourcekit-lsp"], patience: TimeInterval = 120, program: String = buildServerProgram,
    run: Runner = SystemCommand.run
) throws -> String {
    guard settings.issues else { throw Refusal("asking for issues is switched off (IOS_LSP_ISSUES=0)") }
    guard !files.isEmpty else { throw Refusal("name at least one Swift file") }
    func isInside(_ path: String) -> Bool { inside?.contains { $0 == "/" || path == $0 || path.hasPrefix($0 + "/") } ?? true }
    var answers: [String: String] = [:], byPackage: [String: [Asked]] = [:], byProject: [String: (app: AppFiles, files: [Asked])] = [:], order: [String] = []
    for name in files where !order.contains(name) {
        order.append(name)
        let given = name.hasPrefix("/") ? name : directory + "/" + name
        let place = real(given)
        var state = stat()
        if !place.hasSuffix(".swift") {
            answers[name] = "not checked: it is no Swift file"
        } else if !isInside(place) {
            answers[name] = "not checked: it is outside this session's project"
        } else if stat(place, &state) != 0 || state.st_mode & S_IFMT != S_IFREG {
            answers[name] = "not checked: there is no such file"
        } else if let package = package(of: place) ?? package(of: given).map(real), !isInside(package) { // the second: a target's folder that is a link
            answers[name] = "not checked: its package \(package) is outside this session's project"
        } else if let data = FileManager.default.contents(atPath: place), let text = String(validating: data, as: UTF8.self) {
            let package = package(of: place) ?? package(of: given).map(real), file = Asked(name: name, place: place, text: text)
            if let app = AppFiles(holding: place, in: package, settings: settings, program: program, inside: isInside, run: run) {
                byProject[app.folder, default: (app, [])].files.append(file)
            } else if let package {
                byPackage[package, default: []].append(file)
            } else {
                answers[name] = "not checked: it is in no Swift package, and the language server knows no build settings for it. "
                    + "Ask Xcode: XcodeRefreshCodeIssuesInFile for the file, or BuildProject"
            }
        } else {
            answers[name] = "not checked: it cannot be read as UTF-8 text"
        }
    }
    var checked: [(how: String, files: [Asked], faults: [String])] = []
    for (app, asked) in byProject.values.sorted(by: { $0.app.project < $1.app.project }) {
        try app.prepare(program: program)
        let found = try ask(argv, about: asked, in: Place(folder: app.workspace, name: app.project, index: app.folder, unknown: "no target of \(app.project) compiles it"), target: nil, patience: patience)
        let record = Record.read(app), described = record["described"] as? [String: Any], prepared = record["prepared"] as? [String: Any]
        let undescribed = described?["faults"] as? [String] ?? []
        for (name, answer) in found { answers[name] = answer.hasPrefix("not checked") && !undescribed.isEmpty ? "not checked: " + undescribed.joined(separator: "\n  ") : answer }
        guard found.contains(where: { !$0.1.hasPrefix("not checked") }) else { continue }
        // Without these an error, or that there is none, would be taken for the file's own.
        let faults = undescribed + (prepared?["ok"] as? Bool == false ? ["not all modules were built, and what a file imports may be old: \(prepared?["said"] ?? "")"] : [])
        checked.append(("Checked with the build settings of \(app.project) for \(app.platform.rawValue)", asked, faults))
    }
    for (package, asked) in byPackage.sorted(by: { $0.key < $1.key }) {
        let contents = try Contents(of: package, run: run)
        if let why = contents.unresolved {
            for file in asked {
                answers[file.name] = "not checked: the dependencies of its package are not resolved, and to resolve them writes \(package)/Package.resolved, which is not this "
                    + "tool's to change. Run: swift package --package-path \(package) resolve\n  \(why)"
            }
            continue
        }
        let usual = settings.platform ?? (isInIPhoneProject(package) ? .iphone : .mac)
        var byPlatform: [Platform: [Asked]] = [:]
        for file in asked {
            if file.place == package + "/Package.swift" {
                byPlatform[usual, default: []].append(file)
            } else if let kind = contents.kinds[file.place] {
                // Such a target runs while the package is built, or from a shell: on this Mac, also in an iPhone's project.
                byPlatform[settings.platform ?? (["executable", "macro", "plugin", "snippet"].contains(kind) ? .mac : usual), default: []].append(file)
            } else {
                answers[file.name] = "not checked: " + (contents.loads ? "no target of the package \(package) compiles it" : "the package \(package) does not load")
                    + contents.faults.map { "\n  " + $0 }.joined()
            }
        }
        for (platform, files) in byPlatform.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            let target = target(for: platform, run: run)
            if let sdk = platform.sdk, target == nil { throw Refusal("xcrun names no \(sdk) SDK. Fix: sudo xcode-select -s /Applications/Xcode.app") }
            let place = Place(folder: package, name: package, index: package + "/.build/index-build", unknown: "the language server has no build settings for it, as for a file reached through a link. swift build checks it")
            for (name, answer) in try ask(argv, about: files, in: place, target: target, patience: patience) { answers[name] = answer }
            checked.append(("Checked for \(target?["triple"] ?? "this Mac")", files, []))
        }
        for file in asked where file.place == package + "/Package.swift" && !contents.faults.isEmpty {
            answers[file.name]! += "\n  swift package says of the package:" + contents.faults.map { "\n  " + $0 }.joined()
        }
    }
    let told = order.map { "\($0): \(answers[$0]!)" }
    guard !checked.isEmpty else { throw Refusal(told.joined(separator: "\n")) }
    // One platform needs no list of the files again.
    let platforms = checked.map { one in
        one.how + (checked.count == 1 ? "" : ": " + one.files.map(\.name).joined(separator: ", ")) + one.faults.map { "\n  " + $0 }.joined()
    }
    return (told + platforms + ["Code for another platform inside #if was not checked."]).joined(separator: "\n")
}

/// What a server is started on: the folder it is told, what to call it, where its index is, and why it may not know a file.
private struct Place { let folder: String, name: String, index: String, unknown: String }

/// Starts a server on one package or project, asks it about the files one after the other, and ends it.
private func ask(_ argv: [String], about files: [Asked], in place: Place, target: [String: String]?, patience: TimeInterval) throws -> [(String, String)] {
    let server = try Server(argv, state: NSCondition(), pass: { _ in })
    defer {
        server.ask("shutdown", [:], patience: 2)
        server.send(frame(["jsonrpc": "2.0", "method": "exit"]))
        server.closeInput()
        server.end(within: 5)
    }
    /// The result of a request, or a refusal that says which question got none.
    func result(_ method: String, _ params: [String: Any], _ patience: TimeInterval, _ why: String) throws -> Any? {
        guard let answer = server.ask(method, params, patience: patience) else { throw Refusal("\(why) in \(place.name). Ask again") }
        if let error = answer["error"] as? [String: Any] { throw Refusal("\(why) in \(place.name): \(error["message"] as? String ?? "\(error)")") }
        return answer["result"]
    }
    var options: [String: Any] = ["experimentalFeatures": ["sourcekit-options-request"], preparation.key: preparation.mode]
    if let target { options["swiftPM"] = target }
    _ = try result("initialize", ["workspaceFolders": [["uri": address(of: place.folder), "name": (place.folder as NSString).lastPathComponent]],
                                  "initializationOptions": options,
                                  "capabilities": ["textDocument": ["diagnostic": [String: Any]()]]], 30, "the language server did not start")
    server.send(frame(["jsonrpc": "2.0", "method": "initialized", "params": [String: Any]()]))
    // Asked before the index is ready the server reports types of other files as missing.
    _ = try result("workspace/synchronize", ["index": true], patience, "the index was not ready after \(Int(patience)) seconds")
    // One open file at a time: with 126 opened at once, Apple's server of Xcode 27.3 answers nothing any more.
    return try files.map { file in
        // A server that reads nothing any more holds up a write for ever, and no answer is waited for then.
        let alarm = DispatchWorkItem { server.end(within: 0) }
        DispatchQueue.global().asyncAfter(deadline: .now() + patience, execute: alarm)
        defer { alarm.cancel() }
        let document: [String: Any] = ["textDocument": ["uri": address(of: file.place)]]
        server.send(frame(["jsonrpc": "2.0", "method": "textDocument/didOpen", "params": [
            "textDocument": ["uri": address(of: file.place), "languageId": "swift", "version": 1, "text": file.text] as [String: Any]]]))
        defer { server.send(frame(["jsonrpc": "2.0", "method": "textDocument/didClose", "params": document])) }
        let settings = server.ask("workspace/_sourceKitOptions", document.merging(["prepareTarget": false, "allowFallbackSettings": false]) { $1 }, patience: patience / 4)
        // It has no issues to tell of a file it has no build settings for, whatever is in it.
        if (settings?["result"] as? [String: Any])?["kind"] as? String == "fallback" {
            return (file.name, "not checked: " + place.unknown)
        }
        let found = try result("textDocument/diagnostic", document, patience / 2, "the language server did not answer for \(file.name)") as? [String: Any]
        guard let items = found?["items"] as? [[String: Any]] else { return (file.name, "not checked: the language server gave no list of issues") }
        if let own = items.lazy.compactMap({ $0["message"] as? String }).first(where: { $0.hasPrefix("Internal SourceKit error") }) {
            return (file.name, "not checked: \(own)\n  Where the folder was copied or moved, delete \(place.index) and ask again")
        }
        let lines = items.map(line).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return (file.name, lines.isEmpty ? "no issues" : "\(lines.count) issue\(lines.count == 1 ? "" : "s")\n" + lines.joined(separator: "\n"))
    }
}

private func line(_ issue: [String: Any]) -> String {
    let start = (issue["range"] as? [String: Any])?["start"] as? [String: Any]
    let line = (start?["line"] as? Int ?? 0) + 1, column = (start?["character"] as? Int ?? 0) + 1
    return "  \(line):\(column) \(severities[issue["severity"] as? Int ?? 1] ?? "issue"): \(issue["message"] as? String ?? "?")"
}

/// What the package manager says a package holds. The server itself guesses build settings for a file that lies in a
/// target's folder and is not compiled.
private struct Contents {
    /// Each file that a target compiles, by its real path, and the target's kind: library, executable, test, macro, plugin.
    var kinds: [String: String] = [:]
    var loads = false
    /// The errors and warnings about the package.
    var faults: [String] = []
    /// Why the package's dependencies cannot be had as `Package.resolved` has them. Apple's server would then write that file.
    var unresolved: String?

    init(of package: String, run: Runner) throws {
        // The folder that the server builds its index in: in the package's usual one it would wait for a build that is running.
        // Nothing that is asked here may change the project.
        let ask = ["/usr/bin/xcrun", "swift", "package", "--package-path", package, "--scratch-path", package + "/.build/index-build", "--disable-automatic-resolution"]
        let done = try run(ask + ["describe", "--type", "json"], 120)
        faults = done.stderr.split(separator: "\n").filter { $0.contains("error: ") || $0.contains("warning: ") }
            .filter { !$0.contains("Invalid manifest (compiled with") }.map { String($0.prefix(400)) }
        guard done.status == 0 else { return }
        guard let told = try? JSONSerialization.jsonObject(with: done.stdout) as? [String: Any], let targets = told["targets"] as? [[String: Any]] else {
            throw Refusal("swift package describe gave no list of targets for \(package)")
        }
        loads = true
        let versions = try run(ask + ["resolve"], 300)
        guard versions.status == 0 else {
            unresolved = versions.stderr.split(separator: "\n").last { $0.contains("error: ") }.map { String($0.prefix(400)) } ?? "swift package resolve ended with exit \(versions.status)"
            return
        }
        for target in targets {
            guard let path = target["path"] as? String, let kind = target["type"] as? String else { continue }
            let folder = path.hasPrefix("/") ? path : package + "/" + path
            for source in target["sources"] as? [String] ?? [] { kinds[real(folder + "/" + source)] = kind }
        }
    }
}

/// Whether a folder is a package's: its `Package.swift` is a manifest, and not a source file of that name.
func isPackage(_ folder: String) -> Bool {
    let path = folder + "/Package.swift"
    var state = stat()
    // A pipe or a device in a file's place would never end the read.
    guard stat(path, &state) == 0, state.st_mode & S_IFMT == S_IFREG, let handle = FileHandle(forReadingAtPath: path) else { return false }
    defer { try? handle.close() }
    let text = String(decoding: (try? handle.read(upToCount: 1 << 16)) ?? Data(), as: UTF8.self)
    return text.contains("swift-tools-version") || text.contains("import PackageDescription")
}

/// The package a file is in: the nearest marker above it decides, and an Xcode project first means none.
func package(of file: String) -> String? {
    var here = (file as NSString).deletingLastPathComponent
    while true {
        if isPackage(here) { return here }
        if holdsXcodeProject(here) || here == "/" || here.isEmpty { return nil }
        here = (here as NSString).deletingLastPathComponent
    }
}

func holdsXcodeProject(_ folder: String) -> Bool {
    (try? FileManager.default.contentsOfDirectory(atPath: folder))?.contains { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") } ?? false
}

/// Whether a package belongs to a project for the iPhone: one lies beside it or above it, up to the root of the repository
/// (of the outer one, for a submodule). In no repository the nearest project above decides.
private func isInIPhoneProject(_ package: String) -> Bool {
    var folders: [String] = [], here = package
    while true {
        folders.append(here)
        if FileManager.default.fileExists(atPath: here + "/.git"), !isSubmodule(here) { return folders.contains(where: isForIPhone) }
        if here == "/" || here.isEmpty { return folders.first(where: holdsXcodeProject).map(isForIPhone) ?? false }
        here = (here as NSString).deletingLastPathComponent
    }
}

/// A submodule's `.git` is a file that names a folder in the outer repository's `modules`; a worktree's names one in `worktrees`.
private func isSubmodule(_ folder: String) -> Bool {
    guard !isFolder(folder + "/.git"), let text = try? String(contentsOfFile: folder + "/.git", encoding: .utf8),
          let module = text.range(of: "/modules/", options: .backwards) else { return false }
    return text.range(of: "/worktrees/", options: .backwards).map { $0.lowerBound < module.lowerBound } ?? true
}

/// The folders a session may ask about: its project, and the worktrees of the project's repository.
func folders(ofSessionIn directory: String, run: Runner) -> [String] {
    let git = try? run(["/usr/bin/git", "-C", directory, "-c", "core.fsmonitor=false", "worktree", "list", "--porcelain", "-z"], 10)
    let trees = git?.status == 0 ? git!.stdout.split(separator: 0).map { String(decoding: $0, as: UTF8.self) } : []
    return [real(directory)] + trees.filter { $0.hasPrefix("worktree /") }.map { real(String($0.dropFirst("worktree ".count))) }
}

public func lspInstructions(settings: Settings) -> String {
    let app = settings.appFiles
    return "The compiler's errors are never sent to a session by themselves, after an edit to a Swift file or at any other time. Ask for them: `issues` here for the files of a Swift package\(app ? " or an app target" : ""), all of them in one call, "
        + (app ? "" : "Xcode's `XcodeRefreshCodeIssuesInFile` for an app target's file, ") + "and a build when the change is done. What is in a \(app ? "" : "package's ")Swift file, what type something is, "
        + "where it is declared and who uses it, ask Claude Code's `LSP` tool\(app ? "" : "; for an app target's file it answers `documentSymbol` alone"). Load the skill `swift-language-server:swift-lsp-tool` before the first `LSP` call on a Swift file."
}

/// The plugin's MCP tools: the one question Claude Code's own `LSP` tool cannot ask. None when it is switched off.
public func lspTools(settings: Settings, directory: String = FileManager.default.currentDirectoryPath, run: @escaping Runner = SystemCommand.run) -> [Tool] {
    guard settings.issues else { return [] }
    return [Tool(
        name: "issues",
        description: "The compiler's errors and warnings in Swift files of a package\(settings.appFiles ? " or an app target" : ""), from Xcode's language server, as the files are on disk now. "
            + "Ask for the files you edited, after the edit. " + (settings.appFiles ? "" : "For an app target's file use Xcode's XcodeRefreshCodeIssuesInFile. ")
            + "Takes a few seconds; the first time in a project it builds an index, which can take a minute or more.",
        inputSchema: ["type": "object", "required": ["files"], "properties": [
            "files": ["type": "array", "items": ["type": "string"], "minItems": 1, "description": "absolute paths of .swift files in this project"] as [String: Any]]],
        readOnly: true
    ) { input in
        guard let files = input["files"] as? [String] else { throw Refusal("files: a list of paths") }
        return .text(try issues(in: files, settings: settings, directory: directory, inside: folders(ofSessionIn: directory, run: run), run: run))
    }]
}

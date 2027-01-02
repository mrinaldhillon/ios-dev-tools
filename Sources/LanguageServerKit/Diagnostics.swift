public import Foundation
public import ToolKit

private let severities = [1: "error", 2: "warning", 3: "note", 4: "hint"]

/// A file as it was asked about, its real path, and what is on disk.
struct Asked { let name: String, place: String, text: String }

/// The compiler's issues in each of these files, as text. A server is started for the question, asked once its index is
/// ready, and ended: nothing is left running, and what it reads is what is on disk now. A file it cannot
/// answer for is named with the reason, since "no issues" would be read as checked. `patience` is for a package's first
/// index; one that is there already is ready in under a second.
/// The files of app targets and the files of the packages their project uses are asked about in
/// the project's index, the one a session's language server keeps. Where this process's `keeper` runs its server on that
/// index or the package's, no other is started, and that one answers.
/// `inside`: the folders that the files and their packages have to be in; nil for anywhere. A package can name programs
/// that the server starts, so a question about any file on the disk would run a stranger's.
public func diagnostics(
    in files: [String], settings: Settings, directory: String = FileManager.default.currentDirectoryPath, inside: [String]? = nil,
    server argv: [String] = ["/usr/bin/xcrun", "sourcekit-lsp"], patience: TimeInterval = 120, program: String = buildServerProgram,
    keeper: Keeper? = nil, run: Runner = SystemCommand.run
) throws -> String {
    guard settings.diagnostics else { throw Refusal("get_diagnostics is switched off (XCSYM_DISABLE_GET_DIAGNOSTICS=1)") }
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
        let place = Place(folder: app.workspace, name: app.project, index: app.folder, unknown: "no target of \(app.project) compiles it", target: nil)
        try app.prepare(program: program)
        let found = try ask(argv, keeper, settings, about: asked, in: place, patience: patience)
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
                answers[file.name] = "not checked: " + why
            }
            continue
        }
        let usual = usualPlatform(of: package, settings)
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
            let place = Place(folder: package, name: package, index: package + "/.build/index-build", unknown: "the language server has no build settings for it, as for a file reached through a link. swift build checks it", target: target)
            for (name, answer) in try ask(argv, keeper, settings, about: files, in: place, patience: patience) { answers[name] = answer }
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
struct Place { let folder: String, name: String, index: String, unknown: String, target: [String: String]? }

/// Asks the keeper's server about the files one after the other, where that runs on this package or project. For those it does not
/// answer, starts one, and ends it.
private func ask(_ argv: [String], _ keeper: Keeper?, _ settings: Settings, about all: [Asked], in place: Place, patience: TimeInterval) throws -> [(String, String)] {
    var found: [(String, String)] = []
    while found.count < all.count, let answer = try keeper?.diagnostics(of: all[found.count], in: place, patience: patience) { found.append((all[found.count].name, answer)) }
    guard case let files = all[found.count...], !files.isEmpty else { return found }
    let server = try Server(argv, settings: settings, state: NSCondition(), pass: { _ in })
    defer {
        server.ask("shutdown", [:], patience: 2)
        server.send(frame(["jsonrpc": "2.0", "method": "exit"]))
        server.closeInput()
        server.end(within: 5)
    }
    return try server.working(unless: Call.isCancelled) {
        _ = try server.result("initialize", opening([place.folder], target: place.target), 30, "the language server did not start", in: place)
        server.send(frame(["jsonrpc": "2.0", "method": "initialized", "params": [String: Any]()]))
        // Asked before the index is ready the server reports types of other files as missing.
        _ = try server.result("workspace/synchronize", ["index": true], patience, "the index was not ready after \(Int(patience)) seconds", in: place)
        // One open file at a time: with 126 opened at once, Apple's server of Xcode 27.3 answers nothing any more.
        return found + (try files.map { ($0.name, try server.diagnostics(of: $0, in: place, patience: patience)) })
    }
}

/// The first message to a server that is asked for issues, and to the keeper's, so that both answer alike.
func opening(_ folders: [String], target: [String: String]? = nil) -> [String: Any] {
    var options: [String: Any] = ["experimentalFeatures": ["sourcekit-options-request"], preparation.key: preparation.mode]
    if let target { options["swiftPM"] = target }
    return ["workspaceFolders": folders.map { ["uri": address(of: $0), "name": ($0 as NSString).lastPathComponent] },
            "initializationOptions": options,
            "capabilities": ["textDocument": ["diagnostic": [String: Any]()]]]
}

extension Server {
    /// Does `work`, and ends the server once nobody wants its answers any more.
    func working<Found>(unless isOver: @escaping @Sendable () -> Bool, _ work: () throws -> Found) rethrows -> Found {
        let watch = DispatchSource.makeTimerSource()
        watch.schedule(deadline: .now(), repeating: 0.2)
        watch.setEventHandler { [self] in if isOver() { end(within: 0) } }
        watch.resume()
        defer { watch.cancel() }
        return try work()
    }

    /// The result of a request, or a refusal that says which question got none.
    fileprivate func result(_ method: String, _ params: [String: Any], _ patience: TimeInterval, _ why: String, in place: Place) throws -> Any? {
        guard let answer = ask(method, params, patience: patience) else { throw Refusal("\(why) in \(place.name). Ask again") }
        if let error = answer["error"] as? [String: Any] { throw Refusal("\(why) in \(place.name): \(error["message"] as? String ?? "\(error)")") }
        return answer["result"]
    }

    /// Opens a file, asks for its issues and closes it. The server has read what it has to read.
    func diagnostics(of file: Asked, in place: Place, patience: TimeInterval) throws -> String {
        // A server that reads nothing any more holds up a write for ever, and no answer is waited for then.
        let alarm = DispatchWorkItem { [self] in end(within: 0) }
        DispatchQueue.global().asyncAfter(deadline: .now() + patience, execute: alarm)
        defer { alarm.cancel() }
        let document: [String: Any] = ["textDocument": ["uri": address(of: file.place)]]
        send(frame(["jsonrpc": "2.0", "method": "textDocument/didOpen", "params": [
            "textDocument": ["uri": address(of: file.place), "languageId": "swift", "version": 1, "text": file.text] as [String: Any]]]))
        defer { send(frame(["jsonrpc": "2.0", "method": "textDocument/didClose", "params": document])) }
        let settings = ask("workspace/_sourceKitOptions", document.merging(["prepareTarget": false, "allowFallbackSettings": false]) { $1 }, patience: patience / 4)
        // It has no issues to tell of a file it has no build settings for, whatever is in it.
        if (settings?["result"] as? [String: Any])?["kind"] as? String == "fallback" { return "not checked: " + place.unknown }
        let found = try result("textDocument/diagnostic", document, patience / 2, "the language server did not answer for \(file.name)", in: place) as? [String: Any]
        guard let items = found?["items"] as? [[String: Any]] else { return "not checked: the language server gave no list of issues" }
        if let own = items.lazy.compactMap({ $0["message"] as? String }).first(where: { $0.hasPrefix("Internal SourceKit error") }) {
            return "not checked: \(own)\n  Where the folder was copied or moved, delete \(place.index) and ask again"
        }
        let source = file.text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
        let lines = items.map { line($0) + fix(of: $0, in: source) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return lines.isEmpty ? "no issues" : "\(lines.count) issue\(lines.count == 1 ? "" : "s")\n" + lines.joined(separator: "\n")
    }
}

private func line(_ issue: [String: Any]) -> String {
    let start = (issue["range"] as? [String: Any])?["start"] as? [String: Any]
    let line = (start?["line"] as? Int ?? 0) + 1, column = (start?["character"] as? Int ?? 0) + 1
    return "  \(line):\(column) \(severities[issue["severity"] as? Int ?? 1] ?? "issue"): \(issue["message"] as? String ?? "?")"
}

/// The compiler's fix of an issue, as a line below it: nothing when it has none. Where there is a choice each way is a note's, and one that holds another
/// (all missing cases, one missing case) stands for it. One that forces is left out: it hides the fault until the program runs.
private func fix(of issue: [String: Any], in source: [Substring]) -> String {
    func edits(_ of: [String: Any]) -> [[String: Any]]? {
        ((of["codeActions"] as? [[String: Any]])?.first?["edit"] as? [String: Any])?["changes"].flatMap { $0 as? [String: [[String: Any]]] }?.values.first
    }
    let ways = (edits(issue).map { [$0] } ?? (issue["relatedInformation"] as? [[String: Any]] ?? []).compactMap(edits)).map { $0.map { Edit($0, in: source) } }
        .filter { !$0.contains(where: \.forces) }
    let told = ways.enumerated().filter { at, way in
        !ways.enumerated().contains { $0 != at && $1.count == 1 && way.count == 1 && $1[0].place == way[0].place && $1[0].new != way[0].new && $1[0].new.contains(way[0].new) }
    }.map { $1.map(\.words).joined(separator: ", ") }
    return told.isEmpty ? "" : "\n    fix: " + told.joined(separator: "; or ")
}

/// A change of the source that the compiler proposes.
private struct Edit {
    /// What stands there now is `old`, by the places the server counts: lines and UTF-16 units.
    let place: String, old: String, new: String
    /// It puts a `!` directly behind a word, a bracket, a quote or a `?`: `try!`, `as!`, an unwrap. Before a word it negates, and `!=` compares.
    let forces: Bool

    init(_ edit: [String: Any], in source: [Substring]) {
        let range = edit["range"] as? [String: [String: Int]] ?? [:], from = range["start"] ?? [:], to = range["end"] ?? [:]
        let line = from["line"] ?? 0, last = to["line"] ?? line, column = from["character"] ?? 0
        place = "\(line + 1):\(column + 1)"
        new = edit["newText"] as? String ?? ""
        let before = source.indices.contains(line) ? String(source[line].utf16.prefix(column))?.last.map(String.init) ?? "" : ""
        forces = (before + new).contains(/[\w)\]}>"`?]!(?!=)/)
        guard line <= last, last < source.count else { old = ""; return }
        let after = source[last].utf16.count - (to["character"] ?? column)
        old = String(source[line...last].joined(separator: "\n").utf16.dropFirst(column).dropLast(max(0, after))) ?? ""
    }

    var words: String {
        // On one line: several are trimmed and put behind each other.
        func code(_ text: String) -> String {
            "`" + (text.contains("\n") ? text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ") : text) + "`"
        }
        return (old.isEmpty ? "insert \(code(new))" : new.isEmpty ? "delete \(code(old))" : "replace \(code(old)) with \(code(new))") + " at \(place)"
    }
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
        let done = try run(packageManager(of: package) + ["describe", "--type", "json"], 120)
        faults = done.stderr.split(separator: "\n").filter { $0.contains("error: ") || $0.contains("warning: ") }
            .filter { !$0.contains("Invalid manifest (compiled with") }.map { String($0.prefix(400)) }
        guard done.status == 0 else { return }
        guard let told = try? JSONSerialization.jsonObject(with: done.stdout) as? [String: Any], let targets = told["targets"] as? [[String: Any]] else {
            throw Refusal("swift package describe gave no list of targets for \(package)")
        }
        loads = true
        unresolved = try LanguageServerKit.unresolved(package, run: run)
        guard unresolved == nil else { return }
        for target in targets {
            guard let path = target["path"] as? String, let kind = target["type"] as? String else { continue }
            let folder = path.hasPrefix("/") ? path : package + "/" + path
            for source in target["sources"] as? [String] ?? [] { kinds[real(folder + "/" + source)] = kind }
        }
    }
}

/// Apple's package manager, asked about a package. It uses the folder that the server builds its index in: in the package's usual one it would
/// wait for a build that is running. Nothing that is asked so changes the project.
private func packageManager(of package: String) -> [String] {
    ["/usr/bin/xcrun", "swift", "package", "--package-path", package, "--scratch-path", package + "/.build/index-build", "--disable-automatic-resolution"]
}

/// Why the package's dependencies cannot be had as `Package.resolved` has them, and what to run; nil when they can.
func unresolved(_ package: String, run: Runner) throws -> String? {
    let versions = try run(packageManager(of: package) + ["resolve"], 300)
    guard versions.status != 0 else { return nil }
    let why = versions.stderr.split(separator: "\n").last { $0.contains("error: ") }.map { String($0.prefix(400)) } ?? "swift package resolve ended with exit \(versions.status)"
    return "the package's dependencies are not resolved, and to resolve them writes \(package)/Package.resolved, which is not this "
        + "tool's to change. Run: swift package --package-path \(package) resolve\n  \(why)"
}

/// The platform that a package's or a folder's packages are read for.
func usualPlatform(of folder: String, _ settings: Settings) -> Platform { settings.platform ?? (isInIPhoneProject(folder) ? .iphone : .mac) }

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
public func folders(ofSessionIn directory: String, run: Runner) -> [String] {
    let git = try? run(["/usr/bin/git", "-C", directory, "-c", "core.fsmonitor=false", "worktree", "list", "--porcelain", "-z"], 10)
    let trees = git?.status == 0 ? git!.stdout.split(separator: 0).map { String(decoding: $0, as: UTF8.self) } : []
    return [real(directory)] + trees.filter { $0.hasPrefix("worktree /") }.map { real(String($0.dropFirst("worktree ".count))) }
}

/// The MCP tool for the one question to the language server that Claude Code's own `LSP` tool cannot ask. None when it is switched off.
public func lspTools(settings: Settings, directory: String = FileManager.default.currentDirectoryPath, keeper: Keeper? = nil, run: @escaping Runner = SystemCommand.run) -> [Tool] {
    guard settings.diagnostics else { return [] }
    // Two servers on one package would write one index, so a second question waits for the first.
    let asking = NSLock()
    return [Tool(
        name: "get_diagnostics",
        description: "Compiler errors, warnings and other diagnostics in Swift files of a package or an app target, from Xcode's language server, as the files are on disk now. "
            + "Ask for the files you edited, after the edit. Takes a few seconds; the first time in a project it builds an index, which can take a minute or more.",
        inputSchema: ["type": "object", "required": ["files"], "properties": [
            "files": ["type": "array", "items": ["type": "string"], "minItems": 1, "description": "absolute paths of .swift files in this project"] as [String: Any]]],
        readOnly: true
    ) { input in
        guard let files = input["files"] as? [String] else { throw Refusal("files: a list of paths") }
        return .text(try asking.withLock { try diagnostics(in: files, settings: settings, directory: directory, inside: folders(ofSessionIn: directory, run: run), keeper: keeper, run: run) })
    }]
}

import Foundation
import Testing
import ToolKit
@testable import LanguageServerKit

/// A made-up project whose package has tests, with stand-ins for `xcodebuild -dumpPIF` and for Xcode's build service.
private final class Xcode: BuildSystem, @unchecked Sendable {
    let project: Project
    let app: AppFiles
    /// The app target's files, by name.
    var appFiles = ["A.swift", "B.swift"]
    /// Why the modules do not build.
    var broken: String?
    /// Why Xcode does not say what the targets hold.
    var fault: String?
    /// What `xcodebuild` says of a project it cannot open, though it ends well and writes a list.
    var unreadable: String?
    private let lock = NSLock()
    private var built: [[String]] = [], told: [[String: Any]] = [], lists: [String] = [], readings = 0

    init() {
        project = Project()
        project.write("app/App.xcodeproj/project.xcproj", "{}")
        app = AppFiles(project: project.app + "/App.xcodeproj", folder: project.top + "/home/app", platform: .iphone)
        try! app.prepare(program: "/made/up/xcsym-bsp")
    }

    /// What Xcode writes: the package's tests only when the package is listed beside the project, and some paths without
    /// the `/private` that macOS puts before `/var`.
    func dump(listing listed: String) -> Data {
        func target(_ id: String, _ more: [String: Any] = [:]) -> [String: Any] { ["type": "target", "contents": ["guid": id, "name": id].merging(more) { $1 }] }
        func project(_ more: [String: Any]) -> [String: Any] { ["type": "project", "contents": more] }
        let short = (self.project.core as NSString).standardizingPath
        return try! JSONSerialization.data(withJSONObject: [
            ["type": "workspace", "contents": ["name": "all"]],
            project(["guid": "P", "projectDirectory": self.project.app, "defaultConfigurationName": "Debug", "buildConfigurations": [["name": "Debug"], ["name": "Release"]]]),
            target("App"),
            project(["guid": "PACKAGE:core", "projectDirectory": short, "projectIsPackage": "true", "defaultConfigurationName": "Release"]),
            project(["guid": "PACKAGE:dep", "projectDirectory": app.packages + "/checkouts/dep", "projectIsPackage": "true"]),
            target("Core", ["dynamicTargetVariantGuid": "Core-dynamic"]), target("Core-dynamic"), target("Core-product"),
        ] + (listed.contains(self.project.core) ? [target("CoreTests")] : []), options: .withoutEscapingSlashes)
    }

    func run(_ argv: [String], _ timeout: TimeInterval) throws -> CommandResult {
        guard let at = argv.firstIndex(of: "-dumpPIF") else { return try project.run(argv, timeout) }
        let list = try String(contentsOfFile: argv[argv.firstIndex(of: "-workspace")! + 1] + "/contents.xcworkspacedata", encoding: .utf8)
        lock.withLock { lists.append(list) }
        if let unreadable {
            try Data(#"[{"type":"workspace","contents":{"name":"all","projects":[]}}]"#.utf8).write(to: URL(fileURLWithPath: argv[at + 1]))
            return CommandResult(status: 0, stdout: Data("Wrote PIF to all.json.\n".utf8), stderr: unreadable)
        }
        try dump(listing: list).write(to: URL(fileURLWithPath: argv[at + 1]))
        return CommandResult(status: 0)
    }
    /// What was listed for Xcode at each reading of the project.
    var listed: [String] { lock.withLock { lists } }

    func describe() async throws -> Described {
        lock.withLock { readings += 1 }
        if let fault { throw Refusal(fault) }
        var described = Described(), app = Described.Target(id: "App", name: "App"), core = Described.Target(id: "Core", name: "Core")
        for file in lock.withLock({ appFiles }) { app.files["\(project.app)/App/\(file)"] = "/App.build/\(file).o" }
        core.files["\(project.core)/Sources/A.swift"] = "/Core.build/A.o"
        described.targets = [app, core]
        described.connect(["App": ["Core-product"], "Core-product": ["Core-dynamic"]], variants: ["Core-dynamic": "Core"])
        return described
    }
    func arguments(of path: String, in target: String) async throws -> [String]? {
        path.contains(target == "App" ? "/App/" : "/Core/") ? ["-module-name", target, path] + (target == "App" ? ["-import-objc-header", "/x/Bridge.h"] : []) : nil
    }
    func prepare(_ targets: [String]) async throws -> String? { lock.withLock { built.append(targets); return broken } }
    func close() async {}

    /// How often the project was read, which targets' modules were built, and what the language server was told unasked.
    var reads: Int { lock.withLock { readings } }
    var notices: [String] { lock.withLock { told.compactMap { $0["method"] as? String } } }
    func add(_ file: String) { lock.withLock { appFiles.append(file) } }
    func server() -> BuildServer { BuildServer(app, with: self) { [self] message in lock.withLock { told.append(message) } } }
}

private func result(_ server: BuildServer, _ method: String, _ params: [String: Any] = [:]) async -> [String: Any]? { try? await server.answer(method, params).get() as? [String: Any] }
private func uris(_ items: Any?) -> [String] { (items as? [[String: Any]] ?? []).compactMap { $0["uri"] as? String } }

@Test func switchedOnTheServerIsToldAFolderOfItsOwnFirstAndOffNothingChanges() throws {
    let xcode = Xcode(), project = xcode.project
    var settings = Settings()
    settings.appFiles = false
    #expect(Opening(initialize(project.app), settings: settings, program: "/made/up/xcsym-bsp", run: xcode.run).app == nil)
    settings.appFiles = true
    settings.home = project.top + "/home"
    let opening = Opening(initialize(project.app), settings: settings, program: "/made/up/xcsym-bsp", run: xcode.run)
    let app = try #require(opening.app)
    #expect(app.project == project.app + "/App.xcodeproj")
    #expect(app.folder.hasPrefix(project.top + "/home/app-"))
    let folders = ((message(in: opening.frame)["params"] as? [String: Any])?["workspaceFolders"] as? [[String: Any]] ?? []).compactMap { path(at: $0["uri"]) }
    // The project's folder and the package it uses are not named: the package would be built a second time. Another one is.
    #expect(folders == [app.workspace, project.app + "/Packages/UI"])
    // The file that tells Apple's server what to start, in that folder and not in the project.
    let told = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: app.workspace + "/buildServer.json"))) as? [String: Any])
    #expect(told["argv"] as? [String] == ["/made/up/xcsym-bsp", app.project, app.folder, "mac"])
    #expect(!FileManager.default.fileExists(atPath: project.app + "/buildServer.json"))
    #expect(opening.watched == [project.app]) // the project's folder holds its packages
    // Only to say what would be done, nothing is written; and a folder with a workspace alone has no project to read.
    try FileManager.default.removeItem(atPath: project.top + "/home")
    #expect(Opening(initialize(project.app), settings: settings, program: nil, run: xcode.run).app != nil)
    #expect(!FileManager.default.fileExists(atPath: project.top + "/home"))
    try FileManager.default.moveItem(atPath: project.app + "/App.xcodeproj", toPath: project.app + "/App.xcworkspace")
    let none = Opening(initialize(project.app), settings: settings, program: nil, run: xcode.run)
    #expect(none.app == nil)
}

@Test func theBuildServerAnswersTheTargetsTheirFilesAndAFilesArguments() async throws {
    let xcode = Xcode(), server = xcode.server(), root = xcode.project.app
    let data = try #require(await result(server, "build/initialize")?["data"] as? [String: Any])
    #expect(data["indexStorePath"] as? String == xcode.app.store)
    #expect(data["prepareProvider"] as? Bool == true)
    let targets = try #require(await result(server, "workspace/buildTargets")?["targets"] as? [[String: Any]])
    #expect(targets.map { $0["displayName"] as? String } == ["App", "Core"])
    let app = try #require(targets[0]["id"] as? [String: Any]), core = try #require(targets[1]["id"] as? [String: Any])
    // Through the package's product, and the second form Xcode keeps of a package's target.
    #expect(uris(targets[0]["dependencies"]) == uris([core]))
    let items = try #require(await result(server, "buildTarget/sources", ["targets": [app]])?["items"] as? [[String: Any]])
    #expect(uris(items.first?["sources"]) == ["file://\(root)/App/A.swift", "file://\(root)/App/B.swift"])
    let asked: [String: Any] = ["target": app, "textDocument": ["uri": "file://\(root)/App/B.swift"], "language": "swift"]
    #expect((await result(server, "textDocument/sourceKitOptions", asked)?["compilerArguments"] as? [String])?.prefix(2) == ["-module-name", "App"])
    // With a bridging header the compiler's driver would crash on several files at once.
    #expect((await result(server, "textDocument/sourceKitOptions", asked)?["compilerArguments"] as? [String])?.last == "-disable-bridging-pch")
    // A file of another target, and a request this server has no answer to.
    #expect(await result(server, "textDocument/sourceKitOptions", asked.merging(["target": core]) { $1 }) == nil)
    guard case .failure = await server.answer("buildTarget/run", [:]) else { Issue.record("answered a request it does not know"); return }
}

@Test func modulesThatWereNotBuiltAreNeverCalledBuilt() async throws {
    let xcode = Xcode(), server = xcode.server()
    let ids = try #require(await result(server, "workspace/buildTargets")?["targets"] as? [[String: Any]]).compactMap { $0["id"] as? [String: Any] }
    xcode.broken = "/x/App/A.swift:3:1: cannot find 'b' in scope"
    guard case .failure = await server.answer("buildTarget/prepare", ["targets": [ids[0]]]) else { Issue.record("a build that failed was called done"); return }
    func prepared() -> [String: Any] { Record.read(xcode.app)["prepared"] as? [String: Any] ?? [:] }
    #expect(prepared()["ok"] as? Bool == false)
    #expect((prepared()["said"] as? String)?.contains("cannot find 'b' in scope") == true)
    #expect(xcode.notices.contains("build/logMessage"))
    // Another target that does build changes nothing for this one.
    xcode.broken = nil
    #expect(await result(server, "buildTarget/prepare", ["targets": [ids[1]]]) != nil)
    #expect(prepared()["ok"] as? Bool == false)
    #expect(await result(server, "buildTarget/prepare", ["targets": [ids[0]]]) != nil)
    #expect(prepared()["ok"] as? Bool == true)
}

@Test func aFileMadeBehindTheServerHasTheProjectReadAgainAndTheLanguageServerTold() async throws {
    let xcode = Xcode(), server = xcode.server(), root = xcode.project.app
    func sources() async throws -> [String] {
        let app = try #require((await result(server, "workspace/buildTargets")?["targets"] as? [[String: Any]])?.first?["id"] as? [String: Any])
        return uris((await result(server, "buildTarget/sources", ["targets": [app]])?["items"] as? [[String: Any]])?.first?["sources"])
    }
    #expect(try await sources().count == 2)
    // A change to a file the targets hold already has nothing read again.
    xcode.project.write("app/App/A.swift", "let a = 1")
    #expect(server.take(notice("\(root)/App/A.swift", 2)))
    _ = await result(server, "workspace/waitForBuildSystemUpdates")
    #expect(xcode.reads == 1)
    #expect(!xcode.notices.contains("buildTarget/didChange"))
    xcode.add("New.swift")
    #expect(server.take(notice("\(root)/App/New.swift", 1)))
    _ = await result(server, "workspace/waitForBuildSystemUpdates")
    #expect(try await sources().last == "file://\(root)/App/New.swift")
    #expect(xcode.notices.contains("buildTarget/didChange"))
    // Settings kept in a file of their own change how files are compiled, though the targets hold the same.
    #expect(server.take(notice("\(root)/App/App.xcconfig", 2)))
    _ = await result(server, "workspace/waitForBuildSystemUpdates")
    #expect(xcode.notices.filter { $0 == "buildTarget/didChange" }.count == 2)
    #expect(!server.take(frame(["jsonrpc": "2.0", "method": "build/exit"])))
}

@Test func aProjectThatCouldNotBeReadIsToldOnceItCan() async throws {
    let xcode = Xcode()
    xcode.fault = "a resolved file is required"
    let server = xcode.server()
    #expect((await result(server, "workspace/buildTargets")?["targets"] as? [Any])?.isEmpty == true)
    xcode.fault = nil
    #expect(server.take(notice(xcode.app.projectFiles[0], 2)))
    _ = await result(server, "workspace/waitForBuildSystemUpdates")
    // The language server keeps the empty list until it is told.
    #expect(xcode.notices.contains("buildTarget/didChange"))
    #expect((await result(server, "workspace/buildTargets")?["targets"] as? [Any])?.count == 2)
}

/// What the server logs of one run of the compiler.
private func logged(_ line: String) -> Data {
    frame(["jsonrpc": "2.0", "method": "window/logMessage", "params": ["type": 4, "logName": "SourceKit-LSP: Indexing", "message": "🟥🟩 " + line] as [String: Any]])
}
private func hear(_ stale: Stale, _ files: [String], in module: String = "App", of target: String? = nil, errorsIn bad: [String] = [], status: Int = 0, from begun: Double, to ended: Double, took: Double? = nil) {
    func said(_ line: String, _ now: Double) { stale.hear(logged(line), now: now) }
    said("Indexing " + files.joined(separator: ", ") + "\n🟥🟩 /usr/bin/swiftc -vfsoverlay /h/Build/Intermediates.noindex/App.build/Debug-iphoneos/\(target ?? module).build/all.yaml -module-name \(module) -index-file -target arm64-apple-ios18.0 -c", begun)
    for file in bad { said("\(file):3:1: error: cannot find 'later' in scope", ended) }
    said("Finished with exit code \(status) in \(took ?? ended - begun) seconds", ended)
}

@Test func aFileThatDidNotCompileIsReadAgainOnceAnotherHasChanged() throws {
    let xcode = Xcode(), stale = Stale(xcode.app, now: 50)
    hear(stale, ["/x/A.swift", "/x/B, C.swift"], errorsIn: ["/x/A.swift"], status: 1, from: 100, to: 101)
    #expect(stale.due(["/x/A.swift": 90, "/x/K.swift": 90]) == [])
    #expect(stale.due(["/x/A.swift": 90, "/x/K.swift": 110]) == ["/x/A.swift"])
    #expect(stale.due(["/x/A.swift": 90, "/x/K.swift": 110]) == []) // asked for already
    // It fails again, and then changes itself: the language server reads it again without this.
    hear(stale, ["/x/A.swift"], errorsIn: ["/x/A.swift"], status: 1, from: 111, to: 112)
    #expect(stale.due(["/x/A.swift": 120, "/x/K.swift": 120]) == [])
    // A run that failed without a word on any file.
    hear(stale, ["/x/D.swift", "/x/E.swift"], status: 1, from: 130, to: 131)
    #expect(stale.due(["/x/D.swift": 90, "/x/E.swift": 90, "/x/K.swift": 140]) == ["/x/D.swift", "/x/E.swift"])
}

@Test func issuesAreToldOfAnAppTargetsFilesToo() throws {
    let xcode = Xcode(), project = xcode.project
    for file in ["App/A.swift", "Packages/Core/Sources/A.swift"] { project.write("app/" + file, "let a = 1\n") }
    var settings = Settings()
    settings.appFiles = true
    settings.home = project.top + "/home"
    func ask(_ files: String...) throws -> String {
        try issues(in: files, settings: settings, directory: project.app, server: ["/usr/bin/perl", project.top + "/server.pl"], patience: 5, program: "/made/up/xcsym-bsp", run: xcode.run)
    }
    let app = try #require(AppFiles(roots: [project.app], settings: settings))
    project.answers("diagnostic", #""result":{"kind":"full","items":[{"range":{"start":{"line":0,"character":4}},"severity":1,"message":"Cannot find 'b'"}]}"#)
    // The app's file and the used package's in one question, of the project's index.
    #expect(try ask("App/A.swift", "Packages/Core/Sources/A.swift") == """
        App/A.swift: 1 issue
          1:5 error: Cannot find 'b'
        Packages/Core/Sources/A.swift: 1 issue
          1:5 error: Cannot find 'b'
        Checked with the build settings of \(app.project) for mac
        Code for another platform inside #if was not checked.
        """)
    let told = (project.messages.first?["params"] as? [String: Any])?["workspaceFolders"]
    #expect(uris(told) == ["file://" + app.workspace])
    // Modules that were not built are named beside the answer.
    Record.update(app) { $0["prepared"] = ["ok": false, "said": "/x/C.swift:1:1: cannot find 'c' in scope"] as [String: Any] }
    #expect(try ask("App/A.swift").contains("what a file imports may be old: /x/C.swift:1:1: cannot find 'c'"))
    // A project that Xcode does not describe is why its files are not checked.
    project.answers("_sourceKitOptions", #""result":{"kind":"fallback"}"#)
    Record.update(app) { $0["described"] = ["faults": ["xcodebuild did not describe it"]] }
    #expect { try ask("App/A.swift") } throws: { "\($0)" == "App/A.swift: not checked: xcodebuild did not describe it" }
}

@Test func aProjectOutsideTheSessionIsNotRead() throws {
    let xcode = Xcode(), project = xcode.project
    project.write("app/Packages/Core/Sources/A.swift", "let a = 1\n")
    var settings = Settings()
    settings.appFiles = true
    settings.home = project.top + "/home2"
    _ = try? issues(in: ["Packages/Core/Sources/A.swift"], settings: settings, directory: project.app, inside: [project.core], server: ["/usr/bin/perl", project.top + "/server.pl"], patience: 5,
                    program: "/made/up/xcsym-bsp", run: xcode.run)
    #expect(xcode.listed.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: settings.home))
}

/// Waits until it is so, ten seconds at most.
private func soon(_ isSo: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(10)
    while !isSo() { if Date() > end { return false }; usleep(10_000) }
    return true
}

/// A keeper on the made-up project, and what its record says.
private struct Kept {
    let xcode = Xcode(), settings: Settings, app: AppFiles
    init() {
        var settings = Settings()
        settings.appFiles = true
        settings.home = xcode.project.top + "/home3"
        (self.settings, app) = (settings, AppFiles(roots: [xcode.project.app], settings: settings)!)
    }
    func keeper(rest: TimeInterval = 60) -> Keeper {
        Keeper(xcode.project.app, settings: settings, server: ["/usr/bin/perl", xcode.project.top + "/server.pl"], program: "/made/up/xcsym-bsp", rest: rest, run: xcode.run) { _ in }!
    }
    var record: [String: Any] { Record.read(app) }
    var owed: [String: Double]? { record["owed"] as? [String: Double] }
    /// The files the server was told of.
    var told: [String] { xcode.project.messages.filter { ($0["method"] as? String)?.hasSuffix("didChangeWatchedFiles") == true }.flatMap { uris(($0["params"] as? [String: Any])?["changes"]) } }
    /// What `issues` says of files of the project, in the process of this keeper.
    func issues(_ files: String..., keeper: Keeper?) throws -> String {
        try LanguageServerKit.issues(in: files, settings: settings, directory: xcode.project.app, server: ["/usr/bin/perl", xcode.project.top + "/server.pl"], patience: 5,
                                     program: "/made/up/xcsym-bsp", keeper: keeper, run: xcode.run)
    }
    /// What the server that runs now was sent, by name: a new server begins the list anew.
    var sent: [String] { xcode.project.messages.compactMap { ($0["method"] as? String)?.components(separatedBy: "/").last } }
    func hears(_ method: String) -> Bool { soon { xcode.project.messages.contains { $0["method"] as? String == method } } }
}

@Test func theKeeperTellsOfAChangeAndOwesTheFileUntilItIsRead() throws {
    let kept = Kept(), project = kept.xcode.project, keeper = kept.keeper(), new = project.app + "/App/New.swift"
    keeper.start()
    #expect(kept.hears("workspace/synchronize"))
    #expect(kept.record["format"] as? Int == 1)
    #expect(kept.record["project"] as? String == project.app + "/App.xcodeproj")
    #expect(kept.record["indexStorePath"] as? String == kept.app.store)
    let one = try #require(kept.record["keeper"] as? [String: Any])
    #expect(one["pid"] as? Int == Int(getpid()))
    #expect(try abs(#require(one["since"] as? Double) - #require(processStart(getpid()))) < 0.001)
    #expect(keeper.here.now.record == KeptRecord(kept.record)) // this process's own tools need no file for it
    project.write("busy", "") // the server is reading
    project.write("app/App/New.swift", "let a = 1")
    #expect(soon { kept.told == ["file://" + new] })
    #expect(try abs(#require(kept.owed?[new]) - #require(changed(at: new))) < 0.001)
    #expect(keeper.here.now.record?.owed == kept.owed)
    project.remove("busy")
    #expect(soon { kept.owed == nil && keeper.here.now.record?.owed == [:] })
    // What no build reads is no change.
    project.write("app/.build/x/Made.swift", "let a = 1")
    project.write("app/App/Notes.md", "a")
    usleep(500_000)
    #expect(kept.told.count == 1)
    keeper.stop()
    #expect(kept.record["keeper"] == nil && keeper.here.now.record == nil)
    #expect(project.messages.last?["method"] as? String == "exit")
}

@Test func theKeepersServerAnswersForIssuesOnceItHasReadWhatChanged() throws {
    let kept = Kept(), project = kept.xcode.project, keeper = kept.keeper()
    for file in ["App/A.swift", "App/B.swift", "Packages/Core/Sources/A.swift"] { project.write("app/" + file, "let a = 1\n") }
    project.answers("diagnostic", #""result":{"kind":"full","items":[{"range":{"start":{"line":0,"character":4}},"severity":1,"message":"Cannot find 'b'"}]}"#)
    keeper.start()
    #expect(kept.hears("workspace/synchronize"))
    project.write("app/App/New.swift", "let a = 1")
    let said = try kept.issues("App/A.swift", "App/B.swift", "Packages/Core/Sources/A.swift", keeper: keeper)
    // The one server, told of the new file and waited for, and then one file at a time, each closed.
    let questions = ["didOpen", "_sourceKitOptions", "diagnostic", "didClose"]
    #expect(kept.sent.filter { $0 != "synchronize" } == ["initialize", "initialized", "didChangeWatchedFiles"] + questions + questions + questions)
    let change = kept.sent.firstIndex(of: "didChangeWatchedFiles") ?? 0, first = kept.sent.firstIndex(of: "didOpen") ?? 0
    #expect(kept.sent[change...first].contains("synchronize"))
    // Nothing that a server of its own would not be told, and the same answer.
    let options = (project.messages.first?["params"] as? [String: Any])?["initializationOptions"] as? NSDictionary
    keeper.stop()
    #expect(try kept.issues("App/A.swift", "App/B.swift", "Packages/Core/Sources/A.swift", keeper: keeper) == said)
    #expect(kept.sent.last == "exit" && options == (project.messages.first?["params"] as? [String: Any])?["initializationOptions"] as? NSDictionary)
}

@Test func issuesStartsAServerWhereTheKeepersDoesNotAnswer() throws {
    let kept = Kept(), project = kept.xcode.project, keeper = kept.keeper(rest: 0.2)
    project.write("app/App/A.swift", "let a = 1\n")
    project.write("app/Packages/UI/Sources/A.swift", "let a = 1\n")
    project.answers("diagnostic", #""result":{"items":[]}"#)
    keeper.start()
    #expect(kept.hears("exit")) // it rests
    #expect(try kept.issues("App/A.swift", keeper: keeper).hasPrefix("App/A.swift: no issues"))
    #expect(kept.sent.contains("diagnostic") && kept.sent.last == "exit")
    keeper.stop()

    // A package that the project does not use is in no index the keeper has.
    let other = kept.keeper()
    other.start()
    #expect(soon { other.here.now.record?.keeper != nil && kept.sent.last == "synchronize" })
    #expect(try kept.issues("Packages/UI/Sources/A.swift", keeper: other).contains("Checked for "))
    #expect(kept.sent.last == "exit")
    other.stop()
}

@Test func aQuestionToTheKeepersServerEndsWithItsPatienceOrTheCall() throws {
    let kept = Kept(), project = kept.xcode.project, keeper = kept.keeper()
    project.write("app/App/A.swift", "let a = 1\n")
    project.write("busy", "") // the index is not ready
    keeper.start()
    #expect(soon { keeper.here.now.record?.keeper != nil && kept.sent.last == "synchronize" })
    #expect { try kept.issues("App/A.swift", keeper: keeper) } throws: { "\($0)" == "the index was not ready after 5 seconds in \(kept.app.project). Ask again" }
    let begun = Date()
    #expect(throws: Refusal.self) {
        try Call.$isCancelled.withValue({ Date().timeIntervalSince(begun) > 0.5 }) { try kept.issues("App/A.swift", keeper: keeper) }
    }
    #expect(Date().timeIntervalSince(begun) < 3)
    project.remove("busy")
    keeper.stop()
    #expect(!kept.sent.contains("didOpen"))
}

@Test func oneKeepsACheckoutAndTheNextTakesOver() {
    let kept = Kept(), one = kept.keeper(), two = kept.keeper()
    one.start()
    #expect(kept.hears("workspace/synchronize"))
    two.start()
    usleep(300_000)
    #expect(kept.xcode.project.messages.filter { $0["method"] as? String == "initialize" }.count == 1)
    one.stop()
    #expect(soon { kept.record["keeper"] != nil })
    two.stop()
    #expect(kept.record["keeper"] == nil)
}

@Test func aServerWithNothingToDoIsEndedAndStartedAtTheNextChange() {
    let kept = Kept(), keeper = kept.keeper(rest: 0.2)
    keeper.start()
    #expect(kept.hears("exit"))
    #expect(kept.record["keeper"] != nil) // it still watches
    kept.xcode.project.remove("seen")
    kept.xcode.project.write("app/App/New.swift", "let a = 1")
    #expect(kept.hears("initialized"))
    keeper.stop()
}

@Test func aServerThatDiesWithAFileToReadIsStartedAgainByItself() {
    let kept = Kept(), project = kept.xcode.project, keeper = kept.keeper()
    keeper.start()
    #expect(kept.hears("workspace/synchronize"))
    project.write("dies", "")
    project.write("app/App/New.swift", "let a = 1")
    #expect(soon { kept.owed != nil })
    #expect(soon { kept.owed == nil && kept.record["keeper"] != nil })
    keeper.stop()
}

@Test func nobodyKeepsWhatIsNotSwitchedOn() {
    let project = Project()
    #expect(Keeper(project.app, settings: packagesOnly(), run: project.run, log: { _ in }) == nil)
    var settings = Settings(watch: false)
    settings.appFiles = true
    #expect(Keeper(project.app, settings: settings, run: project.run, log: { _ in }) == nil)
}

@Test func theFilesOfAnAppTargetAreAnsweredUnlessSwitchedOff() {
    #expect(Settings.read([:]).settings.appFiles)
    #expect(!Settings.read(["XCSYM_APP_FILES": "0"]).settings.appFiles)
}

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
        try! app.prepare(program: "/made/up/ios-build-server")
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
    var builds: [[String]] { lock.withLock { built } }
    var notices: [String] { lock.withLock { told.compactMap { $0["method"] as? String } } }
    func add(_ file: String) { lock.withLock { appFiles.append(file) } }
    func server() -> BuildServer { BuildServer(app, with: self) { [self] message in lock.withLock { told.append(message) } } }
}

private func result(_ server: BuildServer, _ method: String, _ params: [String: Any] = [:]) async -> [String: Any]? { try? await server.answer(method, params).get() as? [String: Any] }
private func uris(_ items: Any?) -> [String] { (items as? [[String: Any]] ?? []).compactMap { $0["uri"] as? String } }

@Test func aPackagesTestsAreReadByListingItBesideTheProject() throws {
    let xcode = Xcode()
    let read = try xcode.app.read(run: xcode.run)
    // Once to learn which local packages the project uses, and once with them listed; a package from elsewhere is not.
    #expect(xcode.listed.count == 2)
    #expect(xcode.listed.last?.contains("absolute:\(xcode.project.core)\"") == true)
    #expect(xcode.listed.last?.contains("checkouts/dep") == false)
    #expect(read.project.targets == ["App", "Core", "Core-product", "CoreTests"]) // and each package target once
    #expect(read.project.variants == ["Core-dynamic": "Core"])
    #expect(read.project.configuration == "Debug")
    // Known from then on, until the project changes.
    #expect(try xcode.app.localPackages(asking: true, run: xcode.run) == [xcode.project.core])
    _ = try xcode.app.read(run: xcode.run)
    #expect(xcode.listed.count == 3)
    xcode.project.write("app/App.xcodeproj/project.xcproj", "{ }")
    #expect(try xcode.app.localPackages(asking: false, run: xcode.run) == [])
    #expect(try xcode.app.localPackages(asking: true, run: xcode.run) == [xcode.project.core])
    // Nothing was written into the project.
    #expect(try FileManager.default.contentsOfDirectory(atPath: xcode.app.project) == ["project.xcproj"])
}

@Test func thePathsXcodeWritesAreSpelledAsOnDisk() throws {
    let project = Project(), root = project.top, short = (root as NSString).standardizingPath // without `/private`, for a folder that is there
    try #require(short != root)
    #expect(String(decoding: spelledAsOnDisk(Data(#"["\#(short)/a.swift","\#(short)","\#(short)y","\#(root)/b","$(SRCROOT)\#(short)"]"#.utf8), root: root), as: UTF8.self)
        == #"["\#(root)/a.swift","\#(root)","\#(short)y","\#(root)/b","$(SRCROOT)\#(short)"]"#)
}

@Test func aProjectWithoutDebugIsReadInItsDefaultConfiguration() throws {
    let written = Data(#"[{"type":"project","contents":{"guid":"P","defaultConfigurationName":"Store","buildConfigurations":[{"name":"Beta"},{"name":"Store"}]}}]"#.utf8)
    #expect(try XcodeProject(written).configuration == "Store")
    #expect(throws: Refusal.self) { try XcodeProject(Data("error".utf8)) }
}

@Test func switchedOnTheServerIsToldAFolderOfItsOwnFirstAndOffNothingChanges() throws {
    let xcode = Xcode(), project = xcode.project
    var settings = Settings()
    #expect(Opening(initialize(project.app), settings: settings, program: "/made/up/ios-build-server", run: xcode.run).app == nil)
    settings.appFiles = true
    settings.home = project.top + "/home"
    let opening = Opening(initialize(project.app), settings: settings, program: "/made/up/ios-build-server", run: xcode.run)
    let app = try #require(opening.app)
    #expect(app.project == project.app + "/App.xcodeproj")
    #expect(app.folder.hasPrefix(project.top + "/home/app-"))
    let folders = ((message(in: opening.frame)["params"] as? [String: Any])?["workspaceFolders"] as? [[String: Any]] ?? []).compactMap { path(at: $0["uri"]) }
    // The project's folder and the package it uses are not named: the package would be built a second time. Another one is.
    #expect(folders == [app.workspace, project.app + "/Packages/UI"])
    // The file that tells Apple's server what to start, in that folder and not in the project.
    let told = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: app.workspace + "/buildServer.json"))) as? [String: Any])
    #expect(told["argv"] as? [String] == ["/made/up/ios-build-server", app.project, app.folder, "mac"])
    #expect(!FileManager.default.fileExists(atPath: project.app + "/buildServer.json"))
    #expect(opening.watched == [project.app]) // the project's folder holds its packages
    // Only to say what would be done, nothing is written; and a folder with a workspace alone has no project to read.
    try FileManager.default.removeItem(atPath: project.top + "/home")
    #expect(Opening(initialize(project.app), settings: settings, program: nil, run: xcode.run).app != nil)
    #expect(!FileManager.default.fileExists(atPath: project.top + "/home"))
    try FileManager.default.moveItem(atPath: project.app + "/App.xcodeproj", toPath: project.app + "/App.xcworkspace")
    let none = Opening(initialize(project.app), settings: settings, program: nil, run: xcode.run)
    #expect(none.app == nil)
    #expect(none.faults.contains { $0.contains("IOS_LSP_APP_FILES") })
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

@Test func aTargetWithManyFilesIsToldInPartsThatAreBuiltAsOne() async throws {
    let xcode = Xcode()
    xcode.appFiles = (10..<30).map { "F\($0).swift" }
    let server = xcode.server()
    let targets = try #require(await result(server, "workspace/buildTargets")?["targets"] as? [[String: Any]]).filter { $0["displayName"] as? String == "App" }
    #expect(targets.count == 3)
    let ids = targets.compactMap { $0["id"] as? [String: Any] }
    let items = try #require(await result(server, "buildTarget/sources", ["targets": ids])?["items"] as? [[String: Any]])
    let files = items.map { uris($0["sources"]) }
    #expect(files.map(\.count) == [8, 8, 4])
    #expect(Set(files.joined()).count == 20)
    for id in ids { _ = await result(server, "buildTarget/prepare", ["targets": [id]]) }
    #expect(xcode.builds == [["App"], ["App"], ["App"]])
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

@Test func whyXcodeCannotOpenTheProjectIsToldThoughItEndsWell() throws {
    let xcode = Xcode()
    xcode.unreadable = "xcodebuild[1:2] Failed to load container at path: /x/App.xcodeproj, Error: \"The project is not a valid property list, and cannot be opened.\"\n"
        + "--- xcodebuild: WARNING: Unable to open project file '/x/App.xcodeproj'.\n"
    #expect { try xcode.app.read(run: xcode.run) } throws: { "\($0)".contains("not a valid property list") }
}

@Test func aFilePutThereWithADateFromBeforeItWasReadIsReadAgain() async throws {
    let xcode = Xcode(), root = xcode.project.app, a = root + "/App/A.swift", now = Date()
    func date(_ path: String, _ ago: TimeInterval) throws { try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-ago)], ofItemAtPath: path) }
    func read(_ entry: String, _ ago: TimeInterval) throws { // the index has an entry of that age
        xcode.project.write("home/app/index-store/v5/units/" + entry, "\0/App.build/" + entry.prefix { $0 != "-" } + "\0")
        try date(xcode.app.store + "/v5/units/" + entry, ago)
    }
    func entries(_ server: BuildServer) async throws -> [String?] {
        let app = try #require((await result(server, "workspace/buildTargets")?["targets"] as? [[String: Any]])?.first?["id"] as? [String: Any])
        let items = try #require(await result(server, "buildTarget/sources", ["targets": [app]])?["items"] as? [[String: Any]])
        return (items.first?["sources"] as? [[String: Any]] ?? []).map { ($0["data"] as? [String: Any])?["outputPath"] as? String }
    }
    for name in ["A", "B"] { xcode.project.write("app/App/\(name).swift", "let a = 1") }
    try read("A.swift.o-1ABC", 60)
    try read("B.swift.o-2ABC", -60)
    try date(a, 3600) // as `mv` and `cp -p` leave it: there since now, and dated an hour ago
    let server = xcode.server()
    #expect(try await entries(server) == ["/App.build/A.swift~1.o", "/App.build/B.swift.o"])
    // The same while the session runs.
    try read("A.swift~1.o-3ABC", 30)
    try date(a, 7200)
    #expect(server.take(notice(a, 2)))
    _ = await result(server, "workspace/waitForBuildSystemUpdates")
    #expect(try await entries(server) == ["/App.build/A.swift~2.o", "/App.build/B.swift.o"])
    // Read since, it is not read again.
    try read("A.swift~2.o-4ABC", -60)
    #expect(try await entries(xcode.server()) == ["/App.build/A.swift~2.o", "/App.build/B.swift.o"])
    // What it had before goes after a week, and the only entry of another file stays however old it is.
    for (entry, days) in [("A.swift.o-1ABC", 8.0), ("A.swift~1.o-3ABC", 6), ("B.swift.o-2ABC", 30)] { try read(entry, days * 86400) }
    _ = try await entries(xcode.server())
    #expect(try Set(FileManager.default.contentsOfDirectory(atPath: xcode.app.store + "/v5/units")) == ["A.swift~1.o-3ABC", "A.swift~2.o-4ABC", "B.swift.o-2ABC"])
}

@Test func aDateInTheFutureIsNoChange() throws {
    let project = Project()
    project.write("app/A.swift", "")
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(86400)], ofItemAtPath: project.app + "/A.swift")
    #expect(try #require(changed(at: project.app + "/A.swift")) < Date().timeIntervalSince1970 + 1)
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

@Test func aFileWrittenWhileTheCompilerReadItIsReadAgain() throws {
    let xcode = Xcode(), file = xcode.project.app + "/App/A.swift", stale = Stale(xcode.app)
    xcode.project.write("app/App/A.swift", "let a = 1")
    let written = try #require(changed(at: file))
    hear(stale, [file], from: written - 1, to: written + 1)
    #expect(stale.due([file: written]) == [file])
    hear(stale, [file], from: written + 2, to: written + 3)
    #expect(stale.due([file: written]) == [])
}

@Test func aFileThatFailsAgainWaitsForTheNextChange() {
    let xcode = Xcode(), stale = Stale(xcode.app, now: 50)
    hear(stale, ["/x/A.swift"], errorsIn: ["/x/A.swift"], status: 1, from: 100, to: 101)
    #expect(stale.due(["/x/A.swift": 90, "/x/K.swift": 110], looked: 110.1) == ["/x/A.swift"])
    // Read once the modules had been built for that change: it does not come from an older one.
    hear(stale, ["/x/A.swift"], errorsIn: ["/x/A.swift"], status: 1, from: 110.5, to: 111)
    #expect(stale.due(["/x/A.swift": 90, "/x/K.swift": 110], looked: 111.1) == [])
    #expect(stale.due(["/x/A.swift": 90, "/x/K.swift": 110.2], looked: 111.2) == ["/x/A.swift"])
}

@Test func aFileInTwoTargetsIsReadAgainUntilBothHaveReadItWell() throws {
    let xcode = Xcode(), stale = Stale(xcode.app, now: 50), times = ["/x/A.swift": 105.0]
    // Written while both read it. Then one of the two reads it again by itself, as its entry was older than the change.
    hear(stale, ["/x/A.swift"], in: "Tests", errorsIn: ["/x/A.swift"], status: 1, from: 100, to: 106)
    hear(stale, ["/x/A.swift"], in: "App", errorsIn: ["/x/A.swift"], status: 1, from: 101, to: 107)
    hear(stale, ["/x/A.swift"], in: "App", from: 110, to: 111)
    #expect(stale.due(times, asking: false) == ["/x/A.swift"])
    #expect(Stale(xcode.app, now: 105).due(times) == ["/x/A.swift"]) // another session's too
    hear(stale, ["/x/A.swift"], in: "Tests", from: 112, to: 113)
    #expect(stale.due(times) == [])
    #expect(Stale(xcode.app, now: 120).due(times) == [])
}

@Test func aFileWrittenJustBeforeItWasReadIsReadOnce() throws {
    let xcode = Xcode(), file = xcode.project.app + "/App/A.swift", stale = Stale(xcode.app)
    xcode.project.write("app/App/A.swift", "let a = 1")
    let written = try #require(changed(at: file))
    hear(stale, [file], from: written + 0.01, to: written + 0.2)
    #expect(stale.due([file: written]) == [])
    // The line that says it began was heard late: how long it took tells that the file was written after that.
    let other = Stale(xcode.app)
    hear(other, [file], from: written + 0.01, to: written + 0.2, took: 0.3)
    #expect(other.due([file: written]) == [file])
}

@Test func twoTargetsWhoseModulesHaveOneNameAreReadEachForItself() {
    let xcode = Xcode(), stale = Stale(xcode.app, now: 50)
    hear(stale, ["/x/A.swift"], errorsIn: ["/x/A.swift"], status: 1, from: 100, to: 103)
    hear(stale, ["/x/A.swift"], of: "AppDev", from: 102, to: 104)
    #expect(stale.due(["/x/A.swift": 101]) == ["/x/A.swift"])
}

@Test func aReadingThatFailedInOneSessionIsKnownToTheOthers() throws {
    let xcode = Xcode(), app = xcode.app, one = Stale(app, now: 50), two = Stale(app, now: 60)
    let times = ["/x/A.swift": 90.0, "/x/K.swift": 110.0]
    hear(one, ["/x/A.swift"], errorsIn: ["/x/A.swift"], status: 1, from: 100, to: 101)
    #expect(Stale(app, now: 105).due(times) == ["/x/A.swift"]) // one that started after the first had ended, say
    #expect(one.due(times) == ["/x/A.swift"])
    hear(one, ["/x/A.swift"], from: 111, to: 112)
    // The second still answers from the reading that failed; one that starts now does not.
    #expect(two.due(times) == ["/x/A.swift"])
    #expect(Stale(app, now: 120).due(times) == [])
    // Nor does one that has read the file by itself.
    let own = Stale(app, now: 60)
    hear(own, ["/x/A.swift"], from: 113, to: 114)
    #expect(own.due(times) == [])
}

@Test func aFileToReadAgainIsToldAsChangedAndGetsAnEntryOfItsOwnInTheIndex() async throws {
    let xcode = Xcode(), root = xcode.project.app, a = root + "/App/A.swift"
    xcode.project.write("app/App/A.swift", "later()")
    let stale = Stale(xcode.app), watch = Watch([root], stale: stale)
    let now = Date().timeIntervalSince1970
    hear(stale, [a], errorsIn: [a], status: 1, from: now, to: now + 1)
    xcode.project.write("app/App/B.swift", "func later() {}")
    let told = watch.look()
    #expect(watch.again { false } == nil) // the server has not read what changed yet
    let again = try #require(watch.again { true })
    #expect(watch.again { true } == nil)
    #expect(uris((message(in: told[0])["params"] as? [String: Any])?["changes"]) == ["file://\(root)/App/B.swift"])
    #expect(uris((message(in: again)["params"] as? [String: Any])?["changes"]) == ["file://" + a])

    let server = xcode.server()
    let app = try #require((await result(server, "workspace/buildTargets")?["targets"] as? [[String: Any]])?.first?["id"] as? [String: Any])
    func entries() async throws -> [String?] {
        let items = try #require(await result(server, "buildTarget/sources", ["targets": [app]])?["items"] as? [[String: Any]])
        return (items.first?["sources"] as? [[String: Any]] ?? []).map { ($0["data"] as? [String: Any])?["outputPath"] as? String }
    }
    #expect(try await entries() == ["/App.build/A.swift.o", "/App.build/B.swift.o"])
    #expect(server.take(notice(a, 2)))
    _ = await result(server, "workspace/waitForBuildSystemUpdates")
    #expect(try await entries() == ["/App.build/A.swift~1.o", "/App.build/B.swift.o"])
    #expect(xcode.notices == ["buildTarget/didChange"])
    #expect(xcode.reads == 1)
    // Another session of the folder does not use the same one. This one is told before it has read the project.
    let other = xcode.server()
    #expect(other.take(notice(a, 2)))
    _ = await result(other, "workspace/waitForBuildSystemUpdates")
    #expect((Record.read(xcode.app)["again"] as? [String: Int]) == [a: 2])
    #expect(xcode.reads == 2)
}

@Test func issuesAreToldOfAnAppTargetsFilesToo() throws {
    let xcode = Xcode(), project = xcode.project
    for file in ["App/A.swift", "Packages/Core/Sources/A.swift"] { project.write("app/" + file, "let a = 1\n") }
    var settings = Settings()
    settings.appFiles = true
    settings.home = project.top + "/home"
    func ask(_ files: String...) throws -> String {
        try issues(in: files, settings: settings, directory: project.app, server: ["/usr/bin/perl", project.top + "/server.pl"], patience: 5, program: "/made/up/ios-build-server", run: xcode.run)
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
                    program: "/made/up/ios-build-server", run: xcode.run)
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
        Keeper(xcode.project.app, settings: settings, server: ["/usr/bin/perl", xcode.project.top + "/server.pl"], program: "/made/up/ios-build-server", rest: rest, run: xcode.run) { _ in }!
    }
    var record: [String: Any] { Record.read(app) }
    var owed: [String: Double]? { record["owed"] as? [String: Double] }
    /// The files the server was told of.
    var told: [String] { xcode.project.messages.filter { ($0["method"] as? String)?.hasSuffix("didChangeWatchedFiles") == true }.flatMap { uris(($0["params"] as? [String: Any])?["changes"]) } }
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
    project.write("busy", "") // the server is reading
    project.write("app/App/New.swift", "let a = 1")
    #expect(soon { kept.told == ["file://" + new] })
    #expect(try abs(#require(kept.owed?[new]) - #require(changed(at: new))) < 0.001)
    project.remove("busy")
    #expect(soon { kept.owed == nil })
    // What no build reads is no change.
    project.write("app/.build/x/Made.swift", "let a = 1")
    project.write("app/App/Notes.md", "a")
    usleep(500_000)
    #expect(kept.told.count == 1)
    keeper.stop()
    #expect(kept.record["keeper"] == nil)
    #expect(project.messages.last?["method"] as? String == "exit")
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

@Test func theKeeperNamesNoPackageToTheServer() throws {
    // One that the project does not use would be indexed in its own folder.
    let kept = Kept(), keeper = kept.keeper()
    keeper.start()
    #expect(kept.hears("initialized"))
    let first = try #require(kept.xcode.project.messages.first)
    #expect(uris((first["params"] as? [String: Any])?["workspaceFolders"]) == [address(of: kept.app.workspace)])
    keeper.stop()
}

@Test func aFileIsOwedUntilAReadingThatItsOwnChangeSpoiledIsDoneAgain() {
    let kept = Kept(), project = kept.xcode.project, keeper = kept.keeper(), new = project.app + "/App/New.swift"
    keeper.start()
    #expect(kept.hears("workspace/synchronize"))
    project.write("busy", "")
    project.write("app/App/New.swift", "let a = 1")
    #expect(soon { kept.told.count == 1 })
    sleep(6) // The reading is a long one: it ends while the server is asked for the second time, after 5 seconds, whether it has read all.
    project.saysLast(logged("Indexing \(new)\n🟥🟩 /usr/bin/swiftc -c") + logged("Finished with exit code 0 in 60.0 seconds"))
    project.remove("busy")
    #expect(soon { kept.owed == nil })
    #expect(kept.told == ["file://" + new, "file://" + new])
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

@Test func aProjectThatGoesAndComesBackIsKeptAgain() throws {
    let kept = Kept(), project = kept.xcode.project, keeper = kept.keeper(), there = project.app + "/App.xcodeproj", away = project.top + "/aside"
    keeper.start()
    #expect(kept.hears("workspace/synchronize"))
    try FileManager.default.moveItem(atPath: there, toPath: away)
    #expect(soon { kept.record["keeper"] == nil }) // it does not claim what it cannot do
    project.remove("seen")
    try FileManager.default.moveItem(atPath: away, toPath: there)
    #expect(soon { kept.record["keeper"] != nil })
    project.write("app/App/New.swift", "let a = 1")
    #expect(soon { !kept.told.isEmpty })
    keeper.stop()
}

@Test func nobodyKeepsWhatIsNotSwitchedOn() {
    let project = Project()
    #expect(Keeper(project.app, settings: Settings(), run: project.run, log: { _ in }) == nil)
    var settings = Settings(watch: false)
    settings.appFiles = true
    #expect(Keeper(project.app, settings: settings, run: project.run, log: { _ in }) == nil)
}

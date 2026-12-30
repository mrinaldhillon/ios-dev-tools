import Foundation
import Testing
import ToolKit
@testable import LanguageServerKit

/// A stand-in for Xcode's tools: it says of a made-up project what `xcindex-test` prints, and writes down each run.
private final class Xcode: @unchecked Sendable {
    let project: Project
    let app: AppFiles
    /// The app target's files, by name.
    var appFiles = ["A.swift", "B.swift"]
    /// What the tool prints when it builds the modules.
    var built = "Preparing App\n"
    private let lock = NSLock()
    private var ran: [[String]] = [], told: [[String: Any]] = []

    init() {
        project = Project()
        app = AppFiles(project: project.app + "/App.xcodeproj", folder: project.top + "/home/app", platform: .iphone, scheme: nil)
        try! app.prepare(program: "/made/up/ios-lsp")
    }

    /// The project's folder as Xcode's tools write it: without the `/private` that macOS puts before `/var`.
    var short: String { (project.app as NSString).standardizingPath }
    var appTarget: String { short + "/App.xcodeproj/App-AB12" }
    let coreTarget = "PACKAGE:X1.MODULE:Core"

    /// What `xcindex-test` prints for the targets' names, their graph and their settings. The settings land in the middle of a line, as they do.
    var said: String {
        func entry(_ output: String, _ module: String, _ files: [String]) -> [String: Any] {
            ["outputFilePath": output, "swiftASTModuleName": module, "LanguageDialect": "Xcode.SourceCodeLanguage.Swift",
             "swiftASTCommandArguments": ["-module-name", module] + files + ["-module-cache-path", "\(short)/DerivedData/ModuleCache.noindex", "-Xcc", "-I\(short)/include", "-working-directory", short]]
        }
        let appPaths = appFiles.map { "\(short)/App/\($0)" }, corePath = "\(short)/Packages/Core/Sources/A.swift"
        let settings: [String: Any] = [
            appTarget: ["settings": Dictionary(uniqueKeysWithValues: appPaths.map { ($0, entry("/App.build/\(($0 as NSString).lastPathComponent).o", "App", appPaths)) })],
            coreTarget: ["settings": [corePath: entry("/Core.build/A.o", "Core", [corePath])]],
            "PACKAGE:X1": ["settings": ["\(short)/Packages/Core/Package.swift": ["outputFilePath": "", "swiftASTCommandArguments": ["-module-name", "manifest"]]]],
        ]
        let json = String(decoding: try! JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self)
        return """
            Resolve Package Graph
            note: Target dependency graph (4 targets)
                Target 'App' in project 'App'
                    ➜ Explicit dependency on target 'Core-product' in project 'Core'
                Target 'Core-product' in project 'Core'
                    ➜ Explicit dependency on target 'Core' in project 'Core'
                    ➜ Explicit dependency on target 'Core_Core' in project 'Core'
                Target 'Core' in project 'Core' (no dependencies)
                Target 'Core_Core' in project 'Core' (no dependencies)

            CreateBuildDescription
            --- App
            id: \(appTarget)
            blueprint: true
                \(short)/App/A.sw\(json)
            ift
            ========
            --- Core
            id: \(coreTarget)
            blueprint: true
            ========
            command succeeded in 0.04 seconds
            """
    }

    func run(_ argv: [String], _ timeout: TimeInterval) throws -> CommandResult {
        lock.withLock { ran.append(argv) }
        if argv.contains("xcodebuild") { return CommandResult(status: 0, stdout: Data(#"{"project":{"schemes":["Zed","App"]}}"#.utf8)) }
        return CommandResult(status: 0, stdout: Data((argv.contains("prepare") ? built : said).utf8))
    }

    /// How often the modules were built.
    var builds: Int { lock.withLock { ran.filter { $0.contains("prepare") }.count } }
    /// What the build server told the language server by itself.
    var notices: [String] { lock.withLock { told.compactMap { $0["method"] as? String } } }
    func server() -> BuildServer { BuildServer(app, run: run) { [self] message in lock.withLock { told.append(message) } } }
    var record: [String: Any] { Record.read(app) }
}

private func result(_ server: BuildServer, _ method: String, _ params: [String: Any] = [:]) -> [String: Any]? { try? server.answer(method, params).get() as? [String: Any] }
private func uris(_ items: Any?) -> [String] { (items as? [[String: Any]] ?? []).compactMap { $0["uri"] as? String } }

@Test func xcodesAnswerGivesEachTargetsFilesWithTheirArgumentsSpelledAsOnDisk() throws {
    let xcode = Xcode()
    let described = try Described(said: xcode.said, app: xcode.app)
    // The package's manifest has no place in the index, and is left to the package manager.
    #expect(described.targets.map(\.name) == ["App", "Core"])
    let app = try #require(described.targets.first), root = xcode.project.app
    #expect(app.files.keys.sorted() == ["\(root)/App/A.swift", "\(root)/App/B.swift"])
    let file = try #require(app.files["\(root)/App/A.swift"])
    #expect(file.output == "/App.build/A.swift.o")
    #expect(file.directory == root)
    // A cache of its own, and no path in Xcode's shorter spelling: the compiler would find one module at two paths.
    #expect(file.arguments == ["-module-name", "App", "\(root)/App/A.swift", "\(root)/App/B.swift", "-module-cache-path", xcode.app.modules, "-Xcc", "-I\(root)/include", "-working-directory", root])
    #expect(root != xcode.short)
}

@Test func aTargetDependsOnTheTargetsItReachesThroughAProduct() throws {
    let xcode = Xcode()
    let described = try Described(said: xcode.said, app: xcode.app)
    #expect(described.targets.map(\.dependencies) == [[xcode.coreTarget], []])
    #expect(described.faults.isEmpty)
    // Without the graph nothing is guessed, and what that costs is said.
    let bare = try Described(said: xcode.said.replacingOccurrences(of: "➜", with: ">").replacingOccurrences(of: "    Target '", with: "    T '"), app: xcode.app)
    #expect(bare.targets.map(\.dependencies) == [[], []])
    #expect(bare.faults.count == 1)
    #expect(throws: Refusal.self) { try Described(said: "Resolve Package Graph\nerror: no active scheme\n", app: xcode.app) }
}

@Test func aPathIsRespelledOnlyWhereItBegins() {
    let spelling = Spelling(of: ["/private/tmp"]) // macOS has this folder, and `/tmp` is a link to it
    #expect(spelling.real("/tmp/a/b.swift") == "/private/tmp/a/b.swift")
    #expect(spelling.real("-I/tmp/a") == "-I/private/tmp/a")
    #expect(spelling.real("-fmodule-map-file=/tmp/a/module.modulemap") == "-fmodule-map-file=/private/tmp/a/module.modulemap")
    #expect(spelling.real("/private/tmp/a") == "/private/tmp/a")
    #expect(spelling.real("/Users/x/tmp/a") == "/Users/x/tmp/a")
    #expect(spelling.real("/tmpfile") == "/tmpfile")
}

@Test func switchedOnTheServerIsToldAFolderOfItsOwnFirstAndOffNothingChanges() throws {
    let project = Project()
    var settings = Settings()
    #expect(Opening(initialize(project.app), settings: settings, program: "/made/up/ios-lsp", run: project.run).app == nil)
    settings.appFiles = true
    settings.home = project.top + "/home"
    settings.scheme = "App"
    let opening = Opening(initialize(project.app), settings: settings, program: "/made/up/ios-lsp", run: project.run)
    let app = try #require(opening.app)
    #expect(app.project == project.app + "/App.xcodeproj")
    #expect(app.folder.hasPrefix(project.top + "/home/app-"))
    let folders = ((message(in: opening.frame)["params"] as? [String: Any])?["workspaceFolders"] as? [[String: Any]] ?? []).compactMap { path(at: $0["uri"]) }
    #expect(folders.first == app.workspace)
    #expect(folders.contains(project.app) && folders.contains(project.core))
    // The file that tells Apple's server what to start, in that folder and not in the project.
    let told = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: app.workspace + "/buildServer.json"))) as? [String: Any])
    #expect(told["argv"] as? [String] == ["/made/up/ios-lsp", "build-server", app.project, app.folder, "mac", "App"])
    #expect(!FileManager.default.fileExists(atPath: project.app + "/buildServer.json"))
    #expect(opening.watched == [project.app]) // the project's folder holds its packages
    // Only to say what would be done, nothing is written; and a folder with a workspace alone has no project to read.
    try FileManager.default.removeItem(atPath: project.top + "/home")
    #expect(Opening(initialize(project.app), settings: settings, program: nil, run: project.run).app != nil)
    #expect(!FileManager.default.fileExists(atPath: project.top + "/home"))
    try FileManager.default.moveItem(atPath: project.app + "/App.xcodeproj", toPath: project.app + "/App.xcworkspace")
    let none = Opening(initialize(project.app), settings: settings, program: nil, run: project.run)
    #expect(none.app == nil)
    #expect(none.faults.contains { $0.contains("IOS_LSP_APP_FILES") })
}

@Test func theBuildServerAnswersTheTargetsTheirFilesAndAFilesArguments() throws {
    let xcode = Xcode(), server = xcode.server(), root = xcode.project.app
    let data = try #require(result(server, "build/initialize")?["data"] as? [String: Any])
    #expect(data["indexStorePath"] as? String == xcode.app.store)
    #expect(data["prepareProvider"] as? Bool == true)
    let targets = try #require(result(server, "workspace/buildTargets")?["targets"] as? [[String: Any]])
    #expect(targets.map { $0["displayName"] as? String } == ["App", "Core"])
    let app = try #require(targets[0]["id"] as? [String: Any]), core = try #require(targets[1]["id"] as? [String: Any])
    #expect(uris(targets[0]["dependencies"]) == uris([core]))
    let items = try #require(result(server, "buildTarget/sources", ["targets": [app]])?["items"] as? [[String: Any]])
    #expect(uris(items.first?["sources"]) == ["file://\(root)/App/A.swift", "file://\(root)/App/B.swift"])
    let asked: [String: Any] = ["target": app, "textDocument": ["uri": "file://\(root)/App/B.swift"], "language": "swift"]
    #expect((result(server, "textDocument/sourceKitOptions", asked)?["compilerArguments"] as? [String])?.prefix(2) == ["-module-name", "App"])
    // A file of another target, and a request this server has no answer to.
    #expect(result(server, "textDocument/sourceKitOptions", asked.merging(["target": core]) { $1 }) == nil)
    #expect(throws: Refusal.self) { try server.answer("buildTarget/run", [:]).get() }
    // The first scheme by name, where none is set.
    #expect((xcode.record["described"] as? [String: Any])?["scheme"] as? String == "App")
}

@Test func theModulesAreBuiltOnceForTheSameFilesAndAgainAfterAChange() throws {
    let xcode = Xcode(), server = xcode.server()
    xcode.project.write("app/App/A.swift", "let a = 1\n")
    #expect(result(server, "buildTarget/prepare") != nil)
    #expect(result(server, "buildTarget/prepare") != nil)
    #expect(xcode.builds == 1)
    #expect((xcode.record["prepared"] as? [String: Any])?["ok"] as? Bool == true)
    // Another session on the same checkout finds them built.
    #expect(result(xcode.server(), "buildTarget/prepare") != nil)
    #expect(xcode.builds == 1)
    xcode.project.write("app/App/A.swift", "let a = 22\n")
    #expect(result(server, "buildTarget/prepare") != nil)
    #expect(xcode.builds == 2)
}

@Test func modulesThatWereNotBuiltAreNeverCalledBuilt() throws {
    let xcode = Xcode(), server = xcode.server()
    xcode.built = "Preparing App\n/x/App/A.swift:3:1: error: cannot find 'b' in scope\nerror: unexpected service error: build aborted\n"
    #expect(throws: Refusal.self) { try server.answer("buildTarget/prepare", [:]).get() }
    let prepared = try #require(xcode.record["prepared"] as? [String: Any])
    #expect(prepared["ok"] as? Bool == false)
    #expect((prepared["said"] as? String)?.contains("cannot find 'b' in scope") == true)
    #expect(xcode.notices.contains("build/logMessage"))
    var settings = Settings()
    settings.appFiles = true
    settings.home = xcode.project.top + "/home"
    // The folder's name comes from the project's path, so `status` is asked of the record where this server wrote it.
    let told = status(of: xcode.project.app, settings: settings, faults: [], run: xcode.project.run)
    #expect(told.contains("app files: the targets of \(xcode.app.project)"))
    // The same files are not built again in this session; a later session tries once more.
    #expect(throws: Refusal.self) { try server.answer("buildTarget/prepare", [:]).get() }
    #expect(xcode.builds == 1)
    xcode.built = "Preparing App\n"
    #expect(result(xcode.server(), "buildTarget/prepare") != nil)
    #expect((xcode.record["prepared"] as? [String: Any])?["ok"] as? Bool == true)
}

@Test func aFileMadeBehindTheServerHasXcodeAskedAgainAndTheLanguageServerTold() throws {
    let xcode = Xcode(), server = xcode.server(), root = xcode.project.app
    let app = try #require((result(server, "workspace/buildTargets")?["targets"] as? [[String: Any]])?.first?["id"] as? [String: Any])
    func sources() -> [String] { uris((result(server, "buildTarget/sources", ["targets": [app]])?["items"] as? [[String: Any]])?.first?["sources"]) }
    // A change to a file the targets hold already asks Xcode nothing.
    #expect(server.take(notice("\(root)/App/A.swift", 2)))
    _ = result(server, "workspace/waitForBuildSystemUpdates")
    #expect(!xcode.notices.contains("buildTarget/didChange"))
    xcode.appFiles.append("New.swift")
    #expect(server.take(notice("\(root)/App/New.swift", 1)))
    _ = result(server, "workspace/waitForBuildSystemUpdates")
    #expect(sources().last == "file://\(root)/App/New.swift")
    #expect(xcode.notices.contains("buildTarget/didChange"))
    #expect(!server.take(frame(["jsonrpc": "2.0", "method": "build/exit"])))
}

public import Foundation
import SuiteVersion
public import ToolKit

/// The iOS SDK of the selected Xcode.
public struct SDK: Sendable, Equatable {
    public var path: String
    public var build: String
    public var version: String
    /// Where modules outside the SDK are found: the toolchain's Swift libraries, and the platform's
    /// test frameworks (Testing, XCTest, XCUIAutomation), which sit beside the SDK and not in it.
    public var includes: [String] = []
    public var frameworks: [String] = []

    public init(path: String, build: String, version: String, includes: [String] = [], frameworks: [String] = []) {
        self.path = path; self.build = build; self.version = version
        self.includes = includes; self.frameworks = frameworks
    }

    /// Declarations are read as an app that targets this SDK's own major release sees them.
    public var target: String { "arm64-apple-ios\(version.split(separator: ".").first ?? "0").0" }
}

private let xcrun = "/usr/bin/xcrun"

private func said(_ run: Runner, _ arguments: [String]) -> String? {
    guard let done = try? run([xcrun] + arguments, 30), done.status == 0 else { return nil }
    let text = done.text.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
}

/// The build number of the installed iOS SDK, or nil when no Xcode is selected.
public func installedSDKBuild(run: Runner) -> String? {
    said(run, ["--sdk", "iphoneos", "--show-sdk-build-version"])
}

/// The release of the installed iOS SDK, `27.3`, or nil when no Xcode is selected.
func installedSDKVersion(run: Runner) -> String? {
    said(run, ["--sdk", "iphoneos", "--show-sdk-version"])
}

/// The release of the selected Xcode's Swift, `6.4.4`, or nil when it is not known.
func installedSwift(run: Runner) -> String? {
    said(run, ["swift", "--version"])?.firstMatch(of: /Swift version ([0-9]+(?:\.[0-9]+)+)/).map { String($0.1) }
}

public func installedSDK(run: Runner) throws -> SDK {
    guard let path = said(run, ["--sdk", "iphoneos", "--show-sdk-path"]), let build = installedSDKBuild(run: run),
          let version = installedSDKVersion(run: run)
    else { throw Refusal("xcrun finds no iOS SDK: install Xcode, and select it with xcode-select") }
    var sdk = SDK(path: path, build: build, version: version)
    func directory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
    if let swift = said(run, ["--find", "swift"]) {
        let library = URL(fileURLWithPath: swift).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift")
        sdk.includes = [library.appendingPathComponent("iphoneos").path, library.path].filter(directory)
    }
    if let platform = said(run, ["--sdk", "iphoneos", "--show-sdk-platform-path"]) {
        sdk.frameworks = [platform + "/Developer/Library/Frameworks"].filter(directory)
    }
    return sdk
}

/// Every module the SDK and its platform offer: the frameworks, Swift's own libraries, the test frameworks.
public func modules(of sdk: SDK) -> [String] {
    func entries(_ directory: String, ending suffix: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [])
            .filter { $0.hasSuffix(suffix) }.map { String($0.dropLast(suffix.count)) }
    }
    let found = entries(sdk.path + "/System/Library/Frameworks", ending: ".framework")
        + entries(sdk.path + "/usr/lib/swift", ending: ".swiftmodule")
        + sdk.frameworks.flatMap { entries($0, ending: ".framework") }
    return Set(found).sorted()
}

/// The modules Apple split a framework into, each beside the framework's own: SwiftUI's View is
/// declared in SwiftUICore, and RealityKit's Entity in RealityFoundation. Apple's documentation shows it: it has
/// no page for SwiftUICore, and SwiftUICore's types are under SwiftUI. So a module without a page of its own is a
/// part of the framework that more than half of its types are documented under.
func parts(of database: Database, by documentation: Documented) throws -> [(module: String, part: String)] {
    var types: [String: Set<String>] = [:]
    for row in try database.rows("SELECT module, also, path FROM symbols WHERE instr(path, '/') = 0 "
        + "AND kind IN ('struct', 'class', 'enum', 'protocol', 'actor')") {
        guard let path = row["path"] as? String else { continue }
        for module in [row["module"], row["also"]].compactMap({ $0 as? String }) { types[module, default: []].insert(path.lowercased()) }
    }
    let frameworks = Dictionary(try database.rows("SELECT name FROM modules").compactMap { $0["name"] as? String }.map { ($0.lowercased(), $0) },
                                uniquingKeysWith: { first, _ in first })
    return types.keys.sorted().compactMap { module in
        guard let names = types[module], !documentation.frameworks.contains(module.lowercased()) else { return nil }
        var held: [String: Int] = [:]
        for name in names { for framework in documentation.homes[name] ?? [] { held[framework, default: 0] += 1 } }
        guard let most = held.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), most.value * 2 > names.count,
              let framework = frameworks[most.key], framework != module else { return nil }
        return (framework, module)
    }
}

/// The same on a Mac without Apple's documentation, from the SDK alone, which tells less: a module that a
/// framework's Swift interface passes on (`@_exported import`), and whose declarations it marks as moved out of
/// that framework. Swift's own libraries are no framework's part.
func parts(of sdk: SDK, among modules: Set<String>) -> [(module: String, part: String)] {
    func interface(_ module: String) -> Data? {
        let homes = [sdk.path + "/System/Library/Frameworks/\(module).framework/Modules", sdk.path + "/usr/lib/swift"]
            + sdk.frameworks.map { $0 + "/\(module).framework/Modules" }
        for home in homes {
            let directory = home + "/\(module).swiftmodule"
            let files = ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []).filter { $0.hasSuffix("-apple-ios.swiftinterface") }
            if let file = files.sorted().first { return try? Data(contentsOf: URL(fileURLWithPath: directory + "/" + file), options: .mappedIfSafe) }
        }
        return nil
    }
    var found: [(module: String, part: String)] = []
    for module in modules.sorted() {
        // A module's imports stand at the top of its interface.
        guard let head = interface(module)?.prefix(65536) else { continue }
        let passedOn = String(decoding: head, as: UTF8.self).split(separator: "\n").compactMap { line in
            (try? /@_exported (?:public )?import (\w+)/.prefixMatch(in: line)).map { String($0.1) }
        }
        for part in Set(passedOn).sorted() where part != module && modules.contains(part)
            && !FileManager.default.fileExists(atPath: sdk.path + "/usr/lib/swift/\(part).swiftmodule")
            && interface(part)?.range(of: Data("@_originallyDefinedIn(module: \"\(module)\", iOS".utf8)) != nil {
            found.append((module, part))
        }
    }
    return found
}

/// Writes one module's symbol graphs into a directory, and returns what the extractor said.
public typealias Extractor = @Sendable (_ module: String, _ sdk: SDK, _ into: URL) throws -> String

/// Apple's own extractor. It reads Objective-C frameworks too, through their module maps.
public let symbolGraphExtract: Extractor = { module, sdk, into in
    var argv = [xcrun, "swift", "symbolgraph-extract", "-module-name", module, "-target", sdk.target, "-sdk", sdk.path,
                "-minimum-access-level", "public", "-output-dir", into.path]
    argv += sdk.includes.flatMap { ["-I", $0] } + sdk.frameworks.flatMap { ["-F", $0] }
    let done = try SystemCommand.run(argv, timeout: 900)
    return done.stderr.isEmpty ? done.text : done.stderr
}

/// Where the indexes are kept: one file for each SDK build, for every project and client on this Mac.
public struct IndexHome: Sendable {
    public let directory: URL

    public init(directory: URL? = nil) {
        self.directory = directory ?? URL(fileURLWithPath: Self.cacheFolder(ProcessInfo.processInfo.environment).path)
    }

    public static func cacheFolder(_ environment: [String: String]) -> CacheFolder { CacheFolder("ios-docs", setting: "IOS_DOCS_HOME", in: environment) }

    public func file(for build: String) -> URL { directory.appendingPathComponent("sdk-\(build).sqlite") }

    /// The SDK builds that have an index, newest file first.
    public func builds() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("sdk-") && $0.pathExtension == "sqlite" }
            .sorted {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a > b
            }
            .map { String($0.deletingPathExtension().lastPathComponent.dropFirst(4)) }
    }
}

public struct BuildSummary: Sendable, Equatable {
    public var ok = 0, skipped = 0, failed = 0, declarations = 0
    public var failures: [String] = []
}

/// What the workers of a build share. Every use of it is under its lock.
private final class BuildState: @unchecked Sendable {
    let lock = NSLock()
    let database: Database
    var modules: ArraySlice<String>
    var summary = BuildSummary()
    var done = 0
    var told = 0
    var error: (any Error)?

    init(database: Database, modules: [String]) {
        self.database = database
        self.modules = modules[...]
    }

    func next() -> String? { lock.withLock { error == nil ? modules.popFirst() : nil } }

    func record(_ module: String, status: String, reason: String?, _ distilled: Distilled?) {
        lock.withLock {
            do {
                for item in distilled?.declarations ?? [] {
                    try database.run(
                        "INSERT INTO symbols(path, name, parent, kind, module, extends, decl, usr, ios, deprecated, dep_since, "
                            + "dep_obsoleted, dep_message, dep_renamed, doc, terms) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                        [item.path, item.name, item.parent, item.kind, item.module, item.extends, item.decl, item.usr, item.ios,
                         item.deprecated, item.since, item.obsoleted, item.message, item.renamed, item.doc, searchTerms(item.path)])
                }
                for (owner, members) in distilled?.inherited ?? [:] {
                    for usr in members {
                        try database.run("INSERT OR IGNORE INTO inherited(owner, module, usr) VALUES (?,?,?)", [owner.path, owner.module, usr])
                    }
                }
                let count = distilled?.declarations.count ?? 0
                try database.run("INSERT INTO modules(name, status, reason, declarations) VALUES (?,?,?,?)", [module, status, reason, count])
                switch status {
                case "ok": summary.ok += 1; summary.declarations += count
                case "skip": summary.skipped += 1
                default: summary.failed += 1; summary.failures.append("\(module): \(reason ?? "")")
                }
                done += 1
            } catch {
                self.error = error
            }
        }
    }
}

/// Builds the index for `sdk` from `modules`, and puts it in place only when it is whole.
/// An index of an earlier SDK is removed once the new one is there.
public func buildIndex(
    sdk: SDK, modules: [String], home: IndexHome, guides: Guides = Guides(), jobs: Int = 4, extract: @escaping Extractor = symbolGraphExtract,
    progress: @escaping @Sendable (String) -> Void = { _ in }
) throws -> BuildSummary {
    try FileManager.default.createDirectory(at: home.directory, withIntermediateDirectories: true)
    let building = home.directory.appendingPathComponent("building-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: building) }
    let database = try Database(path: building.path, readOnly: false)
    try database.execute("PRAGMA journal_mode = OFF; PRAGMA synchronous = OFF;" + schemaSQL + "BEGIN;")
    let state = BuildState(database: database, modules: modules)
    let total = modules.count

    DispatchQueue.concurrentPerform(iterations: max(1, min(jobs, total))) { _ in
        while let module = state.next() {
            do {
                // The graphs are removed as soon as they are read: SwiftUI's alone are 460 MB.
                let scratch = try ScratchDirectory()
                defer { scratch.remove() }
                let told = try extract(module, sdk, scratch.url)
                let graphs = ((try? FileManager.default.contentsOfDirectory(at: scratch.url, includingPropertiesForKeys: nil)) ?? [])
                    .filter { $0.lastPathComponent.hasSuffix(".symbols.json") }
                if graphs.isEmpty {
                    let first = told.split(separator: "\n").first.map(String.init) ?? "the extractor wrote no symbol graph"
                    let absent = ["no such module", "unable to find module", "couldn't load module"].contains { told.lowercased().contains($0) }
                    state.record(module, status: absent ? "skip" : "fail", reason: String(first.prefix(300)), nil)
                } else {
                    let distilled = try distil(graphs: graphs, module: module)
                    let empty = distilled.declarations.isEmpty && distilled.inherited.isEmpty
                    state.record(module, status: empty ? "skip" : "ok", reason: empty ? "it holds no public declaration" : nil, distilled)
                }
            } catch {
                state.record(module, status: "fail", reason: String("\(error)".prefix(300)), nil)
            }
            // Told once for each 25 modules, though several workers pass the mark together.
            let done = state.lock.withLock { () -> Int? in
                guard state.done % 25 == 0 || state.done == total, state.done > state.told else { return nil }
                state.told = state.done
                return state.done
            }
            if let done { progress("\(done) of \(total) modules") }
        }
    }
    if let error = state.error { throw error }

    try database.execute(overlaysSQL)
    state.summary.declarations = try database.rows("SELECT count(*) AS n FROM symbols")[0]["n"] as? Int ?? 0
    let split = try guides.documented().map { try parts(of: database, by: $0) } ?? parts(of: sdk, among: Set(modules))
    for (module, part) in split {
        try database.run("INSERT INTO parts(module, part) VALUES (?,?)", [module, part])
    }
    for (key, value) in [("schema", String(indexSchema)), ("sdk_build", sdk.build), ("sdk_version", sdk.version),
                         ("target", sdk.target), ("suite", suiteVersion)] {
        try database.run("INSERT INTO meta(key, value) VALUES (?,?)", [key, value])
    }
    try database.execute("COMMIT;" + indexesSQL)
    database.close()

    let place = home.file(for: sdk.build)
    try? FileManager.default.removeItem(at: place)
    try FileManager.default.moveItem(at: building, to: place)
    for old in home.builds() where old != sdk.build { try? FileManager.default.removeItem(at: home.file(for: old)) }
    return state.summary
}

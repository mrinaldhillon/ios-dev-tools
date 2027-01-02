import Foundation
import Testing
import ToolKit
@testable import LanguageServerKit

/// A folder of Swift packages with no Xcode project, and a keeper on it.
private struct Packages {
    let project = Project()
    var store: String { Self.store(of: project.core) }
    static func store(of package: String) -> String { package + "/.build/index-build/arm64-apple-macosx/debug/index/store" }

    func keeper(of folder: String, settings: Settings? = nil) throws -> Keeper {
        try #require(Keeper(folder, settings: settings ?? project.settings(), server: ["/usr/bin/perl", project.top + "/server.pl"], program: "/made/up/xcsym-bsp", run: project.run) { _ in })
    }
    /// What another process may rely on, by the package's folder.
    func record(of package: String) -> KeptRecord? { KeptRecord.all(in: project.top + "/home").map(\.record).first { $0.project == package + "/Package.swift" } }
    /// As Apple's server does once it has read the first file.
    func makeStore(of package: String) { project.make(String(Self.store(of: package).dropFirst(project.top.count + 1)) + "/v5/units") }
    var named: [String] {
        let folders = (project.messages.first?["params"] as? [String: Any])?["workspaceFolders"] as? [[String: Any]] ?? []
        return folders.compactMap { path(at: $0["uri"]) }
    }
}

private func soon(_ isSo: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(10)
    while !isSo() { if Date() > end { return false }; usleep(10_000) }
    return true
}

@Test func aPackagesIndexIsKeptWhereApplesServerWritesIt() throws {
    let packages = Packages(), project = packages.project, core = project.core, keeper = try packages.keeper(of: core)
    defer { keeper.stop() }
    project.write("app/Packages/Core/Sources/A.swift", "let a = 1\n")
    #expect(Keeper.keeps(core, settings: project.settings()))
    keeper.start()
    // A first index can take minutes and gigabytes: none is made before somebody asks.
    usleep(300_000)
    #expect(project.seen.isEmpty && keeper.here.now.building.isEmpty)
    project.write("busy", "")
    keeper.here.ask(for: core)
    #expect(keeper.here.now.building == [core])
    #expect(soon { !packages.named.isEmpty })
    #expect(packages.named == [core])
    #expect(packages.record(of: core) == nil) // there is no index yet
    packages.makeStore(of: core)
    project.remove("busy")
    #expect(soon { keeper.here.now.building.isEmpty })
    #expect(packages.record(of: core)?.isKept == true)
    #expect(packages.record(of: core)?.indexStorePath == packages.store)
    // A change is owed until the server has read it, and told of.
    project.write("busy", "")
    project.write("app/Packages/Core/Sources/A.swift", "let a = 22\n")
    #expect(soon { packages.record(of: core)?.owed.keys.sorted() == [core + "/Sources/A.swift"] })
    project.remove("busy")
    #expect(soon { packages.record(of: core)?.owed == [:] })
    keeper.stop()
    #expect(packages.record(of: core)?.isKept == false)
    // Nothing of this program's own is in the package.
    #expect(Set(try FileManager.default.subpathsOfDirectory(atPath: core).filter { !$0.hasPrefix(".build") }) == ["Package.swift", "Sources", "Sources/A.swift"])
}

@Test func thePackagesOfARepositoryAreKeptTogetherAndEachHasItsRecord() throws {
    let packages = Packages(), project = packages.project, ui = project.app + "/Packages/UI"
    // Outside a repository a folder can hold anything: only its own package is kept.
    #expect(!Keeper.keeps(project.app, settings: project.settings()))
    project.write("app/.gitignore", ".build/\nDerivedData/\n")
    project.git("init", "-q")
    #expect(Keeper.keeps(project.app, settings: project.settings()))
    for package in [project.core, ui] { packages.makeStore(of: package) }
    let keeper = try packages.keeper(of: project.app)
    defer { keeper.stop() }
    keeper.start()
    #expect(soon { [project.core, ui].allSatisfy { packages.record(of: $0)?.isKept == true } })
    #expect(packages.named == [project.core, ui])
    #expect(keeper.here.now.records.map(\.project) == [project.core + "/Package.swift", ui + "/Package.swift"])
    // What another process keeps already stays that one's to tell of.
    var other = try #require(packages.record(of: ui))
    other.keeper = KeptRecord.Keeper(pid: getppid(), since: processStart(getppid()) ?? 0)
    let file = try #require(KeptRecord.all(in: project.top + "/home").first { $0.record.project == other.project }).file
    Record.update(file) { other.write(into: &$0) }
    keeper.stop()
    #expect(packages.record(of: ui)?.keeper == other.keeper)
}

@Test func onlyThePackageThatIsAskedAboutIsIndexedAndAnotherSessionCanAskForAnother() throws {
    let packages = Packages(), project = packages.project, ui = project.app + "/Packages/UI"
    project.write("app/.gitignore", ".build/\nDerivedData/\n")
    project.git("init", "-q")
    let keeper = try packages.keeper(of: project.app), other = Packages(), theirs = try #require(Keeper(
        project.app, settings: project.settings(), server: ["/usr/bin/perl", other.project.top + "/server.pl"], run: other.project.run) { _ in })
    defer { keeper.stop(); theirs.stop() }
    keeper.start()
    theirs.start()
    project.write("busy", "")
    keeper.here.ask(for: project.core)
    #expect(soon { packages.named == [project.core] })
    packages.makeStore(of: project.core)
    project.remove("busy")
    #expect(soon { packages.record(of: project.core)?.isKept == true && keeper.here.now.building.isEmpty })
    theirs.here.ask(for: ui)
    #expect(soon { other.named == [ui] })
    // The folder is asked about: what the other session keeps stays that one's until it ends.
    keeper.here.ask(for: project.app)
    #expect(soon { keeper.here.now.building.isEmpty })
    #expect(packages.named == [project.core])
    packages.makeStore(of: ui)
    theirs.stop()
    #expect(soon { packages.named == [project.core, ui] })
    #expect(soon { packages.record(of: ui)?.isKept == true })
}

@Test func aPackageWhoseDependenciesAreNotResolvedIsLeftOutUntilTheyAre() throws {
    let packages = Packages(), project = packages.project, core = project.core
    project.unresolved = "error: a resolved file is required when automatic dependency resolution is disabled"
    let keeper = try packages.keeper(of: core)
    defer { keeper.stop() }
    keeper.start()
    keeper.here.ask(for: core)
    // Apple's server would write the versions it picks into the package. So none is started, and why is told.
    #expect(soon { keeper.here.now.fault?.contains("swift package --package-path \(core) resolve") == true })
    #expect(project.seen.isEmpty && keeper.here.now.building.isEmpty)
    #expect(status(of: core, settings: project.settings(), faults: [], run: project.run).contains("swift package --package-path \(core) resolve"))
    project.unresolved = nil
    project.write("app/Packages/Core/Package.resolved", "{}")
    #expect(soon { packages.named == [core] })
    #expect(soon { keeper.here.now.fault == nil })
}

@Test func theKeepersServerAnswersForAPackagesIssues() throws {
    let packages = Packages(), project = packages.project, core = project.core, keeper = try packages.keeper(of: core)
    defer { keeper.stop() }
    project.write("app/Packages/Core/Sources/A.swift", "let a = 1\n")
    project.answers("diagnostic", #""result":{"items":[]}"#)
    func ask(_ settings: Settings) throws -> String {
        try diagnostics(in: ["Sources/A.swift"], settings: settings, directory: core, server: ["/usr/bin/perl", project.top + "/server.pl"], patience: 5, keeper: keeper, run: project.run)
    }
    keeper.start()
    keeper.here.ask(for: core)
    #expect(soon { project.messages.contains { $0["method"] as? String == "workspace/synchronize" } })
    #expect(try ask(project.settings()) == "Sources/A.swift: no issues\nChecked for this Mac\nCode for another platform inside #if was not checked.")
    // The server that runs was asked, and has not ended: a new one begins the list anew.
    #expect(project.messages.contains { $0["method"] as? String == "textDocument/diagnostic" } && !project.messages.contains { $0["method"] as? String == "shutdown" })
    // For another platform one of its own is started.
    #expect(try ask(project.settings(platform: .iphone)).contains("Checked for arm64-apple-ios27.3"))
    #expect(project.messages.contains { $0["method"] as? String == "shutdown" })
}

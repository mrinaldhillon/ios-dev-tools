import Foundation
import Testing
@testable import LanguageServerKit
@testable import SymbolKit

/// Packages that Xcode never opened: their own indexes answer, whether a session's server keeps them or `swift build` wrote them.
@Suite("Packages without Xcode")
struct PackageIndexTests {
    private struct Lab: Sendable {
        let top: URL
        var kept: String { top.path + "/kept" }

        init() throws {
            top = FixtureBuilder.temporaryRoot.resolvingSymlinksInPath().appendingPathComponent("xcsym-packages-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: top, withIntermediateDirectories: true)
        }

        func write(_ path: String, _ text: String) throws {
            let file = top.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        func store(_ package: String) -> String { "\(top.path)/\(package)/.build/index-build/arm64-apple-macosx/debug/index/store" }

        /// A package with one file that declares and uses `name`.
        func package(_ package: String, declaring name: String, isIndexed: Bool = true) throws {
            try write("\(package)/Package.swift", "// swift-tools-version: 6.0\n")
            try write("\(package)/Sources/\(name).swift", "struct \(name) {}\nlet one\(name) = \(name)()\n")
            guard isIndexed else { return }
            let compiled = runCommand("/usr/bin/xcrun", args: [
                "swiftc", "-c", "-parse-as-library", "\(top.path)/\(package)/Sources/\(name).swift", "-module-name", "M\(name)",
                "-o", "\(top.path)/\(name).o", "-index-store-path", store(package)
            ])
            try #require(compiled != nil)
        }

        /// The record of a package's index that this process keeps.
        func record(_ package: String, owing files: [String] = []) -> KeptRecord {
            var record = KeptRecord(project: "\(top.path)/\(package)/Package.swift", indexStorePath: store(package))
            record.keeper = .thisProcess
            record.owed = Dictionary(uniqueKeysWithValues: files.map { ("\(top.path)/\(package)/\($0)", Date().timeIntervalSince1970) })
            return record
        }

        func ask(_ tool: String, _ name: String = "", in folder: String, here: KeptHere? = nil, patience: Duration = .milliseconds(100)) async -> String {
            let processor = RequestProcessor(keptFolder: kept, patience: patience, here: here)
            return await StalenessTests.text(Dispatcher.handle(name: tool, arguments: ["symbolName": name, "projectPath": top.path + "/" + folder], processor: processor))
        }
        /// A call that names no project, in a session started in `folder` that works in `current` now.
        func askInSession(_ tool: String, _ name: String = "", of folder: String, now current: String? = nil, here: KeptHere? = nil) async -> String {
            let processor = RequestProcessor(keptFolder: kept, here: here, sessionDirectory: top.path + "/" + folder)
            return await StalenessTests.text(Dispatcher.handle(
                name: tool, arguments: ["symbolName": name], folder: current.map { top.path + "/" + $0 }, processor: processor))
        }
        func remove() { try? FileManager.default.removeItem(at: top) }
    }

    @Test("a package's own index answers alone, and the packages of one folder together")
    func answersAlone() async throws {
        let lab = try Lab()
        defer { lab.remove() }
        try lab.package("repo/One", declaring: "First")
        try lab.package("repo/Two", declaring: "Second")
        #expect(await lab.ask("find_symbol", "First", in: "repo/One").contains("One/Sources/First.swift:1"))
        for name in ["First", "Second"] {
            let text = await lab.ask("find_references", name, in: "repo")
            #expect(text.contains("Sources/\(name).swift:1:") && text.contains("Sources/\(name).swift:2:"), "\(text)")
        }
    }

    @Test("a file that the keeper owes is named as one of the package's own index, from either package")
    func namesWhatIsOwed() async throws {
        let lab = try Lab(), here = KeptHere()
        defer { lab.remove() }
        try lab.package("repo/One", declaring: "First")
        try lab.package("repo/Two", declaring: "Second")
        here.tell([lab.record("repo/One"), lab.record("repo/Two", owing: ["Sources/Second.swift"])])
        let owed = await lab.ask("find_references", "Second", in: "repo", here: here)
        #expect(owed.contains("\(Dispatcher.staleHeader), in a package's own index: Second.swift"), "\(owed)")
        let read = await lab.ask("find_references", "First", in: "repo", here: here)
        #expect(read.contains("First.swift:2:") && !read.contains(Dispatcher.staleHeader))
    }

    @Test("status says which index answers")
    func statusNamesTheIndex() async throws {
        let lab = try Lab(), here = KeptHere()
        defer { lab.remove() }
        try lab.package("Kit", declaring: "First")
        #expect(await lab.ask("status", in: "Kit").hasPrefix("Answers come from: a package's own index\n"))
        here.tell([lab.record("Kit")])
        let kept = await lab.ask("status", in: "Kit", here: here)
        #expect(kept.hasPrefix("Answers come from: the kept index of a package\n") && kept.contains("kept up to date by a language server"))
    }

    @Test("a folder with nothing to index is told what it lacks, in words that fit it")
    func saysWhatIsMissing() async throws {
        let lab = try Lab(), here = KeptHere()
        defer { lab.remove() }
        try lab.package("Kit", declaring: "First", isIndexed: false)
        try lab.write("docs/a.md", "")
        let none = await lab.ask("find_symbol", "First", in: "Kit")
        #expect(none.contains("The package Kit is not indexed yet") && none.contains("swift build") && !none.contains("Xcode"), "\(none)")
        let nothing = await lab.ask("find_symbol", "First", in: "docs")
        #expect(nothing.contains("no Xcode project and no Swift package in \(lab.top.path)/docs"), "\(nothing)")
        // Of the session's own folder, why it has none.
        here.tell([], fault: "run this")
        #expect(await lab.askInSession("find_symbol", "First", of: "Kit", here: here).contains("run this"))
    }

    @Test("the first question about a package starts its index, answers what it can, and says to ask again; status starts nothing")
    func startsTheFirstIndex() async throws {
        let lab = try Lab(), here = KeptHere()
        defer { lab.remove() }
        try lab.package("Kit", declaring: "First", isIndexed: false)
        here.begin(in: real(lab.top.path + "/Kit")) {}
        let status = await lab.ask("status", in: "Kit", here: here)
        #expect(!status.hasPrefix("Error") && status.contains("not indexed yet: the first question about it") && here.now.building.isEmpty, "\(status)")
        let first = await lab.ask("find_symbol", "First", in: "Kit", here: here)
        #expect(!first.hasPrefix("Error") && first.contains("Ask again") && first.contains("'First' stands in 1 Swift file: Sources/First.swift"), "\(first)")
        #expect(here.now.building == [real(lab.top.path + "/Kit")])
        #expect(await lab.ask("status", in: "Kit", here: here).contains("is being built"))
        // A part of the index is there.
        try lab.package("Kit", declaring: "First")
        here.tell([lab.record("Kit")])
        let part = await lab.ask("find_symbol", "First", in: "Kit", here: here)
        #expect(part.contains("Sources/First.swift:1") && part.contains("is still being built"), "\(part)")
        here.settle([real(lab.top.path + "/Kit")])
        let whole = await lab.ask("find_symbol", "First", in: "Kit", here: here)
        #expect(whole.contains("Sources/First.swift:1") && !whole.contains("being built"), "\(whole)")
    }

    @Test("a first index that is ready within the wait is answered from at once")
    func waitsForASmallIndex() async throws {
        let lab = try Lab(), here = KeptHere()
        defer { lab.remove() }
        try lab.package("Kit", declaring: "First", isIndexed: false)
        let kit = real(lab.top.path + "/Kit"), record = lab.record("Kit")
        here.begin(in: kit) {
            Task.detached {
                try? lab.package("Kit", declaring: "First")
                here.tell([record])
                here.settle([kit])
            }
        }
        let answer = await lab.ask("find_references", "First", in: "Kit", here: here, patience: .seconds(20))
        #expect(answer.contains("First.swift:2:") && !answer.contains("being built"), "\(answer)")
    }

    // MARK: - A call that names no project

    @Test("without projectPath a call is about the session's project: its package, or the packages in it")
    func asksTheSessionsProject() async throws {
        let lab = try Lab()
        defer { lab.remove() }
        try lab.package("repo/One", declaring: "First")
        try lab.package("repo/Two", declaring: "Second")
        #expect(runCommand("/usr/bin/git", args: ["init", "-q", lab.top.path + "/repo"]) != nil)
        #expect(await lab.askInSession("find_symbol", "First", of: "repo/One").contains("One/Sources/First.swift:1"))
        #expect(await lab.askInSession("find_references", "Second", of: "repo").contains("Second.swift:2:"))
        #expect(await lab.askInSession("status", of: "repo").contains("Every Swift file under the project has an index unit."))
    }

    @Test("a session that entered a git worktree asks about the project there, at the place in it where it was started")
    func asksTheWorktreeThatTheSessionEntered() async throws {
        let lab = try Lab()
        defer { lab.remove() }
        try lab.package("repo/kit", declaring: "First")
        let git = ["-C", lab.top.path + "/repo", "-c", "user.name=t", "-c", "user.email=t@example.com"]
        #expect(runCommand("/usr/bin/git", args: ["init", "-q", lab.top.path + "/repo"]) != nil)
        try lab.write("repo/.gitignore", ".build\n")
        for arguments in [["add", "."], ["commit", "-qm", "a"], ["worktree", "add", "-q", ".claude/worktrees/side"]] {
            #expect(runCommand("/usr/bin/git", args: git + arguments) != nil)
        }
        let side = "repo/.claude/worktrees/side"
        let bare = await lab.askInSession("find_symbol", "First", of: "repo/kit", now: side)
        #expect(bare.contains("The package kit is not indexed") && bare.contains("\(lab.top.path)/\(side)/kit now") && bare.contains("\(lab.top.path)/repo/kit as projectPath"), "\(bare)")
        try lab.package(side + "/kit", declaring: "First")
        #expect(await lab.askInSession("find_symbol", "First", of: "repo/kit", now: side).contains(side + "/kit/Sources/First.swift:1"))
        // Any other folder that the client names is no reason to leave the session's project.
        #expect(await lab.askInSession("find_symbol", "First", of: "repo/kit", now: "repo").contains("repo/kit/Sources/First.swift:1"))
    }

    @Test("an Xcode project below the session's folder or above it is the session's; of several none is taken")
    func findsTheSessionsXcodeProject() async throws {
        let lab = try Lab()
        defer { lab.remove() }
        // The name is in no DerivedData folder, so the refusal tells which project was asked for.
        let name = "XcsymProbe\(UUID().uuidString.prefix(8))"
        try lab.write("repo/ios/\(name).xcodeproj/project.pbxproj", "")
        try lab.write("repo/ios/Sources/A.swift", "")
        for folder in ["repo", "repo/ios", "repo/ios/Sources"] {
            #expect(await lab.askInSession("find_symbol", "A", of: folder).contains("No DerivedData folder found for '\(name)'"), "\(folder)")
        }
        try lab.write("repo/mac/Other.xcodeproj/project.pbxproj", "")
        let several = await lab.askInSession("find_symbol", "A", of: "repo")
        #expect(several.contains("several projects") && several.contains("repo/ios/\(name).xcodeproj") && several.contains("repo/mac/Other.xcodeproj"), "\(several)")
        try lab.write("docs/a.md", "")
        #expect(await lab.askInSession("find_symbol", "A", of: "docs").contains("no Xcode project and no Swift package in \(lab.top.path)/docs"))
    }
}

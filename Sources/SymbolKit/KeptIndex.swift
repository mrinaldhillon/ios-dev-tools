import Foundation
import LanguageServerKit

/// An index of an Xcode project or of Swift packages that a session's `xcsym mcp`
/// keeps up to date with a language server of its own (`Keeper`), whether or not
/// Xcode is open. Reading it starts no program for it and writes nothing below its
/// folder.
///
/// Found through the keeper's records (`KeptRecord`), one for each package, or each
/// checkout and platform. The rules for a reader stand in docs/design/xcsym.md. In the
/// process that keeps the index the records are in memory (`KeptHere`), and no file is read.
struct KeptIndex {
    /// One of a project, and one of each package.
    let storePaths: [String]
    let isOfPackages: Bool
    /// Whether its keeper lives: a file that changed is then read within seconds.
    let isKept: Bool
    /// The files (canonical paths) the keeper still has to read. An entry of one
    /// can hold old text and be newer than the file. Empty without a keeper.
    let owed: Set<String>
    /// Of this process's own index: which word of its keeper's this is.
    var turn: Int?

    /// The index kept for the project in the folder `root`: of several (one a
    /// platform) the one with a living keeper, else the one written last. Without
    /// one, those kept of `packages`, the folders of the packages in `root`.
    ///
    /// The state names the `.xcodeproj`, and a caller can ask for the workspace
    /// beside it or for the folder. So the folder decides, and only where it holds
    /// several projects must the asked path be the kept one.
    static func find(projectPath: String?, root: String, packages: @autoclosure () -> [String] = [], in folder: String, here: KeptHere? = nil) -> KeptIndex? {
        let root = IndexQuerier.canonical(root)
        func isForProject(_ record: KeptRecord) -> Bool {
            let project = IndexQuerier.canonical(record.project)
            guard !isPackage(record), (project as NSString).deletingLastPathComponent == root else { return false }
            let projects = ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).filter { $0.hasSuffix(".xcodeproj") }
            return projects.count < 2 || projectPath.map(IndexQuerier.canonical) == project
        }
        func isPackage(_ record: KeptRecord) -> Bool { record.project.hasSuffix("/Package.swift") }
        func best(of records: [(record: KeptRecord, written: Double)]) -> KeptRecord? {
            records.max { $0.record.isKept == $1.record.isKept ? $0.written < $1.written : $1.record.isKept }?.record
        }
        func index(among all: [(record: KeptRecord, written: Double)]) -> KeptIndex? {
            let there = all.filter { access($0.record.indexStorePath + "/v5/units", F_OK) == 0 }
            if let record = best(of: there.filter { isForProject($0.record) }) { return KeptIndex([record], isOfPackages: false) }
            let ofPackages = there.filter { isPackage($0.record) }
            guard !ofPackages.isEmpty else { return nil }
            let folders = Set(packages().map(IndexQuerier.canonical))
            let byFolder = Dictionary(grouping: ofPackages) { IndexQuerier.canonical(($0.record.project as NSString).deletingLastPathComponent) }
            let found = byFolder.filter { folders.contains($0.key) }.compactMap { best(of: $0.value) }
            // A file of a package that nobody keeps is not waited for.
            let kept = found.filter(\.isKept)
            return found.isEmpty ? nil : KeptIndex(kept.isEmpty ? found : kept, isOfPackages: true)
        }
        if let now = here?.now, var own = index(among: now.records.map { ($0, 0) }), own.isKept {
            own.turn = now.turn
            return own
        }
        return index(among: KeptRecord.all(in: folder).map { ($0.record, $0.written) })
    }

    private init(_ records: [KeptRecord], isOfPackages: Bool) {
        storePaths = records.map(\.indexStorePath).sorted()
        self.isOfPackages = isOfPackages
        isKept = records.contains(where: \.isKept)
        owed = Set(records.filter(\.isKept).flatMap(\.owed.keys).map(IndexQuerier.canonical))
    }
}

extension UnitTable {
    /// The table of a kept index without the entries that a later one replaced. A
    /// file that had to be read again gets a new entry beside the old one:
    /// `Old.o`, `Old~1.o`, `Old~2.o`. The old one can hold old text and still be
    /// newer than the file, and the highest number need not be the latest.
    var withoutSuperseded: UnitTable {
        var latest: [String: UnitInfo] = [:]
        for unit in units where !unit.mainFile.isEmpty {
            let output = unit.outputFile.replacing(/~\d+(?=\.[^.\/]*$)/, with: "")
            let family = "\(unit.mainFile)\u{0}\(output)"
            if latest[family].map({ $0.modified < unit.modified }) ?? true { latest[family] = unit }
        }
        return UnitTable(units: units.filter(\.mainFile.isEmpty) + latest.values)
    }
}

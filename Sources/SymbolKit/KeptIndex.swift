import Foundation
import LanguageServerKit

/// An index of an Xcode project that a session's `xcsym mcp` keeps up to date with a
/// language server of its own (`Keeper`), whether or not Xcode is open. Reading it
/// starts no program for it and writes nothing below its folder.
///
/// Found through the keeper's records (`KeptRecord`), one for each checkout and
/// platform. The rules for a reader stand in docs/design/xcsym.md. In the process
/// that keeps the index the record is in memory (`KeptHere`), and no file is read.
struct KeptIndex {
    let storePath: String
    /// Whether its keeper lives: a file that changed is then read within seconds.
    let isKept: Bool
    /// The files (canonical paths) the keeper still has to read. An entry of one
    /// can hold old text and be newer than the file. Empty without a keeper.
    let owed: Set<String>
    /// Of this process's own index: which word of its keeper's this is.
    var turn: Int?

    /// The index kept for the project in the folder `root`: of several (one a
    /// platform) the one with a living keeper, else the one written last.
    ///
    /// The state names the `.xcodeproj`, and a caller can ask for the workspace
    /// beside it or for the folder. So the folder decides, and only where it holds
    /// several projects must the asked path be the kept one.
    static func find(projectPath: String?, root: String, in folder: String, here: KeptHere? = nil) -> KeptIndex? {
        let root = IndexQuerier.canonical(root)
        func index(of record: KeptRecord) -> KeptIndex? {
            let project = IndexQuerier.canonical(record.project)
            guard (project as NSString).deletingLastPathComponent == root, access(record.indexStorePath + "/v5/units", F_OK) == 0 else { return nil }
            let projects = ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).filter { $0.hasSuffix(".xcodeproj") }
            guard projects.count < 2 || projectPath.map(IndexQuerier.canonical) == project else { return nil }
            let owed = record.isKept ? Set(record.owed.keys.map(IndexQuerier.canonical)) : []
            return KeptIndex(storePath: record.indexStorePath, isKept: record.isKept, owed: owed)
        }
        if let now = here?.now, let record = now.record, var own = index(of: record), own.isKept {
            own.turn = now.turn
            return own
        }
        let found = KeptRecord.all(in: folder).compactMap { record, written in index(of: record).map { (index: $0, written: written) } }
        return found.max { lhs, rhs in
            lhs.index.isKept == rhs.index.isKept ? lhs.written < rhs.written : rhs.index.isKept
        }?.index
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

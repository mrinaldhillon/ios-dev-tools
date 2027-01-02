import CryptoKit
import Foundation
import IndexStoreDB
import LanguageServerKit

/// One index store the querier reads, with its own IndexStoreDB database
/// (opened with explicit output units) and the units registered in it.
final class IndexStoreSource {
    let path: String
    let db: IndexStoreDB
    private let reader: UnitReader
    private let unitsDirectory: String
    private(set) var table = UnitTable(units: [])
    private var unitsDirectoryWrite: Date?
    /// Output file → unit write time, for the units now registered.
    private(set) var registered: [String: Date] = [:]

    /// Xcode's store (`…/Index.noindex/DataStore`, written by the Xcode app
    /// and by xcodebuild), as against a package's own (`swift build`'s, or
    /// sourcekit-lsp's under `.build/index-build`).
    var isXcodeStore: Bool {
        (path as NSString).standardizingPath.hasSuffix("/Index.noindex/DataStore")
    }

    /// Whether this is the kept index of an Xcode project, in which a later entry of a file replaces
    /// an earlier one (`UnitTable.withoutSuperseded`). Read anew once that is known.
    var isKept = false {
        didSet { unitsDirectoryWrite = nil }
    }

    init(path: String, reader: UnitReader, home: String) throws {
        let database = Self.databaseDirectory(for: path, home: home)
        if database.hasPrefix(real(home) + "/databases/") {
            // By this `tidy` knows when the store is gone.
            try FileManager.default.createDirectory(atPath: database, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data(real(path).utf8).write(to: URL(fileURLWithPath: database + "/store"), options: .atomic)
        }
        self.db = try IndexStoreDB(
            storePath: path,
            databasePath: database,
            library: loadIndexStoreLibrary(),
            useExplicitOutputUnits: true,
            waitUntilDoneInitializing: true,
            listenToUnitEvents: false
        )
        self.path = path
        self.reader = reader
        self.unitsDirectory = (path as NSString).appendingPathComponent("v5/units")
    }

    /// Where IndexStoreDB keeps this store's lookup database: beside a kept index, in the folder of its checkout, and for any other store in
    /// one named after the store's whole path. Stores whose paths end alike, as those of one project's worktrees do, must never share one.
    ///
    /// Under it each process works in `v13/p<pid>-…`, and a closed database is moved to `v13/saved` for the next start to take over.
    static func databaseDirectory(for storePath: String, home: String) -> String {
        let store = real(storePath), home = real(home), folder = (store as NSString).deletingLastPathComponent
        if (folder as NSString).deletingLastPathComponent == home { return folder + "/lookup-database" }
        return home + "/databases/" + SHA256.hash(data: Data(store.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Re-read the units when the unit directory changed. The first read must
    /// succeed when `required`; later reads can meet a unit Xcode is still
    /// writing, so a failure keeps the previous units and retries next time.
    /// Says whether the units were read again.
    func reload(required: Bool) throws -> Bool {
        let directoryWrite = UnitTable.fileModified(unitsDirectory)
        guard table.units.isEmpty || directoryWrite != unitsDirectoryWrite else { return false }
        do {
            let units = try reader.read()
            table = isKept ? units.withoutSuperseded : units
            unitsDirectoryWrite = directoryWrite
            return true
        } catch where !(required && table.units.isEmpty) {
            FileHandle.standardError.write(Data(
                "xcsym: re-reading the units of \(path) failed (\(error)); answering from the previous units\n".utf8
            ))
            return false
        }
    }

    /// Register `outputs` as the units that answer: drop the ones no longer
    /// chosen, import the ones that are new or were rewritten since.
    func register(_ outputs: [String]) {
        let written = Dictionary(table.units.map { ($0.outputFile, $0.modified) }, uniquingKeysWith: { max($0, $1) })
        var selected: [String: Date] = [:]
        for output in outputs {
            selected[output] = written[output]
        }
        let dropped = registered.keys.filter { selected[$0] == nil }
        let new = selected.keys.filter { registered[$0] != selected[$0] }
        if !dropped.isEmpty {
            db.removeUnitOutFilePaths(dropped, waitForProcessing: true)
        }
        // Rewritten ones too: `processUnitsForOutputPathsAndWait`, meant for them,
        // takes in only the first of several (indexstore-db 4ee7a49 does not clear
        // the buffer it makes each unit's name in).
        if !new.isEmpty {
            db.addUnitOutFilePaths(new, waitForProcessing: true)
        }
        registered = selected
    }
}

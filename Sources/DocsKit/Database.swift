import Foundation
import SQLite3
import ToolKit

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// One SQLite file, through the library macOS ships. Statements are prepared once and kept.
final class Database {
    private let what: String
    private var handle: OpaquePointer?
    private var prepared: [String: OpaquePointer] = [:]

    /// `what` names the file in a refusal. `immutable` is for a file nothing on this Mac changes, in a
    /// directory this program cannot write to: SQLite then takes no lock and looks for no journal.
    init(path: String, readOnly: Bool, immutable: Bool = false, what: String = "the index") throws {
        self.what = what
        var flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        var name = path
        if immutable {
            flags |= SQLITE_OPEN_URI
            name = URL(fileURLWithPath: path).absoluteString + "?immutable=1"
        }
        guard sqlite3_open_v2(name, &handle, flags, nil) == SQLITE_OK else {
            let why = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory"
            // Not sqlite3_close alone: `deinit` runs after this throw too, and a second close can hit the connection that another
            // thread has just opened in the same memory.
            close()
            throw Refusal("\(what) at \(path) cannot be opened: \(why)")
        }
    }

    deinit { close() }

    func close() {
        for statement in prepared.values { sqlite3_finalize(statement) }
        prepared = [:]
        sqlite3_close(handle)
        handle = nil
    }

    private func failure(_ sql: String) -> Refusal {
        Refusal("\(what) refused a statement: \(String(cString: sqlite3_errmsg(handle))) (\(sql.prefix(60)))")
    }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure(sql) }
    }

    private func statement(_ sql: String, _ values: [Any?]) throws -> OpaquePointer {
        var statement = prepared[sql]
        if statement == nil {
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, statement != nil else { throw failure(sql) }
            prepared[sql] = statement
        }
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        for (index, value) in values.enumerated() {
            let at = Int32(index + 1)
            switch value {
            case let text as String: sqlite3_bind_text(statement, at, text, Int32(text.utf8.count), transient)
            case let number as Int: sqlite3_bind_int64(statement, at, Int64(number))
            case let flag as Bool: sqlite3_bind_int64(statement, at, flag ? 1 : 0)
            default: sqlite3_bind_null(statement, at)
            }
        }
        return statement!
    }

    /// Runs a statement that returns nothing.
    func run(_ sql: String, _ values: [Any?] = []) throws {
        let statement = try statement(sql, values)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw failure(sql) }
    }

    /// Every row of a query, each column by its name: a String, an Int, or absent when null.
    func rows(_ sql: String, _ values: [Any?] = []) throws -> [[String: Any]] {
        let statement = try statement(sql, values)
        defer { sqlite3_reset(statement) }
        var found: [[String: Any]] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return found }
            guard step == SQLITE_ROW else { throw failure(sql) }
            var row: [String: Any] = [:]
            for column in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, column))
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER: row[name] = Int(sqlite3_column_int64(statement, column))
                case SQLITE_NULL: break
                default: row[name] = String(cString: sqlite3_column_text(statement, column))
                }
            }
            found.append(row)
        }
    }
}

/// Raised when the tables change: an index of another number is refused, and built again.
let indexSchema = 2

/// The tables of one SDK's index.
let schemaSQL = """
    CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT) WITHOUT ROWID;
    CREATE TABLE modules(name TEXT PRIMARY KEY, status TEXT, reason TEXT, declarations INTEGER) WITHOUT ROWID;
    CREATE TABLE symbols(
        id INTEGER PRIMARY KEY, path TEXT, name TEXT, parent TEXT, kind TEXT, module TEXT, extends TEXT,
        decl TEXT, usr TEXT, ios TEXT, deprecated INTEGER, dep_since TEXT, dep_obsoleted TEXT, dep_message TEXT,
        dep_renamed TEXT, doc TEXT, terms TEXT, also TEXT);
    CREATE TABLE parts(module TEXT, part TEXT, PRIMARY KEY(module, part)) WITHOUT ROWID;
    CREATE TABLE inherited(owner TEXT, module TEXT, usr TEXT, PRIMARY KEY(owner, module, usr)) WITHOUT ROWID;
    CREATE VIRTUAL TABLE words USING fts5(name, terms, path, decl, doc, content='symbols', content_rowid='id');
    """

/// Apple's extractor gives what an overlay declares (`_MapKit_SwiftUI`'s Map) with the framework under it
/// too. It is kept once, under the framework, and `also` names the overlay.
let overlaysSQL = """
    CREATE TEMP TABLE twice(usr TEXT, path TEXT, module TEXT, also TEXT, PRIMARY KEY(usr, path)) WITHOUT ROWID;
    INSERT INTO twice SELECT usr, path, min(module), max(module) FROM symbols GROUP BY usr, path HAVING min(module) < max(module);
    DELETE FROM symbols WHERE EXISTS (SELECT 1 FROM twice t WHERE t.usr = symbols.usr AND t.path = symbols.path AND t.module <> symbols.module);
    UPDATE symbols SET also = (SELECT t.also FROM twice t WHERE t.usr = symbols.usr AND t.path = symbols.path);
    DROP TABLE twice;
    """

let indexesSQL = """
    INSERT INTO words(rowid, name, terms, path, decl, doc) SELECT id, name, terms, path, decl, doc FROM symbols;
    CREATE INDEX symbols_path ON symbols(path);
    CREATE INDEX symbols_path_any_case ON symbols(path COLLATE NOCASE);
    CREATE INDEX symbols_parent ON symbols(parent);
    CREATE INDEX symbols_name ON symbols(name COLLATE NOCASE);
    CREATE INDEX symbols_usr ON symbols(usr);
    CREATE INDEX symbols_module ON symbols(module, ios);
    """

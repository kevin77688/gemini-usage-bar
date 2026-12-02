import Foundation
import SQLite3

/// SQLite failure while reading a copied cookie database. Carries only the result code —
/// never row data — so it is safe to surface in error messages.
struct SQLiteError: Error, CustomStringConvertible {
    let code: Int32

    var description: String {
        "SQLite error \(code) (\(String(cString: sqlite3_errstr(code))))"
    }
}

/// Minimal read-only SQLite access for the private copies of browser cookie databases.
/// One instance = one connection, used from a single thread.
final class SQLiteReader {
    private let handle: OpaquePointer

    /// Opens the private copy at `url` read-only. When the copy has no `-wal` sibling the file is
    /// opened with `immutable=1`: a WAL-mode database whose write-ahead log was already folded back
    /// (browser quit) cannot otherwise be opened read-only, and nothing else ever touches our copy.
    static func openCopy(at url: URL) throws -> SQLiteReader {
        let walPath = url.path + "-wal"
        return try SQLiteReader(url: url, immutable: !FileManager.default.fileExists(atPath: walPath))
    }

    init(url: URL, immutable: Bool) throws {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~/")
        let encodedPath = url.path.addingPercentEncoding(withAllowedCharacters: allowed) ?? url.path
        let uri = "file:" + encodedPath + (immutable ? "?immutable=1" : "?mode=ro")
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil)
        guard rc == SQLITE_OK, let db else {
            sqlite3_close_v2(db)
            throw SQLiteError(code: rc == SQLITE_OK ? SQLITE_CANTOPEN : rc)
        }
        handle = db
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    /// Runs `sql` (no parameters) and calls `body` for every row.
    func forEachRow(_ sql: String, _ body: (SQLiteRow) throws -> Void) throws {
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard prepared == SQLITE_OK, let statement else {
            sqlite3_finalize(statement)
            throw SQLiteError(code: prepared == SQLITE_OK ? SQLITE_ERROR : prepared)
        }
        defer { sqlite3_finalize(statement) }
        let row = SQLiteRow(statement: statement)
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return }
            guard step == SQLITE_ROW else { throw SQLiteError(code: step) }
            try body(row)
        }
    }

    /// Table names in the database.
    func tableNames() throws -> Set<String> {
        var names = Set<String>()
        try forEachRow("SELECT name FROM sqlite_master WHERE type = 'table'") { names.insert($0.text(0)) }
        return names
    }

    /// Column names of `table` (an identifier we control, never user input).
    func columns(of table: String) throws -> Set<String> {
        var names = Set<String>()
        try forEachRow("PRAGMA table_info(\"\(table)\")") { names.insert($0.text(1)) }
        return names
    }
}

/// Accessors for the current row of a statement; only valid inside `forEachRow`.
struct SQLiteRow {
    fileprivate let statement: OpaquePointer

    func isNull(_ column: Int32) -> Bool {
        sqlite3_column_type(statement, column) == SQLITE_NULL
    }

    func int64(_ column: Int32) -> Int64 {
        sqlite3_column_int64(statement, column)
    }

    /// Text value ("" for NULL). Decoded from the exact byte count, so embedded NULs survive.
    func text(_ column: Int32) -> String {
        guard let pointer = sqlite3_column_text(statement, column) else { return "" }
        let count = Int(sqlite3_column_bytes(statement, column))
        return String(decoding: UnsafeBufferPointer(start: pointer, count: count), as: UTF8.self)
    }

    /// Blob value (empty for NULL / zero-length).
    func blob(_ column: Int32) -> Data {
        guard let pointer = sqlite3_column_blob(statement, column) else { return Data() }
        let count = Int(sqlite3_column_bytes(statement, column))
        return Data(bytes: pointer, count: count)
    }
}

import Foundation
import SQLite3

public enum StoreError: Error, Sendable, CustomStringConvertible {
    case sqlite(code: Int32, message: String)
    case unsupportedSchema(found: Int, supported: Int)
    case deviceNotFound(String)

    public var description: String {
        switch self {
        case .sqlite(let code, let message): "SQLite error \(code): \(message)"
        case .unsupportedSchema(let found, let supported):
            "Database schema version \(found) is newer than this app supports (\(supported))"
        case .deviceNotFound(let serial): "Unknown device \(serial)"
        }
    }
}

/// Thin wrapper over the C API. Not `Sendable`: every instance lives inside the
/// `HistoryStore` actor, which serialises access to the connection.
final class SQLiteConnection {
    let handle: OpaquePointer
    private var isClosed = false

    init(path: String, flags: Int32 = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE) throws {
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unable to open \(path)"
            if let handle { sqlite3_close_v2(handle) }
            throw StoreError.sqlite(code: rc, message: message)
        }
        self.handle = handle
    }

    /// Closes the connection now instead of at deinit, so callers can observe
    /// SQLite's on-close file cleanup. Only safe once every `Statement` made
    /// from this connection is gone.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        sqlite3_close_v2(handle)
    }

    deinit { close() }

    var totalChanges: Int32 { sqlite3_total_changes(handle) }

    func exec(_ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        guard rc == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
            sqlite3_free(errorMessage)
            throw StoreError.sqlite(code: rc, message: message)
        }
        sqlite3_free(errorMessage)
    }

    func prepare(_ sql: String) throws -> Statement {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw StoreError.sqlite(code: rc, message: String(cString: sqlite3_errmsg(handle)))
        }
        return Statement(stmt: stmt, connection: self)
    }

    func error(_ rc: Int32) -> StoreError {
        .sqlite(code: rc, message: String(cString: sqlite3_errmsg(handle)))
    }

    /// Runs `body` inside `BEGIN IMMEDIATE`, rolling back on any thrown error.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try transaction(beginSQL: "BEGIN IMMEDIATE", body)
    }

    /// Runs `body` against one deferred SQLite snapshot.
    func readTransaction<T>(_ body: () throws -> T) throws -> T {
        try transaction(beginSQL: "BEGIN DEFERRED", body)
    }

    func backup(to destination: SQLiteConnection) throws {
        guard let backup = sqlite3_backup_init(destination.handle, "main", handle, "main") else {
            throw TransferError.backupFailed(code: sqlite3_errcode(destination.handle))
        }
        let step = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard step == SQLITE_DONE, finish == SQLITE_OK else {
            throw TransferError.backupFailed(code: step == SQLITE_DONE ? finish : step)
        }
    }

    private func transaction<T>(beginSQL: String, _ body: () throws -> T) throws -> T {
        try exec(beginSQL)
        do {
            let value = try body()
            try exec("COMMIT")
            return value
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }
}

final class Statement {
    private let stmt: OpaquePointer
    private let connection: SQLiteConnection

    init(stmt: OpaquePointer, connection: SQLiteConnection) {
        self.stmt = stmt
        self.connection = connection
    }

    deinit { sqlite3_finalize(stmt) }

    func bind(_ index: Int32, _ value: Int64) throws {
        let rc = sqlite3_bind_int64(stmt, index, value)
        guard rc == SQLITE_OK else { throw connection.error(rc) }
    }

    func bind(_ index: Int32, _ value: Int) throws {
        try bind(index, Int64(value))
    }

    func bind(_ index: Int32, _ value: String) throws {
        let rc = sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
        guard rc == SQLITE_OK else { throw connection.error(rc) }
    }

    func bind(_ index: Int32, _ value: String?) throws {
        guard let value else {
            let rc = sqlite3_bind_null(stmt, index)
            guard rc == SQLITE_OK else { throw connection.error(rc) }
            return
        }
        try bind(index, value)
    }

    /// True when a row is available, false at the end of the result set.
    func step() throws -> Bool {
        let rc = sqlite3_step(stmt)
        switch rc {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw connection.error(rc)
        }
    }

    /// Runs a statement expected to produce no rows.
    func run() throws {
        _ = try step()
    }

    func reset() throws {
        let rc = sqlite3_reset(stmt)
        guard rc == SQLITE_OK else { throw connection.error(rc) }
        sqlite3_clear_bindings(stmt)
    }

    func int64(_ index: Int32) -> Int64 { sqlite3_column_int64(stmt, index) }
    func int(_ index: Int32) -> Int { Int(sqlite3_column_int64(stmt, index)) }

    func isNull(_ index: Int32) -> Bool { sqlite3_column_type(stmt, index) == SQLITE_NULL }

    func string(_ index: Int32) -> String {
        guard let text = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: text)
    }

    func optionalInt(_ index: Int32) -> Int? {
        isNull(index) ? nil : int(index)
    }
}

// Mirrors the C macro SQLITE_TRANSIENT; name deliberately matches SQLite's own convention.
// swiftlint:disable:next identifier_name
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

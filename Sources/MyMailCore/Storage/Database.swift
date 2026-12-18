import Foundation
import SQLite3

enum SQLValue {
    case int(Int64)
    case double(Double)
    case text(String)
    case blob([UInt8])
    case null

    static func optional(_ s: String?) -> SQLValue { s.map { .text($0) } ?? .null }
    static func optional(_ b: [UInt8]?) -> SQLValue { b.map { .blob($0) } ?? .null }
}

struct DatabaseError: Error, CustomStringConvertible {
    var code: Int32
    var message: String
    var description: String { "SQLite \(code): \(message)" }
    var isConstraint: Bool { code & 0xFF == SQLITE_CONSTRAINT }
}

struct SQLRow {
    let stmt: OpaquePointer
    func int(_ i: Int32) -> Int64 { sqlite3_column_int64(stmt, i) }
    func double(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }
    func isNull(_ i: Int32) -> Bool { sqlite3_column_type(stmt, i) == SQLITE_NULL }
    func text(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
    func optionalText(_ i: Int32) -> String? { isNull(i) ? nil : text(i) }
    func optionalInt(_ i: Int32) -> Int64? { isNull(i) ? nil : int(i) }
    func blob(_ i: Int32) -> [UInt8]? {
        guard !isNull(i) else { return nil }
        let n = Int(sqlite3_column_bytes(stmt, i))
        guard let p = sqlite3_column_blob(stmt, i), n > 0 else { return [] }
        return [UInt8](UnsafeRawBufferPointer(start: p, count: n))
    }
}

/// Thin wrapper over the system SQLite. Owned by one actor (`MailStore`); not thread-safe on its own.
final class SQLiteDatabase {
    private var db: OpaquePointer?
    private var cache: [String: OpaquePointer] = [:]
    let path: String

    private static var transient: sqlite3_destructor_type { unsafeBitCast(-1, to: sqlite3_destructor_type.self) }

    /// `readOnly` opens a second connection that reads alongside the writer (WAL), e.g. for AI queries (spec 008 R806).
    init(path: String, readOnly: Bool = false) throws {
        self.path = path
        var handle: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        db = handle
        guard rc == SQLITE_OK else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close_v2(handle)
            throw DatabaseError(code: rc, message: msg)
        }
        sqlite3_busy_timeout(db, 5000)
        if readOnly {
            try execute("PRAGMA query_only=ON;")
        } else {
            try execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON;")
        }
    }

    deinit {
        for s in cache.values { sqlite3_finalize(s) }
        sqlite3_close_v2(db)
    }

    private func check(_ rc: Int32) throws {
        guard rc != SQLITE_OK && rc != SQLITE_DONE && rc != SQLITE_ROW else { return }
        if rc & 0xFF == SQLITE_FULL { throw MailError.diskFull(availableBytes: 0) }
        throw DatabaseError(code: rc, message: String(cString: sqlite3_errmsg(db)))
    }

    func execute(_ sql: String) throws {
        try check(sqlite3_exec(db, sql, nil, nil, nil))
    }

    private func prepare(_ sql: String, _ args: [SQLValue]) throws -> OpaquePointer {
        let stmt: OpaquePointer
        if let cached = cache[sql] {
            stmt = cached
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        } else {
            var s: OpaquePointer?
            try check(sqlite3_prepare_v2(db, sql, -1, &s, nil))
            guard let s else { throw DatabaseError(code: SQLITE_ERROR, message: "empty statement") }
            stmt = s
            if cache.count < 256 { cache[sql] = s }
        }
        for (i, arg) in args.enumerated() {
            let idx = Int32(i + 1)
            let rc: Int32
            switch arg {
            case .int(let v): rc = sqlite3_bind_int64(stmt, idx, v)
            case .double(let v): rc = sqlite3_bind_double(stmt, idx, v)
            case .text(let v): rc = sqlite3_bind_text(stmt, idx, v, -1, Self.transient)
            case .blob(let v): rc = v.withUnsafeBytes { sqlite3_bind_blob(stmt, idx, $0.baseAddress, Int32(v.count), Self.transient) }
            case .null: rc = sqlite3_bind_null(stmt, idx)
            }
            try check(rc)
        }
        return stmt
    }

    private func finish(_ sql: String, _ stmt: OpaquePointer) {
        if cache[sql] == stmt { sqlite3_reset(stmt) } else { sqlite3_finalize(stmt) }
    }

    /// Runs a statement; returns the number of changed rows.
    @discardableResult
    func run(_ sql: String, _ args: [SQLValue] = []) throws -> Int {
        let stmt = try prepare(sql, args)
        defer { finish(sql, stmt) }
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW { rc = sqlite3_step(stmt) }
        try check(rc)
        return Int(sqlite3_changes(db))
    }

    var lastInsertRowID: Int64 { sqlite3_last_insert_rowid(db) }

    func query(_ sql: String, _ args: [SQLValue] = [], _ row: (SQLRow) throws -> Void) throws {
        let stmt = try prepare(sql, args)
        defer { finish(sql, stmt) }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                try row(SQLRow(stmt: stmt))
            } else {
                try check(rc)
                break
            }
        }
    }

    func scalar(_ sql: String, _ args: [SQLValue] = []) throws -> Int64 {
        var v: Int64 = 0
        try query(sql, args) { v = $0.int(0) }
        return v
    }

    /// All-or-nothing: on any error (including SQLITE_FULL) the whole batch is rolled back.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}

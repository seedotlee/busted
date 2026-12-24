import Darwin
import Foundation
import SQLite3

public struct Retention: Codable, Equatable {
    public var events = 200
    public var days = 30
    public init() {}
}

public struct StoreError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

/// Owned by the monitor's serial queue. All persistent records live in a private local directory.
public final class Store {
    private let db: OpaquePointer
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    public let url: URL

    public init(url: URL) throws {
        self.url = url
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StoreError(message: "无法打开本地数据库（\(errno)）") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, fchmod(fd, 0o600) == 0 else {
            throw StoreError(message: "数据库路径不是可保护的普通文件")
        }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw StoreError(message: "无法打开 SQLite 数据库")
        }
        db = handle
        sqlite3_busy_timeout(db, 2_000)
        try execute("""
            PRAGMA journal_mode = DELETE;
            PRAGMA secure_delete = ON;
            CREATE TABLE IF NOT EXISTS baseline (id INTEGER PRIMARY KEY CHECK (id=1), payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS changes (id TEXT PRIMARY KEY, timestamp REAL NOT NULL, read INTEGER NOT NULL, payload BLOB NOT NULL);
            CREATE INDEX IF NOT EXISTS changes_time ON changes(timestamp DESC);
            """)
    }

    deinit { sqlite3_close(db) }

    public func loadSnapshot() throws -> Snapshot? {
        try using("SELECT payload FROM baseline WHERE id = 1") { statement in
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return nil }
            guard code == SQLITE_ROW else { throw error() }
            return try decode(Snapshot.self, read(statement, 0))
        }
    }

    public func commit(snapshot: Snapshot, changes: [Change], retention: Retention, now: Date = .now) throws {
        try transaction {
            try using("INSERT OR REPLACE INTO baseline (id, payload) VALUES (1, ?)") { statement in
                try bind(encode(snapshot), to: statement, at: 1); try done(statement)
            }
            if !changes.isEmpty {
                try using("INSERT INTO changes (id, timestamp, read, payload) VALUES (?, ?, ?, ?)") { statement in
                    for item in changes {
                        try check(sqlite3_bind_text(statement, 1, item.id.uuidString, -1, transient))
                        try check(sqlite3_bind_double(statement, 2, item.timestamp.timeIntervalSince1970))
                        try check(sqlite3_bind_int(statement, 3, item.read ? 1 : 0))
                        try bind(encode(item), to: statement, at: 4)
                        try done(statement)
                        try check(sqlite3_reset(statement))
                    }
                }
            }
            try using("DELETE FROM changes WHERE timestamp < ?") { statement in
                try check(sqlite3_bind_double(statement, 1, now.timeIntervalSince1970 - Double(max(1, retention.days)) * 86_400))
                try done(statement)
            }
            try using("DELETE FROM changes WHERE rowid IN (SELECT rowid FROM changes ORDER BY timestamp DESC, rowid DESC LIMIT -1 OFFSET ?)") { statement in
                try check(sqlite3_bind_int64(statement, 1, Int64(max(1, retention.events))))
                try done(statement)
            }
        }
    }

    public func history() throws -> [Change] {
        try using("SELECT read, payload FROM changes ORDER BY timestamp DESC, rowid DESC") { statement in
            var rows: [Change] = []
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                var change = try decode(Change.self, read(statement, 1))
                change.read = sqlite3_column_int(statement, 0) == 1
                rows.append(change)
                status = sqlite3_step(statement)
            }
            guard status == SQLITE_DONE else { throw error() }
            return rows
        }
    }

    public func markRead(ids: Set<UUID>) throws {
        guard !ids.isEmpty else { return }
        try transaction {
            try using("UPDATE changes SET read=1 WHERE id=?") { statement in
                for id in ids {
                    try check(sqlite3_bind_text(statement, 1, id.uuidString, -1, transient))
                    try done(statement); try check(sqlite3_reset(statement))
                }
            }
        }
    }

    public func clearHistory() throws {
        // secure_delete already erases the rows. Keep freed pages for reuse instead
        // of making a successful clear depend on a second, fallible database rewrite.
        try execute("DELETE FROM changes")
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let raw = try encoder.encode(value)
        if let compressed = try? (raw as NSData).compressed(using: .lzfse) as Data, compressed.count < raw.count {
            return Data([1]) + compressed
        }
        return Data([0]) + raw
    }

    private func decode<T: Decodable>(_ type: T.Type, _ blob: Data) throws -> T {
        let raw: Data
        switch blob.first {
        case 0: raw = Data(blob.dropFirst())
        case 1: raw = try (Data(blob.dropFirst()) as NSData).decompressed(using: .lzfse) as Data
        default: throw StoreError(message: "快照格式无法读取")
        }
        return try decoder.decode(type, from: raw)
    }

    private func transaction(_ work: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do { try work(); try execute("COMMIT") }
        catch { try? execute("ROLLBACK"); throw error }
    }
    private func execute(_ sql: String) throws { try check(sqlite3_exec(db, sql, nil, nil, nil)) }
    private func error() -> StoreError { StoreError(message: String(cString: sqlite3_errmsg(db))) }
    private func check(_ result: Int32) throws { if result != SQLITE_OK { throw error() } }
    private func done(_ statement: OpaquePointer) throws { if sqlite3_step(statement) != SQLITE_DONE { throw error() } }
    private func using<T>(_ sql: String, _ work: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(db, sql, -1, &statement, nil))
        guard let statement else { throw error() }
        defer { sqlite3_finalize(statement) }
        return try work(statement)
    }
    private func bind(_ data: Data, to statement: OpaquePointer, at index: Int32) throws {
        try data.withUnsafeBytes { bytes in
            try check(sqlite3_bind_blob64(statement, index, bytes.baseAddress, UInt64(bytes.count), transient))
        }
    }
    private func read(_ statement: OpaquePointer, _ index: Int32) -> Data {
        guard let bytes = sqlite3_column_blob(statement, index) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, index)))
    }
}

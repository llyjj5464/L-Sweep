// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SQLite3

final class SQLiteDatabase {
    private var handle: OpaquePointer?

    /// - Parameters:
    ///   - readOnly: 只读打开。
    ///   - create: 库文件不存在时是否创建。读写打开时置 false 可以避免误建空库。
    init?(url: URL, readOnly: Bool = true, create: Bool = true) {
        var flags: Int32
        if readOnly {
            flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        } else {
            flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX
            if create { flags |= SQLITE_OPEN_CREATE }
        }
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            return nil
        }
        // 只读连接也要 busy timeout：OpenCode/MiMoCode 的库会被运行中的 agent 持续写入，
        // 没有超时的读查询一旦碰上锁（checkpoint 等）会直接失败
        sqlite3_busy_timeout(handle, readOnly ? 1_000 : 5_000)
    }

    /// 打开一个用于读取的连接。
    ///
    /// WAL 模式下只读连接依赖共享内存文件（-shm）。agent 没有在运行时 SQLite 会删掉
    /// -wal/-shm，此时只读连接虽然能打开，却查不到任何东西。这种情况下退回读写打开，
    /// 让 SQLite 自己重建共享内存索引（不修改库内容，也不会创建库文件）。
    static func openForReading(_ url: URL) -> SQLiteDatabase? {
        if let db = SQLiteDatabase(url: url, readOnly: true), db.isReadable { return db }
        guard let db = SQLiteDatabase(url: url, readOnly: false, create: false), db.isReadable else { return nil }
        return db
    }

    deinit { sqlite3_close(handle) }

    func rows(_ sql: String, bindings: [String] = []) -> [[String: Any]]? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        for (index, value) in bindings.enumerated() {
            sqlite3_bind_text(statement, Int32(index + 1), (value as NSString).utf8String, -1, sqliteTransient)
        }
        var result: [[String: Any]] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return result }
            guard step == SQLITE_ROW else { return nil }
            var row: [String: Any] = [:]
            for index in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, index))
                switch sqlite3_column_type(statement, index) {
                case SQLITE_INTEGER: row[name] = sqlite3_column_int64(statement, index)
                case SQLITE_FLOAT: row[name] = sqlite3_column_double(statement, index)
                case SQLITE_TEXT: row[name] = String(cString: sqlite3_column_text(statement, index))
                case SQLITE_BLOB:
                    let count = Int(sqlite3_column_bytes(statement, index))
                    if let bytes = sqlite3_column_blob(statement, index) { row[name] = Data(bytes: bytes, count: count) }
                default: break
                }
            }
            result.append(row)
        }
    }

    func run(_ sql: String, bindings: [String] = []) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(statement) }
        for (index, value) in bindings.enumerated() {
            sqlite3_bind_text(statement, Int32(index + 1), (value as NSString).utf8String, -1, sqliteTransient)
        }
        return sqlite3_step(statement) == SQLITE_DONE
    }

    /// 数据库是否真的能读（文件损坏或被长时间占用时为 false）。
    var isReadable: Bool {
        rows("SELECT count(*) FROM sqlite_master") != nil
    }

    /// 执行 wal_checkpoint(TRUNCATE)：把 WAL 里的页写回主库并清空 WAL 文件。
    /// busy 非 0 表示有读者占用，本次没能截断（页已释放，只是还没落回主文件）。
    func checkpointTruncate() -> (busy: Int64, log: Int64, checkpointed: Int64)? {
        guard let row = rows("PRAGMA wal_checkpoint(TRUNCATE)")?.first else { return nil }
        return (row["busy"] as? Int64 ?? 0, row["log"] as? Int64 ?? 0, row["checkpointed"] as? Int64 ?? 0)
    }

    func tableExists(_ name: String) -> Bool {
        rows("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1", bindings: [name])?.isEmpty == false
    }

    func hasColumn(_ table: String, _ column: String) -> Bool {
        let rows = rows("PRAGMA table_info(\(table))") ?? []
        return rows.contains { $0["name"] as? String == column }
    }

    func backup(to url: URL) -> Bool {
        var destination: OpaquePointer?
        guard sqlite3_open_v2(url.path, &destination, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            sqlite3_close(destination)
            return false
        }
        defer { sqlite3_close(destination) }
        guard let backup = sqlite3_backup_init(destination, "main", handle, "main") else { return false }
        let step = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        return step == SQLITE_DONE && finish == SQLITE_OK
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import SweepCore

@Suite struct DatabaseAccessTests {
    /// 建一个 WAL 模式的库；连接释放后 SQLite 会删掉 -wal/-shm，模拟"agent 没在运行"。
    @discardableResult
    func makeWALDatabase(_ url: URL, sessions: [(String, String)]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let db = try #require(SQLiteDatabase(url: url, readOnly: false))
        _ = db.run("PRAGMA journal_mode = WAL") // 返回行型语句，run() 恒为 false
        #expect(db.rows("PRAGMA journal_mode")?.first?["journal_mode"] as? String == "wal")
        try #require(db.run("CREATE TABLE session (id TEXT PRIMARY KEY, title TEXT, directory TEXT, time_updated INTEGER)"))
        try #require(db.run("CREATE TABLE message (id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER, data TEXT)"))
        for (id, title) in sessions {
            try #require(db.run("INSERT INTO session VALUES ('\(id)','\(title)','/work/app',1000)"))
        }
    }

    /// WAL 模式下 agent 没在运行时 SQLite 会删掉共享内存文件，只读连接查不了任何东西；
    /// 回退到读写打开后应当照常读到会话。
    @Test func walDatabaseWithoutSharedMemoryIsStillScannable() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let dbURL = home.appending(path: ".local/share/opencode/opencode.db")
        try makeWALDatabase(dbURL, sessions: [("s1", "标题一"), ("s2", "标题二")])

        // 模拟 agent 干净退出：内容已 checkpoint 进主库，-wal/-shm 被删掉
        do {
            let db = try #require(SQLiteDatabase(url: dbURL, readOnly: false))
            _ = db.checkpointTruncate()
        }
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbURL.path + "-wal"))
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbURL.path + "-shm"))
        #expect(!FileManager.default.fileExists(atPath: dbURL.path + "-shm"))

        // 只读连接读不到内容
        let readOnly = SQLiteDatabase(url: dbURL, readOnly: true)
        #expect(readOnly?.isReadable != true)

        // 扫描仍然能拿到全部会话，且不报失败
        let outcome = SessionScanner(home: home).scan()
        #expect(outcome.failedTools.isEmpty)
        #expect(outcome.records.map(\.sessionId).sorted() == ["s1", "s2"])
    }

    /// 库文件不存在 = 这个工具没装过，不该当成读取失败。
    @Test func absentDatabaseIsNotReportedAsFailure() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let outcome = SessionScanner(home: home).scan()
        #expect(outcome.records.isEmpty)
        #expect(outcome.failedTools.isEmpty)
    }

    /// 库文件存在但内容损坏 = 读取失败，必须上报。
    @Test func corruptDatabaseIsReported() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let dbURL = home.appending(path: ".local/share/opencode/opencode.db")
        try FileManager.default.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a sqlite database".utf8).write(to: dbURL)
        let outcome = SessionScanner(home: home).scan()
        #expect(outcome.failedTools == [.opencode])
    }

    /// checkpointTruncate 要能读出 busy/log/checkpointed 三列。
    @Test func checkpointReportsItsColumns() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let dbURL = home.appending(path: "t.db")
        try makeWALDatabase(dbURL, sessions: [("s1", "t")])
        let db = try #require(SQLiteDatabase(url: dbURL, readOnly: false))
        let result = try #require(db.checkpointTruncate())
        #expect(result.busy == 0)
        #expect(result.log >= 0)
        #expect(result.checkpointed >= 0)
    }

    /// 删除库会话后，磁盘空间要真的还给系统。
    @Test func deletingDatabaseSessionShrinksTheFile() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let dbURL = home.appending(path: ".local/share/opencode/opencode.db")
        try makeWALDatabase(dbURL, sessions: [("s1", "t"), ("s2", "t2")])
        let sizeBefore = ((try FileManager.default.attributesOfItem(atPath: dbURL.path)[.size]) as? Int) ?? 0
        let scanner = SessionScanner(home: home)
        #expect(scanner.deleteOpenCode(["s1"], database: dbURL, moveBackup: { u in try FileManager.default.removeItem(at: u) }))
        let remaining = try #require(SQLiteDatabase.openForReading(dbURL))
        #expect(remaining.rows("SELECT id FROM session")?.count == 1)
        // 删掉一条之后文件没有变大（VACUUM 不留空洞）
        let sizeAfter = ((try FileManager.default.attributesOfItem(atPath: dbURL.path)[.size]) as? Int) ?? 0
        #expect(sizeAfter <= sizeBefore)
    }
}

@Suite struct FieldMatchingTests {
    /// 字段匹配要容忍 key、value 两侧的空白，并且只认第一次出现的 key。
    @Test func fieldMatchingToleratesWhitespace() {
        #expect(SessionScanner.hasField(Data(#"{"type":"session","id":"x"}"#.utf8), key: "type", valuePrefix: "session"))
        #expect(SessionScanner.hasField(Data(#"{"type": "session","id":"x"}"#.utf8), key: "type", valuePrefix: "session"))
        #expect(SessionScanner.hasField(Data(#"{"type":"session_info","name":"x"}"#.utf8), key: "type", valuePrefix: "session"))
        #expect(SessionScanner.hasField(Data(#"{"message":{"role":"user","content":"x"}}"#.utf8), key: "role", valuePrefix: "user"))
        #expect(SessionScanner.hasField(Data(#"{"message":{"role": "user"}}"#.utf8), key: "role", valuePrefix: "user"))
        #expect(!SessionScanner.hasField(Data(#"{"type":"message"}"#.utf8), key: "type", valuePrefix: "session"))
        #expect(!SessionScanner.hasField(Data(#"{"role":"assistant"}"#.utf8), key: "role", valuePrefix: "user"))
        #expect(!SessionScanner.hasField(Data("{}".utf8), key: "type", valuePrefix: "session"))
        #expect(!SessionScanner.hasField(Data(#"{"type":"sessioner"}"#.utf8), key: "type", valuePrefix: "session_"))
    }

    /// Pi 的会话文件即使带空格，也应该能取到标题和会话 ID。
    @Test func piSessionsWithSpacesAreStillScanned() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let url = home.appending(path: ".pi/agent/sessions/proj/2026-01-01_pi-1.jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        { "type": "session", "version": 3, "id": "pi-1", "cwd": "/work/app" }
        { "type": "message", "id": "u1", "message": { "role": "user", "content": "第一条 Pi 消息" } }
        { "type": "message", "id": "a1", "message": { "role": "assistant", "content": [{ "type": "text", "text": "Pi 回复" }] } }
        { "type": "session_info", "id": "n1", "name": "Pi 会话" }
        """.write(to: url, atomically: true, encoding: .utf8)

        let scanner = SessionScanner(home: home)
        let record = try #require(scanner.pi().first)
        #expect(record.sessionId == "pi-1")
        #expect(record.cwd == "/work/app")
        #expect(record.title == "Pi 会话")
        #expect(scanner.transcript(of: record).map(\.text) == ["第一条 Pi 消息", "Pi 回复"])
    }
}

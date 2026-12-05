// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import SweepCore

@Suite struct WorkBuddyTests {
    /// 建一个仿真的 WorkBuddy 数据目录：projects 下是会话 jsonl，另有 sessions 表的元数据库。
    func makeWorkBuddyHome(sessions: [(id: String, title: String?, cwd: String?, deleted: Bool)],
                           jsonl: [String: [String]]) throws -> URL {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let dbURL = home.appending(path: ".workbuddy/workbuddy.db")
        try FileManager.default.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let db = try #require(SQLiteDatabase(url: dbURL, readOnly: false))
        try #require(db.run("CREATE TABLE sessions (id TEXT PRIMARY KEY, cwd TEXT, title TEXT, custom_title TEXT, updated_at INTEGER, deleted_at INTEGER)"))
        try #require(db.run("CREATE TABLE session_usage (session_id TEXT PRIMARY KEY, used INTEGER, size INTEGER, updated_at INTEGER)"))
        try #require(db.run("CREATE TABLE session_turn_interruptions (session_id TEXT, request_id TEXT, reason_code TEXT, PRIMARY KEY (session_id, request_id))"))
        for s in sessions {
            let deletedAt = s.deleted ? 2000 : 0
            try #require(db.run("INSERT INTO sessions VALUES (?,?,?,?,?,?)",
                                     bindings: [s.id, s.cwd ?? "", s.title ?? "", "", "1000", "\(deletedAt)"]))
        }
        for (id, lines) in jsonl {
            let url = home.appending(path: ".workbuddy/projects/proj/\(id).jsonl")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
        return home
    }

    /// 会话标题和目录从 db 取；db 里标记 deleted_at 的要标成软删除。
    @Test func scansSessionsAndMarksSoftDeleted() throws {
        let home = try makeWorkBuddyHome(
            sessions: [
                (id: "aaaaaaaa-1111-2222-3333-444444444444", title: "活跃会话", cwd: "/work/app", deleted: false),
                (id: "bbbbbbbb-1111-2222-3333-444444444444", title: "已删会话", cwd: "/work/old", deleted: true),
            ],
            jsonl: [:]
        )
        defer { try? FileManager.default.removeItem(at: home) }
        let records = SessionScanner(home: home).workbuddy()
        #expect(records.count == 2)
        let live = try #require(records.first { $0.sessionId.hasPrefix("aaaaaaaa") })
        #expect(live.title == "活跃会话")
        #expect(live.cwd == "/work/app")
        #expect(!live.softDeleted)
        let dead = try #require(records.first { $0.sessionId.hasPrefix("bbbbbbbb") })
        #expect(dead.softDeleted)
        #expect(dead.cwd == "/work/old")
    }

    /// db 读不到时，从 jsonl 的 custom-title / ai-title 行取标题，从消息行取目录。
    @Test func fallsBackToJsonlWhenDatabaseIsMissing() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let url = home.appending(path: ".workbuddy/projects/proj/cccccccc-1111-2222-3333-444444444444.jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        { "type": "custom-title", "customTitle": "手改的标题" }
        { "type": "message", "role": "user", "cwd": "/work/fallback", "content": [ { "type": "input_text", "text": "你好" } ] }
        """.write(to: url, atomically: true, encoding: .utf8)

        let records = SessionScanner(home: home).workbuddy()
        let record = try #require(records.first)
        #expect(record.title == "手改的标题")
        #expect(record.cwd == "/work/fallback")
        #expect(!record.softDeleted)
    }

    /// WorkBuddy 的用户消息把真实提问包在 <user_query> 里，外面是系统注入块；
    /// 对话里要显示真实提问，不能把注入块当提问，也不能连提问一起丢掉。
    @Test func transcriptShowsRealQuestionsInsideUserQuery() throws {
        let home = try makeWorkBuddyHome(sessions: [], jsonl: [:])
        defer { try? FileManager.default.removeItem(at: home) }
        let id = "dddddddd-1111-2222-3333-444444444444"
        let url = home.appending(path: ".workbuddy/projects/proj/\(id).jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // 用 JSONEncoder 生成会话行，避免手写 JSON 时的转义把内容弄坏。
        let injected = "<system-reminder data-role=\"user-context\">\n<user_info>\nOS Version: darwin\n</user_info>\n</system-reminder>\n"
        func message(role: String, text: String, cwd: String? = nil) -> [String: Any] {
            var row: [String: Any] = ["type": "message", "role": role,
                                  "content": [["type": "input_text", "text": text]]]
            if let cwd { row["cwd"] = cwd }
            return row
        }
        let rows = [
            message(role: "user", text: injected + "<user_query>帮我看下这个目录</user_query>", cwd: "/work/app"),
            message(role: "assistant", text: "好的"),
            message(role: "user", text: "<cb_summary>\n摘要\n</cb_summary>"),
        ]
        let text = try rows.map { row -> String in
            let data = try JSONSerialization.data(withJSONObject: row, options: [.withoutEscapingSlashes])
            return String(data: data, encoding: .utf8) ?? ""
        }.joined(separator: "\n")
        try text.write(to: url, atomically: true, encoding: .utf8)

        let scanner = SessionScanner(home: home)
        let record = try #require(scanner.workbuddy().first)
        #expect(scanner.transcript(of: record).map(\.text) == ["帮我看下这个目录", "好的"])
    }

    /// 删除会话要同时清掉 jsonl、配套目录和数据库里三张表的记录，并留下可恢复的备份。
    @Test func deletingSessionRemovesFilesAndDatabaseRows() throws {
        let home = try makeWorkBuddyHome(
            sessions: [
                (id: "eeeeeeee-1111-2222-3333-444444444444", title: "要删的", cwd: "/work/app", deleted: false),
            ],
            jsonl: ["eeeeeeee-1111-2222-3333-444444444444": ["{ \"type\": \"message\", \"role\": \"user\", \"content\": [] }"] ],
        )
        defer { try? FileManager.default.removeItem(at: home) }
        let dbURL = home.appending(path: ".workbuddy/workbuddy.db")
        // 补一条 usage 记录，验证它也被一起清掉
        let db = try #require(SQLiteDatabase(url: dbURL, readOnly: false))
        try #require(db.run("INSERT INTO session_usage VALUES ('eeeeeeee-1111-2222-3333-444444444444', 1, 10, 1)"))
        // 建一个配套目录（放工具输出），删会话时也要一起移走
        let sidecar = home.appending(path: ".workbuddy/projects/proj/eeeeeeee-1111-2222-3333-444444444444/tool-results")
        try FileManager.default.createDirectory(at: sidecar, withIntermediateDirectories: true)
        try "output".write(to: sidecar.appending(path: "r.txt"), atomically: true, encoding: .utf8)

        let scanner = SessionScanner(home: home)
        let record = try #require(scanner.workbuddy().first)
        #expect(record.urls.count == 2)

        // 用假废纸篓代替真实 ~/.Trash：既验证"备份可恢复"的契约，又不碰用户磁盘上的废纸篓
        let trashDir = home.appending(path: "fake-trash")
        try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)
        let backup = home.appending(path: "WorkBuddy-backup-expected.db")
        #expect(scanner.trash([record],
                              trashFile: { url in
                                  try FileManager.default.moveItem(at: url, to: trashDir.appending(path: UUID().uuidString))
                              },
                              moveBackup: { url in
                                  try FileManager.default.moveItem(at: url, to: backup)
                              }) == 0)
        // 库备份留在假废纸篓里，可恢复
        #expect(FileManager.default.fileExists(atPath: backup.path))

        #expect(!FileManager.default.fileExists(atPath: record.mainFile.path))
        #expect(!FileManager.default.fileExists(atPath: sidecar.path))
        let remaining = try #require(SQLiteDatabase.openForReading(dbURL))
        #expect(remaining.rows("SELECT id FROM sessions")?.isEmpty == true)
        #expect(remaining.rows("SELECT session_id FROM session_usage")?.isEmpty == true)
    }
}
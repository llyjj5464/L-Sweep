// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import SweepCore

@Suite struct ZCodeTests {
    struct FakeSession {
        var id: String
        var title: String
        var directory = "/work/app"
        var updated: Int64 = 1_700_000_000_000
        var deleted: Int64 = 0
        var parent: String? = nil
        var taskType = "interactive"
    }

    /// 建一个仿真的 ZCode 数据目录：cli 库（session/message/part + 一张散表）、
    /// 桌面端索引库（tasks/task_group_members），结构按真实库的精简版。
    func makeZCodeHome(sessions: [FakeSession],
                       indexTasks: [(id: String, title: String, deleted: Int64)] = []) throws -> URL {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let dbURL = home.appending(path: ".zcode/cli/db/db.sqlite")
        try FileManager.default.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let db = try #require(SQLiteDatabase(url: dbURL, readOnly: false))
        try #require(db.run("CREATE TABLE session (id TEXT PRIMARY KEY, parent_id TEXT, directory TEXT, title TEXT, time_updated INTEGER, time_deleted INTEGER, task_type TEXT NOT NULL DEFAULT 'interactive')"))
        try #require(db.run("CREATE TABLE message (id TEXT PRIMARY KEY, session_id TEXT REFERENCES session(id) ON DELETE CASCADE, time_created INTEGER, data TEXT)"))
        try #require(db.run("CREATE TABLE part (id TEXT PRIMARY KEY, message_id TEXT, session_id TEXT, time_created INTEGER, data TEXT)"))
        try #require(db.run("CREATE TABLE todo (session_id TEXT, data TEXT)"))
        for s in sessions {
            try #require(db.run("INSERT INTO session VALUES (?,?,?,?,?,?,?)",
                                bindings: [s.id, s.parent ?? "", s.directory, s.title, "\(s.updated)", "\(s.deleted)", s.taskType]))
        }
        let indexURL = home.appending(path: ".zcode/v2/tasks-index.sqlite")
        try FileManager.default.createDirectory(at: indexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let index = try #require(SQLiteDatabase(url: indexURL, readOnly: false))
        try #require(index.run("CREATE TABLE tasks (task_id TEXT PRIMARY KEY, title TEXT, workspace_path TEXT, updated_at INTEGER, deleted INTEGER DEFAULT 0, searchable_text TEXT DEFAULT '')"))
        try #require(index.run("CREATE TABLE task_group_members (group_id TEXT, task_id TEXT)"))
        for t in indexTasks {
            try #require(index.run("INSERT INTO tasks VALUES (?,?,?,?,?,?)",
                                   bindings: [t.id, t.title, "/work/app", "1700000000000", "\(t.deleted)", "正文 \(t.id)"]))
            try #require(index.run("INSERT INTO task_group_members VALUES ('g1', ?)", bindings: [t.id]))
        }
        return home
    }

    /// 给会话补一条用户消息 + 文本分段。
    func addExchange(_ db: SQLiteDatabase, session: String, messageId: String, prompt: String, answer: String) throws {
        try #require(db.run("INSERT INTO message VALUES (?,?,?,?)",
                            bindings: [messageId, session, "1700000000000",
                                       #"{"role":"user","semantics":{"origin":"real_user"}}"#]))
        try #require(db.run("INSERT INTO part VALUES (?,?,?,?,?)",
                            bindings: ["p-\(messageId)", messageId, session, "1700000000000",
                                       #"{"type":"text","text":"\#(prompt)"}"#]))
        try #require(db.run("INSERT INTO message VALUES (?,?,?,?)",
                            bindings: ["a-\(messageId)", session, "1700000000001",
                                       #"{"role":"assistant"}"#]))
        try #require(db.run("INSERT INTO part VALUES (?,?,?,?,?)",
                            bindings: ["pa-\(messageId)", "a-\(messageId)", session, "1700000000001",
                                       #"{"type":"text","text":"\#(answer)"}"#]))
    }

    /// 会话列表来自 cli 库：标题、目录、软删除标记都取库里的；子代理会话不单独列出。
    @Test func scansSessionsAndExcludesSubagentChildren() throws {
        let home = try makeZCodeHome(sessions: [
            FakeSession(id: "sess_a", title: "活跃会话"),
            FakeSession(id: "sess_b", title: "已删会话", deleted: 1_700_000_100_000),
            FakeSession(id: "sess_child", title: "子代理", parent: "sess_a", taskType: "subagent_child"),
        ])
        defer { try? FileManager.default.removeItem(at: home) }
        let records = SessionScanner(home: home).zcode()
        #expect(records.map(\.sessionId).sorted() == ["sess_a", "sess_b"])
        let live = try #require(records.first { $0.sessionId == "sess_a" })
        #expect(live.title == "活跃会话")
        #expect(live.cwd == "/work/app")
        #expect(!live.softDeleted)
        #expect(live.resumeCommand == "cd '/work/app' && zcode --resume sess_a")
        #expect(try #require(records.first { $0.sessionId == "sess_b" }).softDeleted)
    }

    /// 标题为空时回退到第一条真实用户提问（跳过 synthetic 消息和注入内容）。
    @Test func titleFallsBackToFirstRealPrompt() throws {
        let home = try makeZCodeHome(sessions: [FakeSession(id: "sess_a", title: "")])
        defer { try? FileManager.default.removeItem(at: home) }
        let db = try #require(SQLiteDatabase(url: home.appending(path: ".zcode/cli/db/db.sqlite"), readOnly: false))
        // 合成的环境注入消息在前，真实提问在后
        try #require(db.run("INSERT INTO message VALUES ('m0','sess_a',1700000000000,?)",
                            bindings: [#"{"role":"user","synthetic":true}"#]))
        try #require(db.run("INSERT INTO part VALUES ('p0','m0','sess_a',1700000000000,?)",
                            bindings: [##"{"type":"text","text":"# Environment 注入"}"##]))
        try addExchange(db, session: "sess_a", messageId: "m1", prompt: "帮我梳理切换方案", answer: "好的")
        let record = try #require(SessionScanner(home: home).zcode().first)
        #expect(record.title == "帮我梳理切换方案")
    }

    /// 会话散在 cli 目录下的日志文件要算进会话大小，删除时一起移走。
    @Test func sessionFilesAreCollected() throws {
        let home = try makeZCodeHome(sessions: [FakeSession(id: "sess_a", title: "t")])
        defer { try? FileManager.default.removeItem(at: home) }
        let exec = home.appending(path: ".zcode/cli/exec/sess_a")
        let rollout = home.appending(path: ".zcode/cli/rollout/model-io-sess_a.jsonl")
        let artifacts = home.appending(path: ".zcode/cli/artifacts/sess_a")
        for url in [exec, artifacts] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try "log".write(to: url.appending(path: "out.log"), atomically: true, encoding: .utf8)
        }
        try FileManager.default.createDirectory(at: rollout.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{}\n".write(to: rollout, atomically: true, encoding: .utf8)
        let record = try #require(SessionScanner(home: home).zcode().first)
        #expect(Set(record.urls) == Set([exec, rollout, artifacts]))
    }

    /// 索引库里 cli 侧已没有的残留任务也要列出来；两边都有的会话只列一次。
    @Test func residualIndexTasksAreListedWithoutDuplicates() throws {
        let home = try makeZCodeHome(
            sessions: [FakeSession(id: "sess_a", title: "两边都有")],
            indexTasks: [
                (id: "sess_a", title: "两边都有", deleted: 0),
                (id: "sess_old", title: "残留任务", deleted: 0),
                (id: "sess_gone", title: "桌面端已删", deleted: 1),
            ])
        defer { try? FileManager.default.removeItem(at: home) }
        let records = SessionScanner(home: home).zcode()
        #expect(records.map(\.sessionId).sorted() == ["sess_a", "sess_gone", "sess_old"])
        let residual = try #require(records.first { $0.sessionId == "sess_old" })
        #expect(residual.title == "残留任务")
        #expect(residual.database == .zCodeIndex(home.appending(path: ".zcode/v2/tasks-index.sqlite")))
        #expect(!residual.softDeleted)
        #expect(try #require(records.first { $0.sessionId == "sess_gone" }).softDeleted)
        // 两边都有的会话按 cli 库那条算
        #expect(try #require(records.first { $0.sessionId == "sess_a" }).database
                == .zCode(home.appending(path: ".zcode/cli/db/db.sqlite")))
    }

    /// 对话内容来自 message/part 表；synthetic 消息和分段、注入的提问都不显示。
    @Test func transcriptFiltersSyntheticAndInjected() throws {
        let home = try makeZCodeHome(sessions: [FakeSession(id: "sess_a", title: "t")])
        defer { try? FileManager.default.removeItem(at: home) }
        let db = try #require(SQLiteDatabase(url: home.appending(path: ".zcode/cli/db/db.sqlite"), readOnly: false))
        try addExchange(db, session: "sess_a", messageId: "m1", prompt: "帮我看下这个目录", answer: "好的")
        // synthetic 整条消息（环境注入）
        try #require(db.run("INSERT INTO message VALUES ('m2','sess_a',1700000000002,?)",
                            bindings: [#"{"role":"user","synthetic":true}"#]))
        try #require(db.run("INSERT INTO part VALUES ('p2','m2','sess_a',1700000000002,?)",
                            bindings: [##"{"type":"text","text":"# Environment"}"##]))
        // 助手消息里的 synthetic 分段（模型自述）与正常分段混在一起
        try #require(db.run("INSERT INTO message VALUES ('m3','sess_a',1700000000003,?)",
                            bindings: [#"{"role":"assistant"}"#]))
        try #require(db.run("INSERT INTO part VALUES ('p3','m3','sess_a',1700000000003,?)",
                            bindings: [#"{"type":"text","text":"You are powered by ZCode.","synthetic":true}"#]))
        try #require(db.run("INSERT INTO part VALUES ('p4','m3','sess_a',1700000000004,?)",
                            bindings: [#"{"type":"text","text":"已完成"}"#]))
        let scanner = SessionScanner(home: home)
        let record = try #require(scanner.zcode().first)
        #expect(scanner.transcript(of: record).map(\.text) == ["帮我看下这个目录", "好的", "已完成"])
    }

    /// 删除会话：cli 库里父会话和子代理会话的所有行、索引库行、日志文件全部清掉，
    /// 两个库各留一份备份；别的会话不受影响。
    @Test func deletionRemovesSubtreeFilesAndIndexRows() throws {
        let home = try makeZCodeHome(
            sessions: [
                FakeSession(id: "sess_a", title: "要删的"),
                FakeSession(id: "sess_child", title: "子代理", parent: "sess_a", taskType: "subagent_child"),
                FakeSession(id: "sess_keep", title: "留下的"),
            ],
            indexTasks: [
                (id: "sess_a", title: "要删的", deleted: 0),
                (id: "sess_keep", title: "留下的", deleted: 0),
            ])
        defer { try? FileManager.default.removeItem(at: home) }
        let dbURL = home.appending(path: ".zcode/cli/db/db.sqlite")
        let db = try #require(SQLiteDatabase(url: dbURL, readOnly: false))
        try addExchange(db, session: "sess_a", messageId: "m1", prompt: "问", answer: "答")
        try addExchange(db, session: "sess_child", messageId: "m2", prompt: "子问", answer: "子答")
        try addExchange(db, session: "sess_keep", messageId: "m3", prompt: "别动我", answer: "好")
        try #require(db.run("INSERT INTO todo VALUES ('sess_a', 'x')"))
        try #require(db.run("INSERT INTO todo VALUES ('sess_child', 'x')"))
        try #require(db.run("INSERT INTO todo VALUES ('sess_keep', 'x')"))
        let exec = home.appending(path: ".zcode/cli/exec/sess_a")
        try FileManager.default.createDirectory(at: exec, withIntermediateDirectories: true)
        try "log".write(to: exec.appending(path: "out.log"), atomically: true, encoding: .utf8)

        let scanner = SessionScanner(home: home)
        let record = try #require(scanner.zcode().first { $0.sessionId == "sess_a" })
        let trashDir = home.appending(path: "fake-trash")
        try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)
        var backups: [URL] = []
        #expect(scanner.trash([record],
                              trashFile: { url in
                                  try FileManager.default.moveItem(at: url, to: trashDir.appending(path: UUID().uuidString))
                              },
                              moveBackup: { url in
                                  let dest = trashDir.appending(path: url.lastPathComponent)
                                  try FileManager.default.moveItem(at: url, to: dest)
                                  backups.append(dest)
                              }) == 0)
        // 两个库各留一份备份
        #expect(backups.contains { $0.lastPathComponent.hasPrefix("ZCode-backup-") })
        #expect(backups.contains { $0.lastPathComponent.hasPrefix("ZCodeIndex-backup-") })
        #expect(!FileManager.default.fileExists(atPath: exec.path))
        // cli 库：父会话和子代理会话的行全部清掉，留下的会话不受影响
        let remaining = try #require(SQLiteDatabase.openForReading(dbURL))
        #expect(remaining.rows("SELECT id FROM session")?.compactMap { $0["id"] as? String } == ["sess_keep"])
        #expect(Set(remaining.rows("SELECT session_id FROM message")?.compactMap { $0["session_id"] as? String } ?? []) == ["sess_keep"])
        #expect(Set(remaining.rows("SELECT session_id FROM part")?.compactMap { $0["session_id"] as? String } ?? []) == ["sess_keep"])
        #expect(remaining.rows("SELECT session_id FROM todo")?.compactMap { $0["session_id"] as? String } == ["sess_keep"])
        // 索引库：tasks 和 task_group_members 里的对应行清掉
        let index = try #require(SQLiteDatabase.openForReading(home.appending(path: ".zcode/v2/tasks-index.sqlite")))
        #expect(index.rows("SELECT task_id FROM tasks")?.compactMap { $0["task_id"] as? String } == ["sess_keep"])
        #expect(index.rows("SELECT task_id FROM task_group_members")?.compactMap { $0["task_id"] as? String } == ["sess_keep"])
    }

    /// 只删索引库残留行（cli 库里本来就没有的会话），不碰 cli 库。
    @Test func deletingResidualIndexTaskOnlyTouchesIndex() throws {
        let home = try makeZCodeHome(
            sessions: [FakeSession(id: "sess_a", title: "留下的")],
            indexTasks: [(id: "sess_old", title: "残留任务", deleted: 0)])
        defer { try? FileManager.default.removeItem(at: home) }
        let scanner = SessionScanner(home: home)
        let record = try #require(scanner.zcode().first { $0.sessionId == "sess_old" })
        #expect(scanner.trash([record],
                              trashFile: { _ in },
                              moveBackup: { try FileManager.default.removeItem(at: $0) }) == 0)
        let index = try #require(SQLiteDatabase.openForReading(home.appending(path: ".zcode/v2/tasks-index.sqlite")))
        #expect(index.rows("SELECT task_id FROM tasks")?.isEmpty == true)
        let cli = try #require(SQLiteDatabase.openForReading(home.appending(path: ".zcode/cli/db/db.sqlite")))
        #expect(cli.rows("SELECT id FROM session")?.count == 1)
    }

    /// 索引库损坏时照常列出 cli 会话，但要上报读取失败。
    @Test func corruptIndexIsReportedWhileCliSessionsRemain() throws {
        let home = try makeZCodeHome(sessions: [FakeSession(id: "sess_a", title: "t")])
        defer { try? FileManager.default.removeItem(at: home) }
        let indexURL = home.appending(path: ".zcode/v2/tasks-index.sqlite")
        try FileManager.default.removeItem(at: indexURL)
        try Data("not a sqlite database".utf8).write(to: indexURL)
        let outcome = SessionScanner(home: home).scan()
        #expect(outcome.records.contains { $0.sessionId == "sess_a" })
        #expect(outcome.failedTools == [.zcode])
    }
}

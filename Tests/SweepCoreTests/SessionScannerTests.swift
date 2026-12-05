// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import SweepCore

@Suite struct SessionScannerTests {
    /// 在临时目录里造一个假 home，覆盖所有工具及 OpenCode 两代存储。
    func makeFakeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        func write(_ rel: String, _ text: String) throws {
            let url = home.appending(path: rel)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try write(".codex/sessions/2026/08/01/rollout-2026-08-01T10-00-00-codex-1.jsonl", """
        {"type":"session_meta","payload":{"id":"codex-1","cwd":"/work/app"}}
        {"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"# AGENTS.md instructions for /work/app"}]}}
        {"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"修复登录页\\n第二行"}]}}
        {"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"好的"}]}}
        """)
        // Kimi 工作区目录名 = md5(工作目录路径)，kimi.json 里登记了这个路径
        try write(".kimi/kimi.json", #"{"work_dirs":[{"path":"/work/app","last_session_id":null}]}"#)
        let ws = md5Hex("/work/app")
        try write(".kimi/sessions/\(ws)/uuid-1/state.json", #"{"custom_title":"","title_generated":false}"#)
        try write(".kimi/sessions/\(ws)/uuid-1/wire.jsonl", """
        {"type":"metadata"}
        {"timestamp":1,"message":{"type":"TurnBegin","payload":{"user_input":[{"type":"text","text":"看下构建报错"}]}}}
        """)
        try write(".kimi/sessions/\(ws)/uuid-1/context.jsonl", """
        {"role":"_system_prompt","content":"system"}
        {"role":"user","content":"看下构建报错"}
        {"role":"assistant","content":[{"type":"think","think":"想想"},{"type":"text","text":"好的，我来看"}]}
        {"role":"tool","content":"ok"}
        """)
        try write(".claude/projects/-work-app/s1.jsonl", """
        {"type":"user","isMeta":true,"cwd":"/work/app","message":{"role":"user","content":"<local-command-caveat>x</local-command-caveat>"}}
        {"type":"user","cwd":"/work/app","message":{"role":"user","content":"写个测试"}}
        {"type":"assistant","cwd":"/work/app","message":{"role":"assistant","content":[{"type":"text","text":"好的"},{"type":"tool_use","name":"Bash"}]}}
        """)
        try write(".claude/projects/-work-app/s1/subagents/x.jsonl", "{}")

        let dshURL = home.appending(path: ".dsh/sessions/--work-app--/dsh-1/session.v4.jsonl.zstd")
        try FileManager.default.createDirectory(at: dshURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let dshData = try #require(Data(base64Encoded: "KLUv/QRYHQMA4kYWGoA5bfiGJRFBPchpEVN7Gjqh7zk2rGQb1LgngMZxVla9wCS0iPjytF0XPJzz+RsU2awUnsRKzfE5m8R2DJDzEvKLX4nNSEDR9DmRTXDrCpuZhFSvPl8t1owCAOPWaVuaVpUmoii1L/0EWDUEAOLHHCWQK40BKDOTjRy/1EiVja2VyPEjEi2Rk0SjtOHGkDALyaT+/XICgPdeNEmJr1yhyqLceHhTKpvJBeMQCgMHEtFYJJkTX4euId9Jd6KgcQVVjTPrPJK+8rYtGtkjYLkupB2fvKFuXBHNOV0EKnXWuTIe+xUFAJYCeapRiFE+SCAjBdADjkNujii1L/0EWJ0DAOJGGCGgKY0B+j8MQnUeEe8UYom0fbLuNiYNmFWdmdV9EqCGxgqAtZZhHXlUIJJnQnk+exu5hXtVrmoO24mGsY3we0k7t3Pj4rINBAR0J5N2Q/cidTsRqJpMYBWuJlX8ToVjdwIFAKpR3FF8WDhLKuJdgDJdBTdO"))
        try dshData.write(to: dshURL)

        try write(".minimax/v2/sessions/2026/12/01/10-00-00-000-session_x/manifest.json", #"{"sessionId":"mcode-1"}"#)
        try write(".minimax/v2/sessions/2026/12/01/10-00-00-000-session_x/messages.jsonl", """
        {"role":"user","content":"检查 MCode 会话"}
        {"role":"assistant","content":[{"type":"text","text":"MCode 回复"}]}
        """)
        let mcodeDBURL = home.appending(path: ".minimax/v2/sqlite/runtime-state.sqlite")
        try FileManager.default.createDirectory(at: mcodeDBURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let mcodeDB = try #require(SQLiteDatabase(url: mcodeDBURL, readOnly: false))
        try #require(mcodeDB.run("CREATE TABLE local_runtime_sessions (session_id TEXT PRIMARY KEY, record_json TEXT, updated_at_ms INTEGER, title TEXT, workspace_dir TEXT, history_relative_dir TEXT)"))
        try #require(mcodeDB.run("INSERT INTO local_runtime_sessions VALUES ('mcode-1', '{}', 1000, NULL, '/work/app', '2026/12/01/10-00-00-000-session_x')"))
        try #require(mcodeDB.run("INSERT INTO local_runtime_sessions VALUES ('mcode-db-1', '{}', 2000, NULL, '/work/app', NULL)"))
        try #require(mcodeDB.run("INSERT INTO local_runtime_sessions VALUES ('mcode-legacy-1', '{}', 1500, NULL, '/work/app', NULL)"))
        try #require(mcodeDB.run("CREATE TABLE local_runtime_message_rows (id INTEGER PRIMARY KEY, session_id TEXT, data_json TEXT)"))
        try #require(mcodeDB.run("INSERT INTO local_runtime_message_rows VALUES (1, 'mcode-db-1', ?)", bindings: [#"{"role":"user","content":"数据库里的 MCode 会话"}"#]))
        try #require(mcodeDB.run("INSERT INTO local_runtime_message_rows VALUES (2, 'mcode-db-1', ?)", bindings: [#"{"role":"assistant","content":[{"type":"text","text":"数据库回复"}]}"#]))
        try #require(mcodeDB.run("CREATE TABLE local_runtime_messages (session_id TEXT PRIMARY KEY, display_messages_json TEXT, pi_history_json TEXT)"))
        try #require(mcodeDB.run("INSERT INTO local_runtime_messages VALUES ('mcode-legacy-1', ?, '[]')", bindings: [#"[{"role":"user","content":"旧版 MCode 会话"},{"role":"assistant","content":"旧版回复"}]"#]))

        try write(".pi/agent/sessions/--work-app--/2026-12-01T10-00-00-000Z_pi-1.jsonl", """
        {"type":"session","version":3,"id":"pi-1","timestamp":"2026-12-01T10:00:00.000Z","cwd":"/work/app"}
        {"type":"message","id":"u1","parentId":null,"message":{"role":"user","content":"第一条 Pi 消息"}}
        {"type":"message","id":"a1","parentId":"u1","message":{"role":"assistant","content":[{"type":"text","text":"Pi 回复"}]}}
        {"type":"session_info","id":"n1","parentId":"a1","name":"Pi 会话"}
        """)

        let openCodeURL = home.appending(path: ".local/share/opencode/opencode.db")
        try FileManager.default.createDirectory(at: openCodeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let openCodeDB = try #require(SQLiteDatabase(url: openCodeURL, readOnly: false))
        try #require(openCodeDB.run("CREATE TABLE session (id TEXT PRIMARY KEY, title TEXT, directory TEXT, time_updated INTEGER)"))
        try #require(openCodeDB.run("CREATE TABLE message (id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER, data TEXT)"))
        try #require(openCodeDB.run("CREATE TABLE part (id TEXT PRIMARY KEY, session_id TEXT, message_id TEXT, time_created INTEGER, data TEXT)"))
        try #require(openCodeDB.run("INSERT INTO session VALUES ('opencode-v1', '旧版会话', '/work/app', 1000)"))
        try #require(openCodeDB.run("INSERT INTO message VALUES ('m1', 'opencode-v1', 1000, ?)", bindings: [#"{"role":"user"}"#]))
        try #require(openCodeDB.run("INSERT INTO part VALUES ('p1', 'opencode-v1', 'm1', 1000, ?)", bindings: [#"{"type":"text","text":"旧版 OpenCode"}"#]))
        try #require(openCodeDB.run("CREATE TABLE session_v2 (id TEXT PRIMARY KEY, title TEXT, directory TEXT, time_updated INTEGER)"))
        try #require(openCodeDB.run("CREATE TABLE session_message (id TEXT PRIMARY KEY, session_id TEXT, type TEXT, seq INTEGER, data TEXT)"))
        try #require(openCodeDB.run("CREATE TABLE session_part (session_id TEXT, message_id TEXT, ordinal INTEGER, time_created INTEGER, data TEXT)"))
        try #require(openCodeDB.run("INSERT INTO session_v2 VALUES ('opencode-v2', '新版会话', '/work/app', 2000)"))
        try #require(openCodeDB.run("INSERT INTO session_message VALUES ('m2', 'opencode-v2', 'user', 0, ?)", bindings: [#"{"time":{"created":1000},"text":"新版 OpenCode","files":[]}"#]))
        try #require(openCodeDB.run("INSERT INTO session_message VALUES ('m3', 'opencode-v2', 'assistant', 1, ?)", bindings: [#"{"content":[{"type":"text","text":"OpenCode 回复"}]}"#]))
        try #require(openCodeDB.run("INSERT INTO session_message VALUES ('m4', 'opencode-v2', 'assistant', 2, ?)", bindings: [#"{"content":[]}"#]))
        try #require(openCodeDB.run("INSERT INTO session_part VALUES ('opencode-v2', 'm4', 0, 2000, ?)", bindings: [#"{"type":"text","text":"分表里的 OpenCode 回复"}"#]))

        let miMoURL = home.appending(path: ".local/share/mimocode/mimocode.db")
        try FileManager.default.createDirectory(at: miMoURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let miMoDB = try #require(SQLiteDatabase(url: miMoURL, readOnly: false))
        try #require(miMoDB.run("CREATE TABLE session (id TEXT PRIMARY KEY, title TEXT, directory TEXT, time_updated INTEGER)"))
        try #require(miMoDB.run("CREATE TABLE message (id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER, data TEXT)"))
        try #require(miMoDB.run("CREATE TABLE part (id TEXT PRIMARY KEY, session_id TEXT, message_id TEXT, time_created INTEGER, data TEXT)"))
        try #require(miMoDB.run("INSERT INTO session VALUES ('mimocode-1', 'MiMo 会话', '/work/app', 3000)"))
        try #require(miMoDB.run("INSERT INTO message VALUES ('mm1', 'mimocode-1', 1000, ?)", bindings: [#"{"role":"user"}"#]))
        try #require(miMoDB.run("INSERT INTO part VALUES ('mp1', 'mimocode-1', 'mm1', 1000, ?)", bindings: [#"{"type":"text","text":"MiMo 用户消息"}"#]))
        try #require(miMoDB.run("INSERT INTO message VALUES ('mm2', 'mimocode-1', 2000, ?)", bindings: [#"{"role":"assistant"}"#]))
        try #require(miMoDB.run("INSERT INTO part VALUES ('mp2', 'mimocode-1', 'mm2', 2000, ?)", bindings: [#"{"type":"text","text":"MiMo 回复"}"#]))
        return home
    }

    func find(_ found: [SessionRecord], _ tool: SessionTool) throws -> SessionRecord {
        try #require(found.first { $0.tool == tool })
    }

    @Test func scansAllSupportedToolsWithTitlesAndDirectories() throws {
        let home = try makeFakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let found = SessionScanner(home: home).scan().records

        #expect(found.count == 11)
        let codex = try find(found, .codex)
        #expect(codex.title == "修复登录页")
        #expect(codex.cwd == "/work/app")

        let kimi = try find(found, .kimi)
        #expect(kimi.title == "看下构建报错")
        #expect(kimi.cwd == "/work/app")

        let claude = try find(found, .claude)
        #expect(claude.title == "写个测试")
        #expect(claude.projectLabel == "/work/app")

        #expect(try find(found, .dsh).title == "整理 DSH 会话")
        #expect(found.first { $0.sessionId == "mcode-1" }?.title == "检查 MCode 会话")
        #expect(found.first { $0.sessionId == "mcode-1" }?.cwd == "/work/app")
        #expect(found.first { $0.sessionId == "mcode-db-1" }?.title == "数据库里的 MCode 会话")
        #expect(found.first { $0.sessionId == "mcode-legacy-1" }?.title == "旧版 MCode 会话")
        #expect(try find(found, .mimocode).title == "MiMo 会话")
        #expect(try find(found, .mimocode).cwd == "/work/app")
        #expect(try find(found, .pi).title == "Pi 会话")
        #expect(found.filter { $0.tool == .opencode }.count == 2)
        #expect(found.first { $0.sessionId == "opencode-v2" }?.title == "新版会话")
    }

    @Test func deletionScopeIncludesSidecars() throws {
        let home = try makeFakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let found = SessionScanner(home: home).scan().records

        let kimi = try find(found, .kimi)
        #expect(kimi.urls.map(\.lastPathComponent) == ["uuid-1"])

        let claude = try find(found, .claude)
        #expect(claude.urls.count == 2)
        #expect(claude.bytes > 0)
    }

    @Test func resumeCommandsCdIntoDirectory() throws {
        let home = try makeFakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let found = SessionScanner(home: home).scan().records

        #expect(try find(found, .codex).resumeCommand == "cd '/work/app' && codex resume codex-1")
        #expect(try find(found, .kimi).resumeCommand == "cd '/work/app' && kimi --session uuid-1")
        #expect(try find(found, .claude).resumeCommand == "cd '/work/app' && claude --resume s1")
        #expect(try find(found, .dsh).resumeCommand == "cd '/work/app' && dsh --profile tui --resume dsh-1")
        #expect(found.first { $0.sessionId == "mcode-1" }?.resumeCommand == "cd '/work/app' && mcode --session mcode-1")
        #expect(found.first { $0.sessionId == "mcode-db-1" }?.resumeCommand == "cd '/work/app' && mcode --session mcode-db-1")
        #expect(try find(found, .mimocode).resumeCommand == "cd '/work/app' && mimo --session mimocode-1")
        #expect(try find(found, .pi).resumeCommand == "cd '/work/app' && pi --session pi-1")
        #expect(found.first { $0.sessionId == "opencode-v2" }?.resumeCommand == "cd '/work/app' && opencode --session opencode-v2")
    }

    @Test func resumeCommandWithoutDirectoryOmitsCd() {
        let rec = SessionRecord(id: "x", tool: .kimi, sessionId: "u", title: "t", cwd: nil,
                                modified: .now, bytes: 0, mainFile: URL(fileURLWithPath: "/x"), urls: [])
        #expect(rec.resumeCommand == "kimi --session u")
        #expect(shellQuote("a'b") == "'a'\\''b'")
    }

    @Test func transcriptsKeepOnlyUserAndAssistantText() throws {
        let home = try makeFakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let scanner = SessionScanner(home: home)
        let found = scanner.scan().records

        let codex = scanner.transcript(of: try find(found, .codex))
        #expect(codex.map(\.text) == ["修复登录页\n第二行", "好的"])
        #expect(codex.map(\.isUser) == [true, false])

        let kimi = scanner.transcript(of: try find(found, .kimi))
        #expect(kimi.map(\.text) == ["看下构建报错", "好的，我来看"])

        let claude = scanner.transcript(of: try find(found, .claude))
        #expect(claude.map(\.text) == ["写个测试", "好的"])

        #expect(scanner.transcript(of: try find(found, .dsh)).map(\.text) == ["整理 DSH 会话", "已完成"])
        let mcodeFile = try #require(found.first { $0.sessionId == "mcode-1" })
        let mcodeDatabase = try #require(found.first { $0.sessionId == "mcode-db-1" })
        let mcodeLegacy = try #require(found.first { $0.sessionId == "mcode-legacy-1" })
        #expect(scanner.transcript(of: mcodeFile).map(\.text) == ["检查 MCode 会话", "MCode 回复"])
        #expect(scanner.transcript(of: mcodeDatabase).map(\.text) == ["数据库里的 MCode 会话", "数据库回复"])
        #expect(scanner.transcript(of: mcodeLegacy).map(\.text) == ["旧版 MCode 会话", "旧版回复"])
        #expect(scanner.transcript(of: try find(found, .mimocode)).map(\.text) == ["MiMo 用户消息", "MiMo 回复"])
        #expect(scanner.transcript(of: try find(found, .pi)).map(\.text) == ["第一条 Pi 消息", "Pi 回复"])
        let openCodeV1 = found.first { $0.sessionId == "opencode-v1" }
        let openCodeV2 = found.first { $0.sessionId == "opencode-v2" }
        #expect(scanner.transcript(of: try #require(openCodeV1)).map(\.text) == ["旧版 OpenCode"])
        #expect(scanner.transcript(of: try #require(openCodeV2)).map(\.text) == ["新版 OpenCode", "OpenCode 回复", "分表里的 OpenCode 回复"])
    }

    @Test func openCodeDeletionKeepsOtherSessionsAndReadableBackup() throws {
        let home = try makeFakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let scanner = SessionScanner(home: home)
        let database = home.appending(path: ".local/share/opencode/opencode.db")
        let backup = home.appending(path: "opencode-backup.db")

        #expect(scanner.deleteOpenCode(["opencode-v1"], database: database, moveBackup: { url in
            try FileManager.default.moveItem(at: url, to: backup)
        }))
        #expect(scanner.opencode().map(\.sessionId) == ["opencode-v2"])

        let backupDB = try #require(SQLiteDatabase(url: backup))
        #expect(backupDB.rows("SELECT id FROM session")?.count == 1)
        #expect(backupDB.rows("SELECT id FROM session_v2")?.count == 1)
    }

    /// 运行中的 agent 持有写锁时，删除必须整体失败、数据保持不变，
    /// 不能出现“删了一半”或误报成功。
    @Test func deletionFailsSafelyWhileDatabaseIsLocked() throws {
        let home = try makeFakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let scanner = SessionScanner(home: home)
        let database = home.appending(path: ".local/share/opencode/opencode.db")

        // 模拟运行中的 agent：另一个连接持有写事务
        let locker = try #require(SQLiteDatabase(url: database, readOnly: false))
        #expect(locker.run("BEGIN IMMEDIATE"))

        var backupMoved = false
        let deleted = scanner.deleteOpenCode(["opencode-v1"], database: database, moveBackup: { url in
            backupMoved = true
            try FileManager.default.moveItem(at: url, to: home.appending(path: "locked-backup.db"))
        })
        #expect(!deleted)
        _ = locker.run("ROLLBACK")

        // 数据原封不动，两个会话都还在
        #expect(scanner.opencode().map(\.sessionId).sorted() == ["opencode-v1", "opencode-v2"])
        // 已知行为：备份在拿锁之前就移走了，失败时也会留下一份备份（README 已说明）
        #expect(backupMoved)
    }

    @Test func mcodeScansProfileDirectories() throws {
        let home = try makeFakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = home.appending(path: ".minimax-work/v2/sessions/2026/12/02/profile-session")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try #"{"sessionId":"profile-1"}"#.write(to: dir.appending(path: "manifest.json"), atomically: true, encoding: .utf8)
        try #"{"role":"user","content":"Profile 里的 MCode"}"#.write(to: dir.appending(path: "messages.jsonl"), atomically: true, encoding: .utf8)

        let found = SessionScanner(home: home).mcode().first { $0.sessionId == "profile-1" }
        #expect(found?.title == "Profile 里的 MCode")
    }

    @Test func mcodeDeletionRemovesDatabaseMessagesAndKeepsBackup() throws {
        let home = try makeFakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let scanner = SessionScanner(home: home)
        let database = home.appending(path: ".minimax/v2/sqlite/runtime-state.sqlite")
        let backup = home.appending(path: "mcode-backup.db")

        #expect(scanner.deleteMCode(["mcode-db-1", "mcode-legacy-1"], database: database, moveBackup: { url in
            try FileManager.default.moveItem(at: url, to: backup)
        }))
        #expect(FileManager.default.fileExists(atPath: backup.path))
        #expect(scanner.mcode().map(\.sessionId) == ["mcode-1"])

        let backupDB = try #require(SQLiteDatabase(url: backup))
        #expect(backupDB.rows("SELECT session_id FROM local_runtime_sessions")?.count == 3)
        #expect(backupDB.rows("SELECT id FROM local_runtime_message_rows")?.count == 2)
    }

    @Test func missingToolDirectoriesGiveEmptyList() {
        let empty = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        #expect(SessionScanner(home: empty).scan().records.isEmpty)
    }

    @Test func htmlLikeUserMessagesAreNotTreatedAsInjected() throws {
        let home = try makeFakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let scanner = SessionScanner(home: home)
        // 以 < 开头的正常提问（HTML/XML 代码片段）不能被当成系统注入
        #expect(scanner.realPrompt("<html><body>hi</body></html>") != nil)
        #expect(scanner.realPrompt("<user> 这个标签怎么写") != nil)
        // 已知注入前缀仍然被过滤
        #expect(scanner.realPrompt("<environment_context>x</environment_context>") == nil)
        #expect(scanner.realPrompt("<command-name>/clear</command-name>") == nil)
        #expect(scanner.realPrompt("# AGENTS.md instructions for /work/app") == nil)
    }

    @Test func unreadableDatabaseIsReportedInsteadOfSilentlyEmpty() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let dbURL = home.appending(path: ".local/share/opencode/opencode.db")
        try FileManager.default.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a sqlite database".utf8).write(to: dbURL)
        let outcome = SessionScanner(home: home).scan()
        #expect(outcome.failedTools == [.opencode])
        #expect(outcome.records.isEmpty)
    }
}

// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// 共享库删除前的准备：读写连接已打开，整库备份已经移进废纸篓。
/// 备份和删除用同一个连接，语义与以前一致。
struct DatabaseBackup {
    let database: SQLiteDatabase
}

extension SessionScanner {
    func opencode() -> [SessionRecord] { opencode(reportFailure: {}) }

    func opencode(reportFailure: () -> Void) -> [SessionRecord] {
        let url = home.appending(path: ".local/share/opencode/opencode.db")
        // 库文件不存在 = 这个工具没装过，不算失败；存在却读不了才上报
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard let db = SQLiteDatabase.openForReading(url) else {
            reportFailure()
            return []
        }
        var records: [String: SessionRecord] = [:]
        for version in [1, 2] {
            let database = version == 1 ? SessionDatabase.openCodeV1(url) : .openCodeV2(url)
            for record in sqliteSessionRecords(db: db, url: url, version: version, tool: .opencode, database: database) {
                if records[record.sessionId] == nil || records[record.sessionId]!.modified < record.modified {
                    records[record.sessionId] = record
                }
            }
        }
        return Array(records.values)
    }

    func mimocode() -> [SessionRecord] { mimocode(reportFailure: {}) }

    func mimocode(reportFailure: () -> Void) -> [SessionRecord] {
        let url = home.appending(path: ".local/share/mimocode/mimocode.db")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard let db = SQLiteDatabase.openForReading(url) else {
            reportFailure()
            return []
        }
        return sqliteSessionRecords(db: db, url: url, version: 1, tool: .mimocode, database: .miMoCode(url))
    }

    private func sqliteSessionRecords(db: SQLiteDatabase, url: URL, version: Int,
                                      tool: SessionTool, database: SessionDatabase) -> [SessionRecord] {
        let table = version == 1 ? "session" : "session_v2"
        let messageTable = version == 1 ? "message" : "session_message"
        let partTable = version == 1 ? "part" : "session_part"
        guard db.tableExists(table), db.tableExists(messageTable) else { return [] }
        let size = db.tableExists(partTable)
            ? "COALESCE((SELECT SUM(length(m.data)) FROM \(messageTable) m WHERE m.session_id = s.id), 0) + COALESCE((SELECT SUM(length(p.data)) FROM \(partTable) p WHERE p.session_id = s.id), 0)"
            : "COALESCE((SELECT SUM(length(m.data)) FROM \(messageTable) m WHERE m.session_id = s.id), 0)"
        let rows = db.rows("SELECT s.id, s.title, s.directory, s.time_updated, \(size) AS bytes FROM \(table) s") ?? []
        return rows.compactMap { row in
            guard let id = row["id"] as? String, !id.isEmpty else { return nil }
            let modified = Date(timeIntervalSince1970: Double(row["time_updated"] as? Int64 ?? 0) / 1_000)
            let title = (row["title"] as? String).flatMap(realPrompt) ?? "（无标题）"
            return SessionRecord(
                id: "\(url.path)#\(id)", tool: tool, sessionId: id, title: title,
                cwd: row["directory"] as? String, modified: modified,
                bytes: row["bytes"] as? Int64 ?? 0, mainFile: url, urls: [], database: database
            )
        }
    }

    func openCodeTranscript(of session: SessionRecord) -> [TranscriptMessage] {
        guard let database = session.database, let db = SQLiteDatabase.openForReading(database.url) else { return [] }
        switch database {
        case .openCodeV1, .miMoCode:
            let messages = db.rows("SELECT id, data FROM message WHERE session_id = ? ORDER BY time_created, id", bindings: [session.sessionId]) ?? []
            let parts = db.rows("SELECT message_id, data FROM part WHERE session_id = ? ORDER BY time_created, id", bindings: [session.sessionId]) ?? []
            let partsByMessage = Dictionary(grouping: parts, by: { $0["message_id"] as? String ?? "" })
            var transcript: [TranscriptMessage] = []
            for row in messages {
                guard let id = row["id"] as? String,
                      let message = jsonObject(row["data"] as? String),
                      let role = message["role"] as? String, role == "user" || role == "assistant" else { continue }
                let text = (partsByMessage[id] ?? []).compactMap { part -> String? in
                    guard let obj = jsonObject(part["data"] as? String), obj["type"] as? String == "text" else { return nil }
                    return obj["text"] as? String
                }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if let message = transcriptMessage(role: role, text: text, index: transcript.count) {
                    transcript.append(message)
                }
            }
            return transcript
        case .openCodeV2:
            let messages = db.rows("SELECT id, type, data FROM session_message WHERE session_id = ? ORDER BY seq", bindings: [session.sessionId]) ?? []
            let parts = db.rows("SELECT message_id, data FROM session_part WHERE session_id = ? ORDER BY time_created, ordinal", bindings: [session.sessionId]) ?? []
            let partsByMessage = Dictionary(grouping: parts, by: { $0["message_id"] as? String ?? "" })
            var transcript: [TranscriptMessage] = []
            for row in messages {
                guard let id = row["id"] as? String,
                      let role = row["type"] as? String, role == "user" || role == "assistant",
                      let object = jsonObject(row["data"] as? String) else { continue }
                let data = object["data"] as? [String: Any] ?? object
                let inlineText = role == "user" ? data["text"] as? String ?? "" : joinedText(data["content"])
                let partText = (partsByMessage[id] ?? []).compactMap { part -> String? in
                    guard let obj = jsonObject(part["data"] as? String), obj["type"] as? String == "text" else { return nil }
                    return obj["text"] as? String
                }.joined(separator: "\n")
                let text = [inlineText, partText].filter { !$0.isEmpty }.joined(separator: "\n")
                if let message = transcriptMessage(role: role, text: text.trimmingCharacters(in: .whitespacesAndNewlines), index: transcript.count) {
                    transcript.append(message)
                }
            }
            return transcript
        case .mCode:
            return []
        case .workBuddy:
            // WorkBuddy 的对话内容在 jsonl 里，不在数据库里。
            return []
        case .hermes, .openClaw, .zCode, .zCodeIndex:
            return []
        }
    }

    /// ZCode 的对话在 cli 库的 message/part 表里。索引库残留行（zCodeIndex）没有正文可看。
    func zcodeTranscript(of session: SessionRecord) -> [TranscriptMessage] {
        guard let database = session.database, case .zCode(let url) = database,
              let db = SQLiteDatabase.openForReading(url) else { return [] }
        return zcodeMessages(db: db, session: session.sessionId)
    }

    /// ZCode 会话里的用户/助手文本。整条消息或单个分段带 synthetic 标记的是运行时注入
    /// （环境信息、模型自述等），跳过；扫描路径的标题回退也用这份结果取第一条真实提问。
    func zcodeMessages(db: SQLiteDatabase, session id: String) -> [TranscriptMessage] {
        let messages = db.rows("SELECT id, data FROM message WHERE session_id = ? ORDER BY time_created, id", bindings: [id]) ?? []
        let parts = db.rows("SELECT message_id, data FROM part WHERE session_id = ? ORDER BY time_created, id", bindings: [id]) ?? []
        let partsByMessage = Dictionary(grouping: parts, by: { $0["message_id"] as? String ?? "" })
        var transcript: [TranscriptMessage] = []
        for row in messages {
            guard let messageId = row["id"] as? String,
                  let data = row["data"] as? String,
                  let message = jsonObject(data) as? [String: Any],
                  message["synthetic"] as? Bool != true,
                  let role = message["role"] as? String, role == "user" || role == "assistant" else { continue }
            let text = (partsByMessage[messageId] ?? []).compactMap { part -> String? in
                guard let data = part["data"] as? String,
                      let obj = jsonObject(data) as? [String: Any],
                      obj["type"] as? String == "text", obj["synthetic"] as? Bool != true else { return nil }
                return obj["text"] as? String
            }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if let message = transcriptMessage(role: role, text: text, index: transcript.count) {
                transcript.append(message)
            }
        }
        return transcript
    }

    /// Hermes / OpenClaw 的对话直接在各自的 SQLite 里。
    func databaseTranscript(of session: SessionRecord) -> [TranscriptMessage] {
        guard let database = session.database, let db = SQLiteDatabase.openForReading(database.url) else { return [] }
        switch database {
        case .hermes:
            let rows = db.rows("SELECT role, content FROM messages WHERE session_id = ? AND active != 0 ORDER BY timestamp", bindings: [session.sessionId]) ?? []
            var transcript: [TranscriptMessage] = []
            for row in rows {
                guard let role = row["role"] as? String, role == "user" || role == "assistant" else { continue }
                let parsed = (row["content"] as? String).flatMap { jsonValue($0) } ?? row["content"]
                let text = joinedText(parsed).trimmingCharacters(in: .whitespacesAndNewlines)
                if let message = transcriptMessage(role: role, text: text, index: transcript.count) {
                    transcript.append(message)
                }
            }
            return transcript
        case .openClaw:
            // agent 目录 = 库文件往上两级（agents/<agent>/）；冷归档在 sessions/cold/ 下。
            let agent = database.url.deletingLastPathComponent().deletingLastPathComponent()
            var transcript: [TranscriptMessage] = []
            for obj in openclawEvents(db: db, agent: agent, session: session.sessionId) {
                guard obj["type"] as? String == "message",
                      let message = obj["message"] as? [String: Any],
                      let role = message["role"] as? String, role == "user" || role == "assistant" else { continue }
                let text = joinedText(message["content"]).trimmingCharacters(in: .whitespacesAndNewlines)
                if let m = transcriptMessage(role: role, text: text, index: transcript.count) {
                    transcript.append(m)
                }
            }
            return transcript
        default:
            return []
        }
    }

    // MARK: - 删除

    /// 把会话移入废纸篓；共享数据库先整体备份，再只删除选中的记录。
    ///
    /// 顺序固定是：**备份 → 移文件 → 事务删除**。混合型会话（WorkBuddy、MCode 的文件部分）既有文件
    /// 又有库记录，必须先把库备份进废纸篓再动文件：反过来做的话，备份一旦失败，文件已经进了废纸篓
    /// 而库里的记录还在，留下撕裂状态。某个库备份失败时，涉及它的会话整体跳过（文件也不动）；
    /// 某个会话的文件移不走时，它的库记录也不删，留给用户重试。
    ///
    /// - Parameters:
    ///   - trashFile: 把一个文件 / 目录移入废纸篓。测试里换成移到临时目录，不碰真实的废纸篓。
    ///   - moveBackup: 把整库备份文件移入废纸篓。
    public func trash(_ sessions: [SessionRecord],
                      trashFile: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
                      moveBackup: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> Int {
        var failed = Set<String>()

        // 1) 先把涉及的共享库逐个备份进废纸篓
        let databaseSessions = sessions.filter { $0.database != nil }
        let groups = Dictionary(grouping: databaseSessions, by: { $0.database!.url.path })
        var backups: [String: DatabaseBackup] = [:]
        for (path, records) in groups {
            let prefix = Self.backupPrefix(for: records.first?.database)
            if let backup = Self.makeDatabaseBackup(for: URL(fileURLWithPath: path), prefix: prefix, moveBackup: moveBackup) {
                backups[path] = backup
            }
        }

        // 2) 再移文件。库备份失败的会话不动文件
        for record in sessions where !record.urls.isEmpty {
            if let database = record.database, backups[database.url.path] == nil {
                failed.insert(record.id)
                continue
            }
            for url in Set(record.urls) {
                do { try trashFile(url) } catch { failed.insert(record.id) }
            }
        }

        // 3) 最后事务删除库记录；备份没成功的库、文件没移走的会话都不动
        for (path, records) in groups {
            guard let backup = backups[path] else {
                failed.formUnion(records.map(\.id))
                continue
            }
            let deletable = records.filter { !failed.contains($0.id) }
            guard !deletable.isEmpty else { continue }
            let url = URL(fileURLWithPath: path)
            let ids = deletable.map(\.sessionId)
            let deleted: Bool
            switch deletable.first?.database {
            case .mCode:
                deleted = deleteMCode(ids, database: url, backup: backup)
            case .miMoCode:
                deleted = deleteDatabaseSessions(ids, database: url, backupPrefix: "MiMoCode", tables: ["session"], backup: backup)
            case .openCodeV1, .openCodeV2:
                deleted = deleteOpenCode(ids, database: url, backup: backup)
            case .workBuddy:
                deleted = deleteWorkBuddy(ids, database: url, backup: backup)
            case .hermes:
                // sessions 表主键是 id，消息散在带 session_id 列的表里（同 MCode 的扫荡式删除）。
                deleted = deleteDatabaseSessions(ids, database: url, backupPrefix: "Hermes",
                                                 tables: ["sessions"],
                                                 sweepSessionIDTables: true, backup: backup)
            case .openClaw:
                // session_windows 是会话主表（主键 session_id），其余带 session_id 列的表扫荡删除。
                deleted = deleteDatabaseSessions(ids, database: url, backupPrefix: "OpenClaw",
                                                 tables: ["session_windows"], idColumn: "session_id",
                                                 sweepSessionIDTables: true, backup: backup)
            case .zCode:
                deleted = deleteZCode(ids, database: url, backup: backup, moveBackup: moveBackup)
            case .zCodeIndex:
                deleted = deleteZCodeIndex(ids, database: url, backup: backup, moveBackup: moveBackup)
            case nil:
                deleted = false
            }
            if !deleted { failed.formUnion(deletable.map(\.id)) }
        }
        return failed.count
    }

    private static func backupPrefix(for database: SessionDatabase?) -> String {
        switch database {
        case .mCode: "MCode"
        case .miMoCode: "MiMoCode"
        case .openCodeV1, .openCodeV2: "OpenCode"
        case .workBuddy: "WorkBuddy"
        case .hermes: "Hermes"
        case .openClaw: "OpenClaw"
        case .zCode: "ZCode"
        case .zCodeIndex: "ZCodeIndex"
        case nil: "Database"
        }
    }

    /// 打开读写连接并完成整库备份（移入废纸篓）。任何一步失败返回 nil，不留半成品。
    static func makeDatabaseBackup(for url: URL, prefix: String,
                                   moveBackup: (URL) throws -> Void) -> DatabaseBackup? {
        // 不带 CREATE：库文件不在就别建空库，否则会"删成功"一个根本不存在的库
        guard let db = SQLiteDatabase(url: url, readOnly: false, create: false) else { return nil }
        let backupURL = FileManager.default.temporaryDirectory.appending(path: "\(prefix)-backup-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: backupURL) }
        guard db.backup(to: backupURL) else { return nil }
        do { try moveBackup(backupURL) } catch { return nil }
        return DatabaseBackup(database: db)
    }

    /// MCode 的库没有统一的级联删除：会话数据散在几十张带 `session_id` 列的表里（本机实测 59 张），
    /// 只有十几张对外键设了 ON DELETE CASCADE，全文索引表（FTS5）更没有任何触发器维护。
    /// 只删固定的三张表会留下大量孤儿行，已删会话在 MCode 自己的搜索里仍然能搜到。
    /// 所以除会话表外，还按表结构动态发现所有带 `session_id` 列的表逐个删。
    func deleteMCode(_ ids: [String], database url: URL, backup: DatabaseBackup? = nil,
                     moveBackup: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> Bool {
        // MCode 的所有会话表主键都是 session_id（没有 id 列）。注意 SQLite 会把解析不到列名的
        // 双引号串退化成字符串字面量——WHERE "id" = ? 只会静默删 0 行而不报错，列名必须写对。
        deleteDatabaseSessions(ids, database: url, backupPrefix: "MCode",
                               tables: ["local_runtime_sessions"],
                               idColumn: "session_id",
                               sweepSessionIDTables: true,
                               backup: backup, moveBackup: moveBackup)
    }

    /// 库里所有带 `session_id` 列的表（含 FTS5 虚表——它在 sqlite_master 里的 type 也是 table）。
    func sessionIDTables(in db: SQLiteDatabase) -> [String] {
        db.rows("SELECT m.name FROM sqlite_master m JOIN pragma_table_info(m.name) p ON p.name = 'session_id' WHERE m.type = 'table' ORDER BY m.name")?
            .compactMap { $0["name"] as? String } ?? []
    }

    func deleteOpenCode(_ ids: [String], database url: URL, backup: DatabaseBackup? = nil,
                        moveBackup: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> Bool {
        deleteDatabaseSessions(ids, database: url, backupPrefix: "OpenCode", tables: ["session_v2", "session"], backup: backup, moveBackup: moveBackup)
    }

    /// 删除 WorkBuddy 会话在数据库里的记录。
    ///
    /// WorkBuddy 的库没有外键，sessions / session_usage / session_turn_interruptions 三张表
    /// 都得显式删；前两列名不同（sessions 用 id，另两张用 session_id）。
    func deleteWorkBuddy(_ ids: [String], database url: URL, backup: DatabaseBackup? = nil,
                        moveBackup: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> Bool {
        deleteDatabaseSessions(ids, database: url, backupPrefix: "WorkBuddy",
                               tables: ["sessions", "session_usage", "session_turn_interruptions"],
                               idColumns: ["session_usage": "session_id", "session_turn_interruptions": "session_id"],
                               backup: backup, moveBackup: moveBackup)
    }

    /// 删除 ZCode 会话：cli 库记录 + 桌面端索引库里的对应行，两个库都要先整库备份。
    ///
    /// 子代理会话（subagent_child）挂在父会话的 parent_id 下、不单独列出，删父会话时
    /// 用递归 CTE 把整棵子树展开一起删，不留孤儿行。索引库的备份失败时整体返回失败，
    /// 此时 cli 库还没动，不留撕裂状态。
    func deleteZCode(_ ids: [String], database url: URL, backup: DatabaseBackup? = nil,
                     moveBackup: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> Bool {
        let indexURL = zcodeIndexDatabase
        var indexBackup: DatabaseBackup?
        if FileManager.default.fileExists(atPath: indexURL.path) {
            guard let prepared = Self.makeDatabaseBackup(for: indexURL, prefix: "ZCodeIndex", moveBackup: moveBackup) else { return false }
            indexBackup = prepared
        }
        guard let prepared = backup ?? Self.makeDatabaseBackup(for: url, prefix: "ZCode", moveBackup: moveBackup) else { return false }
        var expanded = Set(ids)
        for id in ids {
            let rows = prepared.database.rows("""
                WITH RECURSIVE tree(id) AS (
                    SELECT id FROM session WHERE id = ?
                    UNION
                    SELECT s.id FROM session s JOIN tree t ON s.parent_id = t.id
                ) SELECT id FROM tree
                """, bindings: [id]) ?? []
            expanded.formUnion(rows.compactMap { $0["id"] as? String })
        }
        // 会话表主键是 id，其余会话数据散在带 session_id 列的表里（message/part/todo/…），扫荡删除。
        // 引用 session 的外键全是 CASCADE / SET NULL，先删会话表不会留下悬垂引用。
        guard deleteDatabaseSessions(Array(expanded), database: url, backupPrefix: "ZCode",
                                     tables: ["session"], idColumn: "session_id",
                                     idColumns: ["session": "id"],
                                     sweepSessionIDTables: true,
                                     backup: prepared, moveBackup: moveBackup) else { return false }
        if let indexBackup {
            guard deleteZCodeIndex(ids, database: indexURL, backup: indexBackup, moveBackup: moveBackup) else { return false }
        }
        return true
    }

    /// 删除桌面端索引库里的行：tasks 本体、分组归属和 purge 标记。
    /// automations / off_peak_tasks 是用户建的定时任务，不是会话数据，不动。
    func deleteZCodeIndex(_ ids: [String], database url: URL, backup: DatabaseBackup? = nil,
                          moveBackup: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> Bool {
        deleteDatabaseSessions(ids, database: url, backupPrefix: "ZCodeIndex",
                               tables: ["tasks", "task_group_members", "task_purge"],
                               idColumn: "task_id", backup: backup, moveBackup: moveBackup)
    }

    /// - Parameters:
    ///   - idColumns: 按表指定主键列名；表没列出时用 idColumn。
    ///   - sweepSessionIDTables: 额外删除库里所有带 `session_id` 列的表（MCode 用）。
    ///   - backup: 事先做好的整库备份；传 nil 时在这里做（直接调 deleteXxx 的旧路径和测试）。
    private func deleteDatabaseSessions(_ ids: [String], database url: URL, backupPrefix: String, tables: [String], idColumn: String = "id",
                                        idColumns: [String: String] = [:],
                                        sweepSessionIDTables: Bool = false,
                                        backup: DatabaseBackup? = nil,
                                        moveBackup: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> Bool {
        guard let prepared = backup ?? Self.makeDatabaseBackup(for: url, prefix: backupPrefix, moveBackup: moveBackup) else { return false }
        let db = prepared.database

        var tables = tables
        if sweepSessionIDTables {
            tables += sessionIDTables(in: db).filter { !tables.contains($0) }
        }

        guard db.run("PRAGMA foreign_keys = ON"), db.run("BEGIN IMMEDIATE") else { return false }
        for table in tables where db.tableExists(table) {
            let column = idColumns[table] ?? idColumn
            for id in ids where !db.run("DELETE FROM \"\(table)\" WHERE \"\(column)\" = ?", bindings: [id]) {
                _ = db.run("ROLLBACK")
                return false
            }
        }
        guard db.run("COMMIT") else { return false }
        // DELETE 只把页标记为空闲，文件不会变小；VACUUM 才真正把磁盘还给系统。
        // 必须在事务外执行；失败（如数据库正被运行中的 agent 占用）不影响已完成的删除。
        _ = db.run("VACUUM")
        // WAL 模式下 VACUUM 重建的页先进入 wal，截断 checkpoint 后才真正释放磁盘。
        // 有读者占用时截断会失败，页照样已释放，等下次 checkpoint 再落回主文件。
        _ = db.checkpointTruncate()
        return true
    }

    private func transcriptMessage(role: String, text: String, index: Int) -> TranscriptMessage? {
        guard !text.isEmpty, !(role == "user" && isInjected(text)) else { return nil }
        return TranscriptMessage(index: index, isUser: role == "user", text: text)
    }

    private func jsonObject(_ text: String?) -> [String: Any]? {
        guard let text else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    /// 同 jsonObject，但允许顶层是字符串/数字等 JSON 片段（Hermes 的 content 直接是 JSON 字符串）。
    private func jsonValue(_ text: String?) -> Any? {
        guard let text else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .allowFragments)
    }
}

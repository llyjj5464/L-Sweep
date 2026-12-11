// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

extension SessionScanner {
    // MARK: - ZCode: ~/.zcode/cli/db/db.sqlite（session/message/part + 各 session_id 表）
    //
    // ZCode 有两份库：cli 库（~/.zcode/cli/db/db.sqlite）存会话正文，桌面端索引库
    // （~/.zcode/v2/tasks-index.sqlite）存任务列表（标题 + 可搜索正文，task_id 即会话 ID）。
    // cli 侧删掉的会话在索引库里可能仍有残留行，桌面端照样显示，所以两边都要扫。
    // 会话的日志文件散在 ~/.zcode/cli/{exec/<id>, rollout/model-io-<id>.jsonl, artifacts/<id>}，
    // 删会话时随会话一起移入废纸篓。
    // ~/.zcode/v2/checkpoints/<hash> 按哈希命名、无法归属到会话，不动。

    var zcodeDatabase: URL { home.appending(path: ".zcode/cli/db/db.sqlite") }
    var zcodeIndexDatabase: URL { home.appending(path: ".zcode/v2/tasks-index.sqlite") }

    func zcode() -> [SessionRecord] { zcode(reportFailure: {}) }

    func zcode(reportFailure: () -> Void) -> [SessionRecord] {
        var records: [SessionRecord] = []
        var known = Set<String>()
        // 两份库任何一份读不了都要上报：cli 库坏了正文会话整批缺失，
        // 索引库坏了残留行静默消失，界面都应提示列表不全。
        var failed = false
        let dbURL = zcodeDatabase
        if FileManager.default.fileExists(atPath: dbURL.path) {
            if let db = SQLiteDatabase.openForReading(dbURL), db.tableExists("session") {
                let scanned = zcodeSessions(db: db, url: dbURL)
                known = Set(scanned.map(\.sessionId))
                records += scanned
            } else { failed = true }
        }
        let indexURL = zcodeIndexDatabase
        if FileManager.default.fileExists(atPath: indexURL.path) {
            if let db = SQLiteDatabase.openForReading(indexURL), db.tableExists("tasks") {
                records += zcodeIndexTasks(db: db, url: indexURL, excluding: known)
            } else { failed = true }
        }
        if failed { reportFailure() }
        return records
    }

    /// cli 库里的会话。子代理会话（task_type = subagent_child）不单独列出，
    /// 删除父会话时整棵子树一起删（见 deleteZCode）。
    func zcodeSessions(db: SQLiteDatabase, url: URL) -> [SessionRecord] {
        // task_type / time_deleted 是后期 ALTER 进去的列，老版本库可能没有
        let filter = db.hasColumn("session", "task_type") ? "WHERE s.task_type != 'subagent_child'" : ""
        let deletedColumn = db.hasColumn("session", "time_deleted") ? "s.time_deleted" : "NULL"
        let size = """
            COALESCE((SELECT SUM(length(m.data)) FROM message m WHERE m.session_id = s.id), 0) \
            + COALESCE((SELECT SUM(length(p.data)) FROM part p WHERE p.session_id = s.id), 0)
            """
        let rows = db.rows("""
            SELECT s.id, s.title, s.directory, s.time_updated, \(deletedColumn) AS time_deleted, \(size) AS bytes
            FROM session s \(filter)
            """) ?? []
        return rows.compactMap { row in
            guard let id = row["id"] as? String, !id.isEmpty else { return nil }
            var title = (row["title"] as? String).flatMap(realPrompt) ?? ""
            if title.isEmpty {
                title = zcodeMessages(db: db, session: id).first(where: \.isUser).flatMap { realPrompt($0.text) } ?? ""
            }
            let files = zcodeSessionFiles(id)
            let (fileDate, fileBytes) = stats(of: files)
            return SessionRecord(
                id: "\(url.path)#\(id)", tool: .zcode, sessionId: id,
                title: title.isEmpty ? "（无标题）" : title,
                cwd: (row["directory"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                modified: max(epochDate(row["time_updated"]) ?? .distantPast, fileDate),
                bytes: (row["bytes"] as? Int64 ?? 0) + fileBytes,
                mainFile: url, urls: files, database: .zCode(url),
                softDeleted: (row["time_deleted"] as? Int64 ?? 0) > 0)
        }
    }

    /// 索引库里、cli 库已没有对应会话的残留任务（cli 侧删过或更早年代的遗留）。
    /// 正文没了，但标题和可搜索文本还留在索引里，桌面端照样显示，列出来才能清掉。
    func zcodeIndexTasks(db: SQLiteDatabase, url: URL, excluding known: Set<String>) -> [SessionRecord] {
        let rows = db.rows("SELECT task_id, title, workspace_path, updated_at, deleted, length(searchable_text) AS bytes FROM tasks") ?? []
        return rows.compactMap { row in
            guard let id = row["task_id"] as? String, !id.isEmpty, !known.contains(id) else { return nil }
            let files = zcodeSessionFiles(id)
            let (fileDate, fileBytes) = stats(of: files)
            let title = (row["title"] as? String).flatMap(realPrompt) ?? ""
            return SessionRecord(
                id: "\(url.path)#\(id)", tool: .zcode, sessionId: id,
                title: title.isEmpty ? "（无标题）" : title,
                cwd: (row["workspace_path"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                modified: max(epochDate(row["updated_at"]) ?? .distantPast, fileDate),
                bytes: (row["bytes"] as? Int64 ?? 0) + fileBytes,
                mainFile: url, urls: files, database: .zCodeIndex(url),
                softDeleted: (row["deleted"] as? Int64 ?? 0) > 0)
        }
    }

    /// 会话散在 cli 目录下的文件：工具输出日志、模型 IO 记录、产物目录。
    func zcodeSessionFiles(_ id: String) -> [URL] {
        let cli = home.appending(path: ".zcode/cli")
        return [cli.appending(path: "exec/\(id)"),
                cli.appending(path: "rollout/model-io-\(id).jsonl"),
                cli.appending(path: "artifacts/\(id)")]
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}

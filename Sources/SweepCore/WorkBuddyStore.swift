// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

extension SessionScanner {
    // MARK: - WorkBuddy: ~/.workbuddy/projects/<项目>/<会话 UUID>.jsonl（+ 同名目录）

    /// WorkBuddy 的会话目录：~/.workbuddy
    var workBuddyHome: URL { home.appending(path: ".workbuddy") }

    /// WorkBuddy 的元数据库（会话标题、目录、软删除标记都在里面）。
    var workBuddyDatabase: URL { workBuddyHome.appending(path: "workbuddy.db") }

    /// 扫描 WorkBuddy 会话。
    ///
    /// 会话正文是 projects/<项目>/<会话 UUID>.jsonl；元数据（标题、目录、软删除）来自 workbuddy.db。
    /// db 读不到时退回只读 jsonl，标题从 jsonl 的 custom-title / ai-title 行里取。
    func workbuddy(reportFailure: () -> Void = {}) -> [SessionRecord] {
        let root = workBuddyHome.appending(path: "projects")
        // 只取顶层会话文件；projects/<项目>/<会话>/subagents/ 下是子代理自己的会话，不单独列。
        let files = files(under: root, depth: 2) { url in
            url.pathExtension == "jsonl" && url.deletingPathExtension().lastPathComponent.count == 36
        }
        let meta = workBuddyMeta(reportFailure: reportFailure)
        guard !files.isEmpty || !meta.isEmpty else { return [] }
        var records: [SessionRecord] = []
        var seen = Set<String>()
        for url in files {
            let sessionId = url.deletingPathExtension().lastPathComponent
            seen.insert(sessionId)
            let info = meta[sessionId]
            // 标题优先用 db 里的（WorkBuddy 改过标题时两边会不一致，db 更接近用户看到的），
            // 没有就从 jsonl 里读 custom-title / ai-title 行。
            var title = info?.title ?? ""
            if title.isEmpty {
                title = workBuddyTitle(in: url) ?? workBuddyFirstPrompt(in: url) ?? ""
            }
            // 目录：db 有就用 db 的；没有则从 jsonl 第一条带 cwd 的记录里取。
            var cwd = info?.cwd
            if cwd == nil { cwd = workBuddyCWD(in: url) }
            let modified = info?.modified ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
            // 同名目录里放着该会话的工具输出和子代理记录，属于会话的一部分。
            let sidecar = url.deletingPathExtension()
            let sidecarURLs: [URL] = FileManager.default.fileExists(atPath: sidecar.path) ? [sidecar] : []
            let all = [url] + sidecarURLs
            let (_, size) = stats(of: all)
            records.append(SessionRecord(
                id: url.path, tool: .workbuddy, sessionId: sessionId,
                title: title.isEmpty ? "（无标题）" : title, cwd: cwd,
                modified: modified, bytes: size, mainFile: url, urls: all,
                database: .workBuddy(workBuddyDatabase), softDeleted: info?.softDeleted ?? false
            ))
        }
        // db 里有记录、但 jsonl 已不在磁盘上的会话（残留元数据）也要列出来，
        // 否则这些 db 行永远没法清掉。按共享数据库会话处理，删除时只删 db 行。
        for (sessionId, info) in meta where !seen.contains(sessionId) {
            records.append(SessionRecord(
                id: "\(workBuddyDatabase.path)#\(sessionId)", tool: .workbuddy, sessionId: sessionId,
                title: info.title.flatMap { $0.isEmpty ? nil : $0 } ?? "（无标题）", cwd: info.cwd,
                modified: info.modified, bytes: 0, mainFile: workBuddyDatabase, urls: [],
                database: .workBuddy(workBuddyDatabase), softDeleted: info.softDeleted
            ))
        }
        return records
    }

    /// db 里的一条会话元数据。
    struct WorkBuddyMeta {
        var title: String?
        var cwd: String?
        var modified: Date
        var softDeleted: Bool
    }

    /// 读 workbuddy.db 的 sessions 表。库不存在 = 没装过，不算失败；存在却读不了才上报。
    ///
    /// 读不了时仍然退回 jsonl（标题和目录从文件里取），但必须上报：只存在于库里的会话
    /// （残留元数据）这时候会整批缺失，不上报的话界面不会提示列表不全。
    /// `scan()` 早就给 `workbuddy(reportFailure:)` 接了线，只是这里以前从没调用过。
    private func workBuddyMeta(reportFailure: () -> Void) -> [String: WorkBuddyMeta] {
        let url = workBuddyDatabase
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        guard let db = SQLiteDatabase.openForReading(url), db.tableExists("sessions") else {
            reportFailure()
            return [:]
        }
        let rows = db.rows("SELECT id, cwd, title, custom_title, updated_at, deleted_at FROM sessions") ?? []
        var result: [String: WorkBuddyMeta] = [:]
        for row in rows {
            guard let id = row["id"] as? String, !id.isEmpty else { continue }
            // 用户自己改过的标题（custom_title）优先于自动生成的 title。
            let title = (row["custom_title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (row["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let updated = row["updated_at"] as? Int64 ?? 0
            let deleted = row["deleted_at"] as? Int64 ?? 0
            result[id] = WorkBuddyMeta(
                title: title, cwd: row["cwd"] as? String,
                modified: Date(timeIntervalSince1970: Double(updated) / 1_000),
                softDeleted: deleted > 0
            )
        }
        return result
    }

    /// 从 jsonl 里找标题：custom-title（用户改的）或 ai-title（自动生成）。
    /// 这两种行都在文件头部附近，但 ai-title 可能靠后，所以要扫到找到为止。
    func workBuddyTitle(in url: URL) -> String? {
        var result: String?
        jsonLines(url, until: { obj in
            guard let type = obj["type"] as? String else { return false }
            if type == "custom-title", let t = obj["customTitle"] as? String, !t.isEmpty {
                result = t; return true
            }
            if type == "ai-title", let t = obj["aiTitle"] as? String, !t.isEmpty {
                result = t; return true
            }
            return false
        })
        return result
    }

    /// db 读不到时的标题回退：取第一条真实用户提问。
    /// WorkBuddy 的用户消息包着 <user_query>，要先剥出来。
    func workBuddyFirstPrompt(in url: URL) -> String? {
        var result: String?
        jsonLines(url, until: { obj in
            guard obj["type"] as? String == "message", obj["role"] as? String == "user",
                  let content = obj["content"] else { return false }
            let text = workBuddyUserText(joinedText(content)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let prompt = realPrompt(text) else { return false }
            result = prompt
            return true
        })
        return result
    }

    /// 从 jsonl 里取工作目录。第一条带 cwd 的记录就有。
    func workBuddyCWD(in url: URL) -> String? {
        var result: String?
        jsonLines(url, until: { obj in
            if let cwd = obj["cwd"] as? String, !cwd.isEmpty {
                result = cwd; return true
            }
            return false
        })
        return result
    }
}
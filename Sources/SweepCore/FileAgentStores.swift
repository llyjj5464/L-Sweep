// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

extension SessionScanner {
    // MARK: - DSH: ~/.dsh/sessions/<项目>/<会话>/session.vN.jsonl[.zstd]

    func dsh() -> [SessionRecord] {
        let candidates = files(under: home.appending(path: ".dsh/sessions"), depth: 3) {
            dshGeneration($0.lastPathComponent) != nil
        }
        return Dictionary(grouping: candidates, by: { $0.deletingLastPathComponent() }).compactMap { dir, versions in
            guard let url = versions.max(by: { dshGeneration($0.lastPathComponent)! < dshGeneration($1.lastPathComponent)! }) else { return nil }
            // 头部和第一条用户消息拿到就停，不解析整个文件
            var header: [String: Any]?, title = ""
            dshObjects(url, until: { obj in
                if header == nil, obj["type"] as? String == "session" { header = obj }
                if title.isEmpty, obj["type"] as? String == "user/message",
                   let data = obj["data"] as? [String: Any],
                   (data["source"] as? [String: Any])?["kind"] as? String == "user",
                   let text = firstText(data["content"]), let prompt = realPrompt(text) {
                    title = prompt
                }
                return header != nil && !title.isEmpty
            })
            let id = header?["id"] as? String ?? dir.lastPathComponent
            let cwd = header?["cwd"] as? String
            return record(.dsh, sessionId: id, title: title, cwd: cwd, mainFile: url, urls: [dir])
        }
    }

    func dshMessage(_ obj: [String: Any]) -> [String: Any]? {
        guard let data = obj["data"] as? [String: Any] else { return nil }
        switch obj["type"] as? String {
        case "user/message":
            guard (data["source"] as? [String: Any])?["kind"] as? String == "user" else { return nil }
            return data
        case "assistant/message": return data["message"] as? [String: Any]
        default: return nil
        }
    }

    private func dshGeneration(_ name: String) -> Int? {
        let base = name.hasSuffix(".zstd") ? String(name.dropLast(5)) : name
        if base == "session.jsonl" { return 0 }
        guard base.hasPrefix("session.v"), base.hasSuffix(".jsonl") else { return nil }
        return Int(base.dropFirst(9).dropLast(6))
    }

    /// 逐个消费 DSH 会话记录；每解析一条就交给 body，返回 true 时提前结束。
    @discardableResult
    func consumeDSHObjects(_ url: URL,
                           until stop: ([String: Any]) -> Bool = { _ in false },
                           _ body: ([String: Any]) -> Void) {
        guard let compressed = try? Data(contentsOf: url) else { return }
        let data = url.lastPathComponent.hasSuffix(".zstd") ? Zstandard.decompress(compressed) : compressed
        guard let data else { return }
        LineReader.consume(data) { line in
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return false }
            body(obj)
            return stop(obj)
        }
    }

    @discardableResult
    func dshObjects(_ url: URL, until stop: ([String: Any]) -> Bool = { _ in false }) -> [[String: Any]] {
        var result: [[String: Any]] = []
        consumeDSHObjects(url, until: stop) { result.append($0) }
        return result
    }

    // MARK: - MCode: ~/.minimax/v2/{sessions,sqlite}（含 profile 与旧版目录）

    /// - Parameter reportFailure: 库文件存在却读不了时回调。库文件不存在 = 这个工具没装过，不算失败。
    func mcode(reportFailure: () -> Void = {}) -> [SessionRecord] {
        var records: [String: SessionRecord] = [:]
        var failed = false
        for dataDir in mcodeDataDirs() {
            for record in mcode(dataDir: dataDir, reportFailure: { failed = true }) {
                if records[record.sessionId] == nil || records[record.sessionId]!.modified < record.modified {
                    records[record.sessionId] = record
                }
            }
        }
        if failed { reportFailure() }
        return Array(records.values)
    }

    private func mcodeDataDirs() -> [URL] {
        var dirs = [".minimax", ".minimax-code", ".mavis"].map { home.appending(path: $0) }
        let profiles = (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? []
        dirs += profiles.filter { $0.lastPathComponent.hasPrefix(".minimax-") }
        if home.path == FileManager.default.homeDirectoryForCurrentUser.path {
            for key in ["MINIMAX_DATA_DIR", "MAVIS_DATA_DIR"] {
                guard let value = ProcessInfo.processInfo.environment[key], !value.isEmpty else { continue }
                dirs.append(URL(fileURLWithPath: NSString(string: value).expandingTildeInPath))
            }
        }
        var seen = Set<String>()
        return dirs.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    private func mcode(dataDir: URL, reportFailure: () -> Void) -> [SessionRecord] {
        let databaseURL = dataDir.appending(path: "v2/sqlite/runtime-state.sqlite")
        let hasDatabase = FileManager.default.fileExists(atPath: databaseURL.path)
        var records = mcodeDatabaseRecords(dataDir: dataDir, reportFailure: reportFailure)
        for url in files(under: dataDir.appending(path: "v2/sessions"), depth: nil, where: { $0.lastPathComponent == "messages.jsonl" }) {
            let dir = url.deletingLastPathComponent()
            let manifest = (try? Data(contentsOf: dir.appending(path: "manifest.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let id = manifest["sessionId"] as? String ?? dir.lastPathComponent
            let meta = records[id]
            var title = meta?.title ?? ""
            if title == "（无标题）" || realPrompt(title) == nil { title = "" }
            if title.isEmpty {
                jsonLines(url, until: { obj in
                    guard let message = mcodeMessage(obj), message["role"] as? String == "user",
                          let text = firstText(message["content"]), let prompt = realPrompt(text) else { return false }
                    title = prompt
                    return true
                })
            }
            records[id] = record(.mcode, sessionId: id, title: title, cwd: meta?.cwd, mainFile: url, urls: [dir],
                                 database: hasDatabase ? .mCode(databaseURL) : nil)
        }
        return Array(records.values)
    }

    func mcodeMessage(_ obj: [String: Any]) -> [String: Any]? {
        if let message = obj["message"] as? [String: Any] { return message }
        return obj["role"] is String ? obj : nil
    }

    func mcodeDatabaseTranscript(of session: SessionRecord) -> [TranscriptMessage] {
        guard let url = session.database?.url, let db = SQLiteDatabase.openForReading(url) else { return [] }
        var messages: [TranscriptMessage] = []
        for obj in mcodeDatabaseObjects(session.sessionId, db: db) {
            guard let message = mcodeMessage(obj), let role = message["role"] as? String,
                  role == "user" || role == "assistant" else { continue }
            let text = joinedText(message["content"]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !(role == "user" && isInjected(text)) else { continue }
            messages.append(TranscriptMessage(index: messages.count, isUser: role == "user", text: text))
        }
        return messages
    }

    private func mcodeDatabaseRecords(dataDir: URL, reportFailure: () -> Void) -> [String: SessionRecord] {
        let databaseURL = dataDir.appending(path: "v2/sqlite/runtime-state.sqlite")
        // 库文件存在却读不了（损坏 / 被长时间占用 / 没有会话表）必须上报：
        // 静默返回空的话，用户只会看到 MCode 剩下几个文件会话，以为数据没了。
        // opencode / mimocode / workbuddy 都有这条通道，以前只有 MCode 漏了。
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return [:] }
        guard let db = SQLiteDatabase.openForReading(databaseURL), db.tableExists("local_runtime_sessions") else {
            reportFailure()
            return [:]
        }
        var columns = ["session_id", "record_json", "updated_at_ms"]
        for column in ["title", "workspace_dir", "history_relative_dir"] where db.hasColumn("local_runtime_sessions", column) {
            columns.append(column)
        }
        let rows = db.rows("SELECT \(columns.joined(separator: ", ")) FROM local_runtime_sessions") ?? []
        return Dictionary(rows.compactMap { row -> (String, SessionRecord)? in
            let legacy = mcodeJSONObject(row["record_json"] as? String)
            guard let id = row["session_id"] as? String ?? legacy?["sessionId"] as? String else { return nil }
            var title = row["title"] as? String ?? legacy?["title"] as? String ?? ""
            if realPrompt(title) == nil {
                for obj in mcodeDatabaseObjects(id, db: db) {
                    guard let message = mcodeMessage(obj), message["role"] as? String == "user",
                          let text = firstText(message["content"]), let prompt = realPrompt(text) else { continue }
                    title = prompt
                    break
                }
            }
            let updated = row["updated_at_ms"] as? Int64 ?? 0
            let history = row["history_relative_dir"] as? String ?? legacy?["historyRelativeDir"] as? String
            // history_relative_dir 来自外部数据库，却要拼进删除路径，必须是数据目录下的相对路径
            let historyDir = history.flatMap { SessionScanner.mcodeHistoryDirectory($0, under: dataDir) }
            let mainFile = historyDir.map { $0.appending(path: "messages.jsonl") } ?? databaseURL
            let dir = mainFile.deletingLastPathComponent()
            let urls = historyDir != nil && FileManager.default.fileExists(atPath: dir.path) ? [dir] : []
            let bytes = mcodeDatabaseBytes(id, db: db)
            let record = SessionRecord(
                id: historyDir == nil ? "\(databaseURL.path)#\(id)" : mainFile.path,
                tool: .mcode, sessionId: id, title: realPrompt(title) ?? "（无标题）",
                cwd: row["workspace_dir"] as? String ?? legacy?["workspaceDir"] as? String,
                modified: Date(timeIntervalSince1970: Double(updated) / 1_000), bytes: bytes,
                mainFile: mainFile, urls: urls, database: .mCode(databaseURL)
            )
            return (id, record)
        }, uniquingKeysWith: { a, _ in a })
    }

    /// 把库里的 `history_relative_dir` 解析成数据目录下的会话目录。
    /// 这是项目里唯一一条"外部可控字符串 → 删除目标"的通路，所以要求它必须是 `v2/sessions` 之下的相对路径：
    /// 绝对路径、`~` 开头、含 `..` 段的一律拒绝（返回 nil，当成没有文件部分的会话处理）。
    static func mcodeHistoryDirectory(_ history: String, under dataDir: URL) -> URL? {
        guard !history.isEmpty, !history.hasPrefix("/"), !history.hasPrefix("~") else { return nil }
        let parts = history.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty, !parts.contains("..") else { return nil }
        return parts.reduce(dataDir.appending(path: "v2/sessions")) { $0.appending(path: $1) }
    }

    private func mcodeDatabaseObjects(_ id: String, db: SQLiteDatabase) -> [[String: Any]] {
        if db.tableExists("local_runtime_message_rows") {
            let rows = db.rows("SELECT data_json FROM local_runtime_message_rows WHERE session_id = ? ORDER BY id", bindings: [id]) ?? []
            let objects = rows.compactMap { mcodeJSONObject($0["data_json"] as? String) }
            if !objects.isEmpty { return objects }
        }
        guard db.tableExists("local_runtime_messages"),
              let row = db.rows("SELECT display_messages_json FROM local_runtime_messages WHERE session_id = ?", bindings: [id])?.first,
              let text = row["display_messages_json"] as? String else { return [] }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [[String: Any]] ?? []
    }

    private func mcodeDatabaseBytes(_ id: String, db: SQLiteDatabase) -> Int64 {
        var bytes: Int64 = 0
        if db.tableExists("local_runtime_message_rows") {
            bytes += db.rows("SELECT COALESCE(SUM(LENGTH(data_json)), 0) AS bytes FROM local_runtime_message_rows WHERE session_id = ?", bindings: [id])?.first?["bytes"] as? Int64 ?? 0
        }
        if db.tableExists("local_runtime_messages") {
            bytes += db.rows("SELECT COALESCE(SUM(LENGTH(display_messages_json) + LENGTH(pi_history_json)), 0) AS bytes FROM local_runtime_messages WHERE session_id = ?", bindings: [id])?.first?["bytes"] as? Int64 ?? 0
        }
        return bytes
    }

    private func mcodeJSONObject(_ text: String?) -> [String: Any]? {
        guard let text else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    // MARK: - Pi: ~/.pi/agent/sessions/<项目>/<时间>_<会话 UUID>.jsonl

    func pi() -> [SessionRecord] {
        return files(under: home.appending(path: ".pi/agent/sessions"), depth: 2) { $0.pathExtension == "jsonl" }
            .map { url in
                // session_info 可能在文件末尾，无法提前退出；改为只 JSON 解析相关行
                let objects = jsonLines(url, prefilter: {
                    SessionScanner.hasField($0, key: "type", valuePrefix: "session")
                        || SessionScanner.hasField($0, key: "role", valuePrefix: "user")
                })
                let header = objects.first { $0["type"] as? String == "session" }
                let id = header?["id"] as? String ?? url.deletingPathExtension().lastPathComponent.split(separator: "_").last.map(String.init) ?? url.lastPathComponent
                let cwd = header?["cwd"] as? String
                var title = ""
                for obj in objects {
                    if obj["type"] as? String == "session_info", let name = obj["name"] as? String, realPrompt(name) != nil {
                        title = name
                    }
                    if title.isEmpty, obj["type"] as? String == "message",
                       let message = obj["message"] as? [String: Any], message["role"] as? String == "user",
                       let text = firstText(message["content"]), let prompt = realPrompt(text) {
                        title = prompt
                    }
                }
                return record(.pi, sessionId: id, title: title, cwd: cwd, mainFile: url, urls: [url])
            }
    }
}

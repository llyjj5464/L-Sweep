// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import CryptoKit

public enum SessionTool: String, CaseIterable, Sendable {
    case codex = "Codex"
    case kimi = "Kimi"
    case claude = "Claude Code"
    case dsh = "DSH"
    case mcode = "MCode"
    case mimocode = "MiMo Code"
    case opencode = "OpenCode"
    case pi = "Pi"
    case workbuddy = "WorkBuddy"
    case grok = "Grok"
    case cursor = "Cursor"
    case qoder = "Qoder"
    case hermes = "Hermes"
    case openclaw = "OpenClaw"
    case zcode = "ZCode"
}

public enum SessionDatabase: Hashable, Sendable {
    case openCodeV1(URL)
    case openCodeV2(URL)
    case mCode(URL)
    case miMoCode(URL)
    case workBuddy(URL)
    case hermes(URL)
    case openClaw(URL)
    case zCode(URL)
    /// ZCode 桌面端的会话索引库（与 cli 库是两个文件，删除时要分别备份、分别清）。
    case zCodeIndex(URL)

    var url: URL {
        switch self {
        case .openCodeV1(let url), .openCodeV2(let url), .mCode(let url), .miMoCode(let url),
             .workBuddy(let url), .hermes(let url), .openClaw(let url), .zCode(let url),
             .zCodeIndex(let url): return url
        }
    }
}

public struct SessionRecord: Identifiable, Hashable, Sendable {
    public let id: String
    public let tool: SessionTool
    /// 工具内部的会话 ID，用于恢复会话。
    public let sessionId: String
    public let title: String
    /// 会话所属目录；Kimi 只存了路径哈希，无法从已知路径反推时为 nil。
    public let cwd: String?
    public let modified: Date
    public let bytes: Int64
    /// 会话内容所在文件（OpenCode 为共享 SQLite 数据库）。
    public let mainFile: URL
    /// 删除时移入废纸篓的全部内容（只包含该会话自己的数据）。
    public let urls: [URL]
    /// 共享数据库中的会话没有可单独移走的文件，删除时按记录处理。
    public let database: SessionDatabase?
    /// agent 自己已经标记删除、但内容文件还留在磁盘上的会话（WorkBuddy 用这种软删除）。
    public let softDeleted: Bool
    /// 恢复会话时工具实际要的 ID（OpenClaw 的 session key 与内部 ID 不同）；nil 用 sessionId。
    public let resumeId: String?

    public init(id: String, tool: SessionTool, sessionId: String, title: String, cwd: String?,
                modified: Date, bytes: Int64, mainFile: URL, urls: [URL],
                database: SessionDatabase? = nil, softDeleted: Bool = false, resumeId: String? = nil) {
        self.id = id
        self.tool = tool
        self.sessionId = sessionId
        self.title = title
        self.cwd = cwd
        self.modified = modified
        self.bytes = bytes
        self.mainFile = mainFile
        self.urls = urls
        self.database = database
        self.softDeleted = softDeleted
        self.resumeId = resumeId
    }

    public var projectLabel: String { cwd ?? "未知目录" }

    /// 在终端里恢复该会话的命令；知道目录时先 cd 过去（Claude 的恢复按目录隔离）。
    public var resumeCommand: String {
        let base: String
        switch tool {
        case .codex: base = "codex resume \(sessionId)"
        case .kimi: base = "kimi --session \(sessionId)"
        case .claude: base = "claude --resume \(sessionId)"
        case .dsh: base = "dsh --profile tui --resume \(sessionId)"
        case .mcode: base = "mcode --session \(sessionId)"
        case .mimocode: base = "mimo --session \(sessionId)"
        case .opencode: base = "opencode --session \(sessionId)"
        case .pi: base = "pi --session \(sessionId)"
        case .workbuddy: base = "codebuddy --resume \(sessionId)"
        case .grok: base = "grok --resume \(sessionId)"
        case .cursor: base = "cursor-agent --resume \(sessionId)"
        case .qoder: base = "qoder -r \(sessionId)"
        case .hermes: base = "hermes --resume \(sessionId)"
        case .zcode: base = "zcode --resume \(sessionId)"
        // openclaw resume 只在最近 7 天 / 50 条的列表里匹配，老会话必失败；
        // 拿到 session key 就直接用 tui --session 挂上去，没有 key 才退回 resume。
        case .openclaw:
            base = resumeId != nil
                ? "openclaw tui --session \(resumeId!)"
                : "openclaw resume \(sessionId)"
        }
        guard let cwd else { return base }
        return "cd \(shellQuote(cwd)) && \(base)"
    }
}

/// 扫描支持的 Coding Agent 在本机 home 下的会话记录。只读，不做任何删除。
public struct SessionScanner: Sendable {
    public let home: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    /// 扫描结果。failedTools 里的工具读取失败（如数据库被占用），它们的会话在 records 里缺失。
    public struct ScanOutcome: Sendable {
        public var records: [SessionRecord]
        public var failedTools: [SessionTool]
    }

    public func scan() -> ScanOutcome {
        let codex = codex()
        let claude = claude()
        // Kimi 的目录只有哈希，用其他来源已知的路径去逐个比对
        let known = codex.compactMap(\.cwd) + claude.compactMap(\.cwd) + kimiWorkDirs()
        var failed: [SessionTool] = []
        let mimo = mimocode(reportFailure: { failed.append(.mimocode) })
        let open = opencode(reportFailure: { failed.append(.opencode) })
        let wb = workbuddy(reportFailure: { failed.append(.workbuddy) })
        let mc = mcode(reportFailure: { failed.append(.mcode) })
        let zc = zcode(reportFailure: { failed.append(.zcode) })
        return ScanOutcome(
            records: codex + kimi(known: Set(known)) + grok() + cursor() + claude + qoder() + dsh()
                + hermes(reportFailure: { failed.append(.hermes) })
                + openclaw(reportFailure: { failed.append(.openclaw) })
                + mc + mimo + open + pi() + wb + zc,
            failedTools: failed
        )
    }

    // MARK: - Codex: ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl

    func codex() -> [SessionRecord] {
        let root = home.appending(path: ".codex/sessions")
        return files(under: root, depth: nil) { $0.lastPathComponent.hasPrefix("rollout-") && $0.pathExtension == "jsonl" }
            .map { url in
                var id = "", cwd: String?, title = ""
                // 标题和目录都在文件头部，拿到就停，不解析整个文件
                jsonLines(url, until: { obj in
                    let type = obj["type"] as? String
                    let payload = obj["payload"] as? [String: Any]
                    if id.isEmpty, type == "session_meta" {
                        id = payload?["id"] as? String ?? ""
                        cwd = payload?["cwd"] as? String
                    }
                    if title.isEmpty, type == "response_item", payload?["role"] as? String == "user",
                       let text = firstText(payload?["content"]), let prompt = realPrompt(text) {
                        title = prompt
                    }
                    return !id.isEmpty && !title.isEmpty
                })
                if id.isEmpty { id = String(url.deletingPathExtension().lastPathComponent.suffix(36)) }
                return record(.codex, sessionId: id, title: title, cwd: cwd, mainFile: url, urls: [url])
            }
    }

    // MARK: - Kimi（两代存储）
    // 旧版 (kimi 1.x): ~/.kimi/sessions/<md5(工作目录)>/<会话 UUID>/{context.jsonl,wire.jsonl,state.json}
    //   部分会话没有 state.json，以 context.jsonl 为准；state.json 仅用于读 custom_title。
    // 新版 (kimi-code 2.x): ~/.kimi-code/sessions/wd_<工作区 id>/<ses_|session_><会话 UUID>/
    //   元数据在 state.json（title/lastPrompt），消息在 agents/main/wire.jsonl，
    //   工作区目录通过 workspaces.json 或 session_index.jsonl 反查。

    func kimi(known: Set<String>) -> [SessionRecord] {
        var seen = Set<String>()
        var records: [SessionRecord] = []
        // 迁移到新版后同 UUID 会在两代目录里各留一份，按去掉前缀的会话 ID 去重。
        // 新版目录名（ses_/session_ 前缀）才是当前 kimi 认的会话 ID，优先保留新版那份。
        func isNewFormat(_ record: SessionRecord) -> Bool { record.sessionId.hasPrefix("ses_") || record.sessionId.hasPrefix("session_") }
        let merged = (kimiLegacy(known: known) + kimiCode()).sorted {
            if isNewFormat($0) != isNewFormat($1) { return isNewFormat($0) }
            return $0.modified > $1.modified
        }
        for record in merged {
            guard seen.insert(kimiSessionKey(record.sessionId)).inserted else { continue }
            records.append(record)
        }
        return records
    }

    /// 会话 ID 去掉 ses_/session_ 前缀后的形态，用于跨两代存储去重。
    private func kimiSessionKey(_ id: String) -> String {
        id.replacingOccurrences(of: #"^(ses_|session_)"#, with: "", options: .regularExpression)
    }

    func kimiLegacy(known: Set<String>) -> [SessionRecord] {
        let byHash = Dictionary(known.map { (md5Hex($0), $0) }, uniquingKeysWith: { a, _ in a })
        let root = home.appending(path: ".kimi/sessions")
        return files(under: root, depth: 3) { $0.lastPathComponent == "context.jsonl" }
            .map { context in
                let dir = context.deletingLastPathComponent()
                let state = dir.appending(path: "state.json")
                let meta = (try? Data(contentsOf: state))
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                var title = (meta["custom_title"] as? String) ?? ""
                if realPrompt(title) == nil { title = "" }
                if title.isEmpty {
                    jsonLines(dir.appending(path: "wire.jsonl"), until: { obj in
                        guard let msg = obj["message"] as? [String: Any], msg["type"] as? String == "TurnBegin",
                              let payload = msg["payload"] as? [String: Any],
                              let input = payload["user_input"] as? [[String: Any]] else { return false }
                        title = input.lazy.compactMap { $0["text"] as? String }.compactMap(realPrompt).first ?? ""
                        return !title.isEmpty
                    })
                }
                let workspace = dir.deletingLastPathComponent().lastPathComponent
                return record(.kimi, sessionId: dir.lastPathComponent, title: title, cwd: byHash[workspace],
                              mainFile: context, urls: [dir])
            }
    }

    func kimiCode() -> [SessionRecord] {
        let base = home.appending(path: ".kimi-code")
        let byWorkspace = kimiCodeWorkspaces(base.appending(path: "workspaces.json"))
        let bySessionDir = kimiCodeSessionIndex(base.appending(path: "session_index.jsonl"))
        let root = base.appending(path: "sessions")
        return files(under: root, depth: 3) { $0.lastPathComponent == "state.json" }
            .map { state in
                let dir = state.deletingLastPathComponent()
                let meta = (try? Data(contentsOf: state))
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                var title = (meta["title"] as? String).flatMap(realPrompt) ?? ""
                if title.isEmpty, let last = meta["lastPrompt"] as? String {
                    title = realPrompt(last) ?? ""
                }
                let wire = dir.appending(path: "agents/main/wire.jsonl")
                if title.isEmpty {
                    jsonLines(wire, until: { obj in
                        guard obj["type"] as? String == "turn.prompt",
                              let input = obj["input"] as? [[String: Any]] else { return false }
                        title = input.lazy.compactMap { $0["text"] as? String }.compactMap(realPrompt).first ?? ""
                        return !title.isEmpty
                    })
                }
                let workspace = dir.deletingLastPathComponent().lastPathComponent
                // 新版 kimi 恢复会话要完整目录名（带 ses_/session_ 前缀），不能剥掉
                return record(.kimi, sessionId: dir.lastPathComponent, title: title,
                              cwd: byWorkspace[workspace] ?? bySessionDir[dir.lastPathComponent],
                              mainFile: wire, urls: [dir])
            }
    }

    /// 新版 kimi-code 的 workspaces.json：wd_<id> → 工作目录。
    func kimiCodeWorkspaces(_ url: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let workspaces = obj["workspaces"] as? [String: Any] else { return [:] }
        return workspaces.compactMapValues { ($0 as? [String: Any])?["root"] as? String }
    }

    /// 新版 kimi-code 的 session_index.jsonl：会话目录名 → 工作目录。
    func kimiCodeSessionIndex(_ url: URL) -> [String: String] {
        var result: [String: String] = [:]
        jsonLines(url) { obj in
            guard let dir = obj["sessionDir"] as? String, let workDir = obj["workDir"] as? String else { return false }
            result[URL(fileURLWithPath: dir).lastPathComponent] = workDir
            return false
        }
        return result
    }

    // MARK: - Grok: ~/.grok/sessions/<url-encoded-cwd>/<会话 UUID>/{summary.json,chat_history.jsonl}

    func grok() -> [SessionRecord] {
        let root = home.appending(path: ".grok/sessions")
        return files(under: root, depth: 3) { $0.lastPathComponent == "summary.json" }
            .map { summary in
                let dir = summary.deletingLastPathComponent()
                let meta = (try? Data(contentsOf: summary))
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                var title = (meta["session_summary"] as? String).flatMap(realPrompt) ?? ""
                let chat = dir.appending(path: "chat_history.jsonl")
                if title.isEmpty {
                    jsonLines(chat, prefilter: { SessionScanner.hasField($0, key: "type", valuePrefix: "user") },
                              until: { obj in
                        guard obj["type"] as? String == "user" else { return false }
                        title = (obj["content"] as? [[String: Any]])?.lazy
                            .compactMap { $0["text"] as? String }
                            .compactMap { realPrompt(workBuddyUserText($0)) }.first ?? ""
                        return !title.isEmpty
                    })
                }
                let info = meta["info"] as? [String: Any]
                var cwd = info?["cwd"] as? String
                if cwd == nil, let decoded = dir.deletingLastPathComponent().lastPathComponent.removingPercentEncoding,
                   decoded.hasPrefix("/") {
                    cwd = decoded // 目录名是 url 编码的 cwd，summary 缺失时兜底
                }
                return record(.grok, sessionId: dir.lastPathComponent, title: title, cwd: cwd,
                              mainFile: chat, urls: [dir])
            }
    }

    // MARK: - Cursor: ~/.cursor/projects/<cwd 编码>/agent-transcripts/<UUID>/<UUID>.jsonl
    // 转录是主数据源（JSONL，顶层 role + Anthropic 风格的 message.content[] 块）；
    // 元数据在 ~/.cursor/chats/<md5(cwd)>/<id>/store.db，是 protobuf，不解析。

    func cursor() -> [SessionRecord] {
        let root = home.appending(path: ".cursor/projects")
        return files(under: root, depth: 5) { url in
            guard url.pathExtension == "jsonl",
                  UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil else { return false }
            let parent = url.deletingLastPathComponent()
            // 只收主会话转录：直接放在 agent-transcripts/ 下（旧版），或 <UUID>/<UUID>.jsonl；跳过 subagents/。
            return parent.lastPathComponent == "agent-transcripts"
                || (parent.lastPathComponent == url.deletingPathExtension().lastPathComponent
                    && parent.deletingLastPathComponent().lastPathComponent == "agent-transcripts")
        }
        .map { url in
            var title = ""
            jsonLines(url, prefilter: SessionScanner.mentionsRole, until: { obj in
                guard obj["role"] as? String == "user",
                      let blocks = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]]
                else { return false }
                title = blocks.lazy.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                    .compactMap { realPrompt(workBuddyUserText($0)) }.first ?? ""
                return !title.isEmpty
            })
            let components = url.pathComponents
            var slug: String?
            for (i, component) in components.enumerated()
            where component == "agent-transcripts" && i > 0 && components[i - 1] != "projects" {
                slug = components[i - 1]
            }
            return record(.cursor, sessionId: url.deletingPathExtension().lastPathComponent, title: title,
                          cwd: slug.flatMap(cursorCWD), mainFile: url, urls: [url])
        }
    }

    /// Cursor 把 cwd 编码进 projects 下的目录名（分隔符换成 -）；真实路径里的连字符
    /// 会造成歧义：从左往右贪心，前缀是已存在目录就切分，否则连字符算名字的一部分。
    func cursorCWD(slug: String) -> String? {
        let segments = slug.components(separatedBy: "-")
        guard !segments.isEmpty else { return nil }
        func isDir(_ path: String) -> Bool {
            var dir: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
        }
        var prefix = "", component = segments[0]
        for segment in segments.dropFirst() {
            let candidate = prefix + "/" + component
            if isDir(candidate) {
                prefix = candidate
                component = segment
            } else {
                component += "-" + segment
            }
        }
        let full = prefix + "/" + component
        return isDir(full) ? full : nil
    }

    // MARK: - Qoder: ~/.qoder*/projects/<cwd 编码>/<会话 UUID>.jsonl（+ <UUID>-session.json）
    // Qoder（阿里 AI IDE 的 CLI）复用 Claude Code 的会话格式；国际版在 ~/.qoder，国内版在 ~/.qoder-cn。

    func qoder() -> [SessionRecord] {
        [".qoder/projects", ".qoder-cn/projects"]
            .map { home.appending(path: $0) }
            .flatMap(qoderRecords)
    }

    func qoderRecords(root: URL) -> [SessionRecord] {
        files(under: root, depth: 2) { $0.pathExtension == "jsonl" }
            .map { url in
                var cwd: String?, title = ""
                jsonLines(url, until: { obj in
                    if cwd == nil, let c = obj["cwd"] as? String { cwd = c }
                    if title.isEmpty, obj["type"] as? String == "user", obj["isSidechain"] as? Bool != true,
                       let msg = obj["message"] as? [String: Any],
                       let text = firstText(msg["content"]), let prompt = realPrompt(text) {
                        title = prompt
                    }
                    return cwd != nil && !title.isEmpty
                })
                // 同名 -session.json 带生成的标题和工作目录，转录里拿不到的用它补。
                let sidecar = url.deletingLastPathComponent()
                    .appending(path: "\(url.deletingPathExtension().lastPathComponent)-session.json")
                if FileManager.default.fileExists(atPath: sidecar.path),
                   let meta = (try? Data(contentsOf: sidecar))
                    .flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) {
                    if title.isEmpty, let t = meta["title"] as? String { title = realPrompt(t) ?? "" }
                    if cwd == nil, let dir = meta["working_dir"] as? String { cwd = dir }
                }
                let urls = [url, sidecar].filter { FileManager.default.fileExists(atPath: $0.path) }
                return record(.qoder, sessionId: url.deletingPathExtension().lastPathComponent,
                              title: title, cwd: cwd, mainFile: url, urls: urls)
            }
    }

    // MARK: - Hermes: ~/.hermes/state.db（sessions + messages 两张表）
    // 文档里的表结构没有 cwd 列，项目目录未知；时间戳单位随版本不同，按量级判断。

    func hermes(reportFailure: () -> Void = {}) -> [SessionRecord] {
        let url = home.appending(path: ".hermes/state.db")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard let db = SQLiteDatabase.openForReading(url), db.tableExists("sessions") else {
            reportFailure()
            return []
        }
        let stats = db.rows("SELECT session_id, COALESCE(SUM(length(content)), 0) AS bytes, MAX(timestamp) AS last FROM messages GROUP BY session_id") ?? []
        let statByID = Dictionary(stats.map { ($0["session_id"] as? String ?? "", $0) }, uniquingKeysWith: { a, _ in a })
        // 标题取每个会话最早的一条真实用户消息
        var titles: [String: String] = [:]
        for row in db.rows("SELECT session_id, content FROM messages WHERE role = 'user' ORDER BY timestamp") ?? [] {
            guard let id = row["session_id"] as? String, titles[id] == nil else { continue }
            let parsed = (row["content"] as? String).flatMap { jsonObject($0) } ?? row["content"]
            titles[id] = realPrompt(joinedText(parsed)) ?? ""
        }
        return (db.rows("SELECT * FROM sessions") ?? []).compactMap { row in
            guard let id = row["id"] as? String, !id.isEmpty else { return nil }
            let stat = statByID[id]
            let modified = epochDate(row["ended_at"]) ?? epochDate(stat?["last"]) ?? .distantPast
            return SessionRecord(
                id: "\(url.path)#\(id)", tool: .hermes, sessionId: id,
                title: titles[id] ?? "", cwd: nil, modified: modified,
                bytes: stat?["bytes"] as? Int64 ?? 0, mainFile: url, urls: [], database: .hermes(url))
        }
    }

    // MARK: - OpenClaw: ~/.openclaw/agents/<agent>/agent/openclaw-agent.sqlite（transcript_events 表）
    // 消息是 append-only 事件流：type=session 的事件记 cwd，type=message 的记对话（可能 zstd 压缩）。
    // agents/<agent>/sessions/ 下 *.deleted.* 是已归档的墓碑文件，不扫。

    func openclaw(reportFailure: () -> Void = {}) -> [SessionRecord] {
        let root = home.appending(path: ".openclaw/agents")
        guard let agents = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil) else { return [] }
        return agents.flatMap { openclaw(agent: $0, reportFailure: reportFailure) }
    }

    func openclaw(agent dir: URL, reportFailure: () -> Void) -> [SessionRecord] {
        let url = dir.appending(path: "agent/openclaw-agent.sqlite")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard let db = SQLiteDatabase.openForReading(url), db.tableExists("transcript_events") else {
            reportFailure()
            return []
        }
        var sessions: [String: (modified: Date, bytes: Int64)] = [:]
        for row in db.rows("SELECT session_id, MAX(created_at) AS last, SUM(length(event_json)) AS bytes FROM transcript_events GROUP BY session_id") ?? [] {
            guard let id = row["session_id"] as? String else { continue }
            sessions[id] = (epochDate(row["last"]) ?? .distantPast, row["bytes"] as? Int64 ?? 0)
        }
        // openclaw 恢复会话认的是 session key（agent:<agent>:…），与内部 session_id 不同，
        // 映射在 session_windows 里；冷归档会话可能没有对应行，退回用 session_id。
        var keyByID: [String: String] = [:]
        for row in db.rows("SELECT session_id, session_key FROM session_windows") ?? [] {
            guard let id = row["session_id"] as? String, let key = row["session_key"] as? String else { continue }
            keyByID[id] = key
        }
        // 只有冷归档、活库里没留任何记录的会话也要算进去
        if db.tableExists("session_transcript_cold_archives") {
            for row in db.rows("SELECT session_id FROM session_transcript_cold_archives") ?? [] {
                guard let id = row["session_id"] as? String, sessions[id] == nil else { continue }
                sessions[id] = (.distantPast, 0)
            }
        }
        return sessions.compactMap { id, stat in
            let events = openclawEvents(db: db, agent: dir, session: id)
            var cwd: String?, title = ""
            for obj in events {
                if cwd == nil, obj["type"] as? String == "session", let c = obj["cwd"] as? String {
                    cwd = c // session 事件在流的开头，cwd 从这里取
                }
                if title.isEmpty, obj["type"] as? String == "message",
                   let message = obj["message"] as? [String: Any], message["role"] as? String == "user" {
                    title = realPrompt(joinedText(message["content"])) ?? ""
                }
            }
            return SessionRecord(
                id: "\(url.path)#\(id)", tool: .openclaw, sessionId: id,
                title: title.isEmpty ? "（无标题）" : title, cwd: cwd,
                modified: stat.modified,
                bytes: stat.bytes, mainFile: url, urls: [], database: .openClaw(url),
                resumeId: keyByID[id])
        }
    }

    /// 一个 OpenClaw 会话的全部事件：优先活库（transcript_events，可能 zstd 压缩）；
    /// 内容被压缩清掉时回退到冷归档（sessions/cold/<sha256>.jsonl.zst，整段 zstd 的 JSONL）。
    func openclawEvents(db: SQLiteDatabase, agent dir: URL, session id: String) -> [[String: Any]] {
        let rows = db.rows("SELECT event_json, event_zstd FROM transcript_events WHERE session_id = ? ORDER BY seq",
                           bindings: [id]) ?? []
        let events = rows.compactMap(openclawEvent)
        if events.contains(where: { $0["type"] as? String == "message" }) { return events }
        guard db.tableExists("session_transcript_cold_archives"),
              let archive = db.rows("SELECT archive_name, archive_blob FROM session_transcript_cold_archives WHERE session_id = ?", bindings: [id])?.last,
              let name = archive["archive_name"] as? String
        else { return events }
        let blob = archive["archive_blob"]
        let data = (blob as? Data) ?? (blob as? String).map { Data($0.utf8) }
            ?? FileManager.default.contents(atPath: dir.appending(path: "sessions/cold/\(name)").path)
        guard let data else { return events }
        let raw = name.hasSuffix(".zst") ? Zstandard.decompress(data) : data
        guard let raw else { return events }
        return raw.split(separator: 0x0A).compactMap { line in
            (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any]
        }
    }

    /// 读一条 OpenClaw 事件：明文直接解析，压缩的用 zstd 解压。
    func openclawEvent(_ row: [String: Any]) -> [String: Any]? {
        if let json = row["event_json"] as? String {
            return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
        }
        guard let data = row["event_zstd"] as? Data,
              let decompressed = Zstandard.decompress(data) else { return nil }
        return (try? JSONSerialization.jsonObject(with: decompressed)) as? [String: Any]
    }

    /// 各家的 epoch 时间戳单位不统一（秒/毫秒），按量级判断。
    func epochDate(_ value: Any?) -> Date? {
        guard let number = value as? Int64, number > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(number) / (number > 100_000_000_000 ? 1_000 : 1))
    }

    func jsonObject(_ text: String) -> Any? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .allowFragments)
    }

    func kimiWorkDirs() -> [String] {
        let url = home.appending(path: ".kimi/kimi.json")
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dirs = obj["work_dirs"] as? [[String: Any]] else { return [] }
        return dirs.compactMap { $0["path"] as? String }
    }

    // MARK: - Claude Code: ~/.claude/projects/<项目>/<会话 UUID>.jsonl（+ 同名目录）

    func claude() -> [SessionRecord] {
        let root = home.appending(path: ".claude/projects")
        return files(under: root, depth: 2) { $0.pathExtension == "jsonl" }
            .map { url in
                var cwd: String?, title = ""
                jsonLines(url, until: { obj in
                    if cwd == nil, let c = obj["cwd"] as? String { cwd = c }
                    if title.isEmpty, obj["type"] as? String == "user", obj["isMeta"] as? Bool != true,
                       let msg = obj["message"] as? [String: Any],
                       let text = firstText(msg["content"]), let prompt = realPrompt(text) {
                        title = prompt
                    }
                    return cwd != nil && !title.isEmpty
                })
                let sidecar = url.deletingPathExtension()
                let extra = FileManager.default.fileExists(atPath: sidecar.path) ? [sidecar] : []
                return record(.claude, sessionId: sidecar.lastPathComponent, title: title, cwd: cwd,
                              mainFile: url, urls: [url] + extra)
            }
    }

    // MARK: - Helpers

    func record(_ tool: SessionTool, sessionId: String, title: String, cwd: String?,
                mainFile: URL, urls: [URL], database: SessionDatabase? = nil,
                resumeId: String? = nil) -> SessionRecord {
        let (modified, bytes) = stats(of: urls)
        return SessionRecord(
            id: mainFile.path, tool: tool, sessionId: sessionId,
            title: title.isEmpty ? "（无标题）" : title, cwd: cwd,
            modified: modified, bytes: bytes, mainFile: mainFile, urls: urls, database: database,
            resumeId: resumeId
        )
    }

    /// 逐层列出 dir 下满足条件的条目；depth 是最多下探几层（nil 为不限）。
    func files(under dir: URL, depth: Int?, where keep: (URL) -> Bool) -> [URL] {
        guard depth != 0,
              let items = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        else { return [] }
        var result: [URL] = []
        for url in items {
            if keep(url) { result.append(url) }
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir { result += files(under: url, depth: depth.map { $0 - 1 }, where: keep) }
        }
        return result
    }

    /// 流式逐行处理 JSONL：每解析一行就交给 body，body 返回后由 stop 决定是否提前结束
    /// （标题、目录等都在文件头部，拿到后不必读取和解析剩余内容）。
    /// prefilter 按原始行内容决定该行是否值得 JSON 解析（如 Pi 只关心少数几种行）。
    @discardableResult
    func jsonLines(_ url: URL,
                   prefilter: (Data) -> Bool = { _ in true },
                   until stop: ([String: Any]) -> Bool = { _ in false }) -> [[String: Any]] {
        var result: [[String: Any]] = []
        consumeJSONLines(url, prefilter: prefilter, until: stop) { result.append($0) }
        return result
    }

    /// 逐行消费 JSONL，只保留调用方需要的内容。详情页的对话内容必须走这条路径：
    /// `jsonLines` 会把整个文件所有行都解析成字典留在数组里，大文件（上百 MB 的会话）瞬时占用会翻好几倍。
    func consumeJSONLines(_ url: URL,
                          prefilter: (Data) -> Bool = { _ in true },
                          until stop: ([String: Any]) -> Bool = { _ in false },
                          _ body: ([String: Any]) -> Void) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        LineReader.consume(chunks: { try? handle.read(upToCount: 1 << 20) }) { line in
            guard !line.isEmpty, prefilter(line),
                  let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return false }
            body(obj)
            return stop(obj)
        }
    }

    /// 行里出现了 `"role"` 字面量（只可能是 JSON 的键；字符串里的引号会被转义成 `\"role\"`，匹配不上）。
    /// 用它在 JSON 解析之前跳过工具输出等没有角色的行——大文件里这类行占了绝大多数体积。
    static func mentionsRole(_ line: Data) -> Bool {
        line.range(of: Data("\"role\"".utf8)) != nil
    }

    /// Kimi 的助手文本事件没有 role 键。
    static func mentionsKimiMessage(_ line: Data) -> Bool {
        mentionsRole(line) || hasField(line, key: "type", valuePrefix: "context.append_loop_event")
    }

    /// Grok 的消息行没有 "role" 键，说话人用顶层的 "type":"user"/"assistant" 区分。
    static func mentionsSpeaker(_ line: Data) -> Bool {
        mentionsRole(line)
            || hasField(line, key: "type", valuePrefix: "user")
            || hasField(line, key: "type", valuePrefix: "assistant")
    }

    /// 判断一行里有没有 `"key"` 字段，且它的值以 valuePrefix 开头（key、value 两侧允许空白）。
    /// 用于在 JSON 解析之前快速筛出少数几种行；比匹配裸子串稳，不会被正文里的同名词误伤。
    /// 只看该 key 第一次出现的位置——顶层字段总是排在前面，语义更准也更快。
    static func hasField(_ line: Data, key: String, valuePrefix: String) -> Bool {
        let keyData = Data("\"\(key)\"".utf8)
        // 值带一个开引号一起比对，"session" 才能同时命中 "session" 和 "session_info"
        let valueData = Data("\"\(valuePrefix)".utf8)
        guard let found = line.range(of: keyData) else { return false }
        let rest = line[found.upperBound...]
        var i = rest.startIndex
        while i < rest.endIndex, rest[i] == 0x20 || rest[i] == 0x09 { i = rest.index(after: i) }
        guard i < rest.endIndex, rest[i] == 0x3A else { return false } // ':'
        i = rest.index(after: i)
        while i < rest.endIndex, rest[i] == 0x20 || rest[i] == 0x09 { i = rest.index(after: i) }
        return rest[i...].starts(with: valueData)
    }

    /// 取第一段文本（content 可能是字符串，也可能是分段数组）。
    func firstText(_ content: Any?) -> String? {
        if let s = content as? String { return s }
        return (content as? [[String: Any]])?.lazy.compactMap { $0["text"] as? String }.first
    }

    /// 把 content 的所有文本段拼起来。
    func joinedText(_ content: Any?) -> String {
        if let s = content as? String { return s }
        let parts = (content as? [[String: Any]]) ?? []
        return parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    /// 已知的系统注入前缀（采样自真实会话）。只按前缀精确匹配，
    /// 以 < 开头的正常提问（如 HTML/XML 代码片段）不受影响。
    private static let injectedPrefixes = [
        "# AGENTS.md",
        "<environment_context>", "<user_instructions>", "<user_info>", "<turn_aborted>", "<skill>", "<image ",
        "<system-reminder>", "<command-name>", "<command-message>", "<command-args>",
        "<local-command-caveat>", "<local-command-stdout>", "<local-command-stderr>",
        "<notification", "Skill tool loaded instructions", "[cron:",
        "<bash-input>", "<bash-stdout>", "<bash-stderr>",
        // WorkBuddy（CodeBuddy Code 系）用的是带属性的标签，如 <system-reminder data-role="user-context">，
        // 与 Claude 的 <system-reminder> 不是同一个前缀，要单独列。
        "<system-reminder ", "<cb_summary>", "<teammate-message ", "<task-notification>",
        // Kimi 压缩历史后回填的合成上下文消息；MCode 每轮开头的 PTC 通知
        "<system>", "PTC is enabled",
    ]

    /// 系统注入的上下文（AGENTS.md、<environment_context>、<command-name> 等）不是用户真正说的话。
    func isInjected(_ text: String) -> Bool {
        Self.injectedPrefixes.contains { text.hasPrefix($0) }
    }

    /// WorkBuddy 的用户消息把真实提问包在 <user_query> 里，外面套着系统注入的
    /// <system-reminder> 上下文块。直接把整条当注入丢掉会连真实提问一起丢掉，
    /// 所以这里先取出 <user_query> 的内容；取不到就按原样交给上层判断。
    func workBuddyUserText(_ text: String) -> String {
        guard let open = text.range(of: "<user_query>") else { return text }
        guard let close = text.range(of: "</user_query>", range: open.upperBound..<text.endIndex) else { return text }
        let query = text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? text : query
    }

    /// 返回一行的标题文本；空白或系统注入内容返回 nil。
    func realPrompt(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !isInjected(t) else { return nil }
        let line = t.split(whereSeparator: \.isNewline).first.map(String.init) ?? t
        return String(line.prefix(120))
    }

    /// 统计一组路径的总大小和最新修改时间（目录会递归统计里面的文件）。
    func stats(of urls: [URL]) -> (Date, Int64) {
        let fm = FileManager.default
        var latest = Date.distantPast
        var bytes: Int64 = 0
        func add(_ u: URL) {
            guard let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey]) else { return }
            if let d = v.contentModificationDate, d > latest { latest = d }
            if v.isDirectory != true { bytes += Int64(v.fileSize ?? 0) }
        }
        for url in urls {
            add(url)
            if let e = fm.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey]) {
                for case let inner as URL in e { add(inner) }
            }
        }
        return (latest, bytes)
    }
}

func md5Hex(_ s: String) -> String {
    Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
}

func shellQuote(_ s: String) -> String {
    "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

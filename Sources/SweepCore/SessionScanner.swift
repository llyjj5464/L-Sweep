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
}

public enum SessionDatabase: Hashable, Sendable {
    case openCodeV1(URL)
    case openCodeV2(URL)
    case mCode(URL)
    case miMoCode(URL)
    case workBuddy(URL)

    var url: URL {
        switch self {
        case .openCodeV1(let url), .openCodeV2(let url), .mCode(let url), .miMoCode(let url),
             .workBuddy(let url): return url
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

    public init(id: String, tool: SessionTool, sessionId: String, title: String, cwd: String?,
                modified: Date, bytes: Int64, mainFile: URL, urls: [URL],
                database: SessionDatabase? = nil, softDeleted: Bool = false) {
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
        return ScanOutcome(
            records: codex + kimi(known: Set(known)) + claude + dsh() + mc + mimo + open + pi() + wb,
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

    // MARK: - Kimi: ~/.kimi/sessions/<md5(工作目录)>/<会话 UUID>/{state.json,wire.jsonl,context.jsonl}

    func kimi(known: Set<String>) -> [SessionRecord] {
        let byHash = Dictionary(known.map { (md5Hex($0), $0) }, uniquingKeysWith: { a, _ in a })
        let root = home.appending(path: ".kimi/sessions")
        return files(under: root, depth: 3) { $0.lastPathComponent == "state.json" }
            .map { state in
                let dir = state.deletingLastPathComponent()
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
                              mainFile: dir.appending(path: "context.jsonl"), urls: [dir])
            }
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
                mainFile: URL, urls: [URL], database: SessionDatabase? = nil) -> SessionRecord {
        let (modified, bytes) = stats(of: urls)
        return SessionRecord(
            id: mainFile.path, tool: tool, sessionId: sessionId,
            title: title.isEmpty ? "（无标题）" : title, cwd: cwd,
            modified: modified, bytes: bytes, mainFile: mainFile, urls: urls, database: database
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
        "<environment_context>", "<user_instructions>", "<turn_aborted>", "<skill>", "<image ",
        "<system-reminder>", "<command-name>", "<command-message>", "<command-args>",
        "<local-command-caveat>", "<local-command-stdout>", "<local-command-stderr>",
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

// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// id 必须稳定（同一次加载内不变）：SwiftUI 的 ForEach 拿它做身份，
/// 如果每次加载都生成新 UUID，一挂动画整屏就会重放入场。用「角色 + 序号」。
public struct TranscriptMessage: Identifiable, Sendable {
    public let id: String
    public let isUser: Bool
    public let text: String

    public init(index: Int, isUser: Bool, text: String) {
        id = "\(isUser ? "u" : "a")-\(index)"
        self.isUser = isUser
        self.text = text
    }
}

extension SessionScanner {
    /// 读取会话的用户与助手文本；工具调用、思考过程和系统注入内容都不显示。
    ///
    /// 文件型会话逐行流式解析，只把用户/助手文本留在内存里；不先把整个文件解析成字典数组
    /// （大文件会这样翻好几倍占用）。扫描路径本来就是流式早停的，这里以前不是。
    public func transcript(of session: SessionRecord) -> [TranscriptMessage] {
        if session.tool == .opencode || session.tool == .mimocode { return openCodeTranscript(of: session) }
        if session.tool == .hermes || session.tool == .openclaw { return databaseTranscript(of: session) }
        if session.tool == .zcode { return zcodeTranscript(of: session) }
        if session.tool == .mcode,
           session.mainFile.pathExtension != "jsonl" || !FileManager.default.fileExists(atPath: session.mainFile.path) {
            return mcodeDatabaseTranscript(of: session)
        }

        var messages: [TranscriptMessage] = []
        if session.tool == .dsh {
            consumeDSHObjects(session.mainFile) { obj in
                if let message = fileTranscriptMessage(obj, tool: .dsh, index: messages.count) { messages.append(message) }
            }
            return messages
        }
        consumeJSONLines(session.mainFile,
                         prefilter: session.tool == .grok ? SessionScanner.mentionsSpeaker
                            : session.tool == .kimi ? SessionScanner.mentionsKimiMessage : SessionScanner.mentionsRole) { obj in
            if let message = fileTranscriptMessage(obj, tool: session.tool, index: messages.count) { messages.append(message) }
        }
        return messages
    }

    /// 从一行文件记录里取用户 / 助手消息；其他内容返回 nil。
    /// index 用于生成稳定的消息 id。
    func fileTranscriptMessage(_ obj: [String: Any], tool: SessionTool, index: Int) -> TranscriptMessage? {
        var role: String?
        var content: Any?
        switch tool {
        case .codex:
            guard obj["type"] as? String == "response_item",
                  let p = obj["payload"] as? [String: Any], p["type"] as? String == "message" else { return nil }
            role = p["role"] as? String
            content = p["content"]
        case .claude, .qoder:
            // Qoder 复用 Claude Code 的会话格式。
            guard obj["isMeta"] as? Bool != true, obj["isSidechain"] as? Bool != true,
                  let m = obj["message"] as? [String: Any] else { return nil }
            role = obj["type"] as? String
            content = m["content"]
        case .kimi:
            // 新版 kimi-code 的助手正文在循环事件里；用户消息包在 context.append_message 里。
            if obj["type"] as? String == "context.append_loop_event" {
                guard let event = obj["event"] as? [String: Any], event["type"] as? String == "content.part",
                      let part = event["part"] as? [String: Any], part["type"] as? String == "text" else { return nil }
                role = "assistant"
                content = [part]
            } else if obj["type"] as? String == "context.append_message",
                      let message = obj["message"] as? [String: Any] {
                role = message["role"] as? String
                content = message["content"]
            } else {
                role = obj["role"] as? String
                content = obj["content"]
            }
        case .dsh:
            guard let message = dshMessage(obj) else { return nil }
            role = message["role"] as? String
            content = message["content"]
        case .mcode:
            guard let message = mcodeMessage(obj) else { return nil }
            role = message["role"] as? String
            content = message["content"]
        case .pi:
            guard obj["type"] as? String == "message",
                  let message = obj["message"] as? [String: Any] else { return nil }
            role = message["role"] as? String
            content = message["content"]
        case .workbuddy:
            // WorkBuddy 的 message 行顶层就有 role 和 content（content 是分段数组）。
            guard obj["type"] as? String == "message" else { return nil }
            role = obj["role"] as? String
            content = obj["content"]
        case .grok:
            // Grok 的 chat_history.jsonl 用顶层 type 区分说话人（没有 role 键）。
            role = obj["type"] as? String
            content = obj["content"]
        case .cursor:
            // Cursor agent 转录：顶层 role，内容是 Anthropic 风格的 message.content[] 块。
            guard let message = obj["message"] as? [String: Any] else { return nil }
            role = obj["role"] as? String
            content = message["content"]
        case .opencode, .mimocode, .hermes, .openclaw, .zcode:
            return nil
        }
        guard let role, role == "user" || role == "assistant" else { return nil }
        var text = joinedText(content).trimmingCharacters(in: .whitespacesAndNewlines)
        // WorkBuddy / Grok / Cursor 的用户消息都把真实提问包在 <user_query> 标签里。
        if tool == .workbuddy || tool == .grok || tool == .cursor, role == "user" {
            text = workBuddyUserText(text)
        }
        guard !text.isEmpty, !(role == "user" && isInjected(text)) else { return nil }
        return TranscriptMessage(index: index, isUser: role == "user", text: text)
    }
}

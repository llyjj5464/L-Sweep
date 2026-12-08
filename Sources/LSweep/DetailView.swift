// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import SweepCore

struct DetailView: View {
    @ObservedObject var store: SessionStore

    var body: some View {
        if let s = store.detail {
            VStack(alignment: .leading, spacing: 10) {
                header(s)
                Divider()
                if store.detailLoading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if store.transcript.isEmpty {
                    Text("没有可显示的对话")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(store.transcript) { m in
                                bubble(m, tint: s.tool.tint)
                            }
                        }
                        .padding(.trailing, 8)
                    }
                }
            }
            .padding(12)
        } else {
            VStack(spacing: 10) {
                EmptyBadge(systemName: "text.bubble")
                Text("选中一个会话查看对话内容")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func header(_ s: SessionRecord) -> some View {
        let tint = s.tool.tint
        return VStack(alignment: .leading, spacing: 8) {
            Text(s.title).font(.headline).lineLimit(2).textSelection(.enabled)
            HStack(spacing: 8) {
                ToolTag(text: s.tool.rawValue, color: tint)
                if s.softDeleted {
                    Text("已删除（内容仍在磁盘）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 4) {
                    Image(systemName: "folder").foregroundStyle(tint)
                    Text(s.projectLabel)
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            Text("会话 ID \(s.sessionId)")
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "terminal")
                    .font(.caption)
                    .foregroundStyle(tint)
                Text(s.resumeCommand)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .cardStyle(tint: tint)
            HStack {
                Button("复制恢复命令") { store.copyResumeCommand() }
                    .buttonStyle(.borderedProminent)
                    .tint(tint)
                Button("在访达中打开目录") { store.openDirectory() }
                    .disabled(s.cwd == nil)
            }
        }
        .padding(10)
        // 收敛：去掉渐变，只留一层淡 tint 底 + hairline 描边，强调留给"复制恢复命令"按钮
        .background(tint.opacity(0.05), in: RoundedRectangle(cornerRadius: DSRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.card, style: .continuous)
                .strokeBorder(tint.opacity(0.2), lineWidth: 1)
        )
    }

    private func bubble(_ m: TranscriptMessage, tint: Color) -> some View {
        // 用户气泡用中性色：蓝色已被选中高亮和 OpenCode 品牌色占用，
        // 谁在说话由标签文字承载，颜色不再多义。
        let color = m.isUser ? Color.primary : tint
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Dot(color: color)
                Text(m.isUser ? "我" : "助手")
                    .font(.caption.bold())
            }
            MessageBody(text: m.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle(tint: color)
        }
    }
}

/// 对话正文：AI coding agent 的会话里大量是代码和命令，
/// 按 ``` 围栏切段，代码段用等宽字体 + 浅底展示；围栏不成对时整段按普通文本兜底。
private struct MessageBody: View {
    let text: String

    private struct Segment {
        let isCode: Bool
        let text: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(simpleSegments.enumerated()), id: \.offset) { _, segment in
                if segment.isCode {
                    Text(segment.text)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(Color.primary.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: DSRadius.code, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: DSRadius.code, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                        )
                } else {
                    Text(segment.text)
                        .textSelection(.enabled)
                }
            }
        }
    }

    /// 状态机切段：非围栏文本 → 围栏代码 → 文本 → …
    private var simpleSegments: [Segment] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let fenceCount = lines.filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }.count
        if fenceCount % 2 != 0 || fenceCount == 0 {
            return [Segment(isCode: false, text: text)]
        }

        var result: [Segment] = []
        var buffer: [String] = []
        var inCode = false

        func flush(isCode: Bool) {
            let content = buffer.joined(separator: "\n")
            buffer = []
            guard !content.isEmpty else { return }
            result.append(Segment(isCode: isCode, text: content))
        }

        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                flush(isCode: inCode)
                inCode.toggle()
            } else {
                buffer.append(line)
            }
        }
        flush(isCode: inCode)
        return result
    }
}

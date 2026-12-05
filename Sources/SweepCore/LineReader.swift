// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// 逐行切分工具：把数据块流切成完整行，逐行交给处理函数。
///
/// 各家 agent 的会话文件都是一行一条 JSON 记录。整文件读入再 split 会把
/// 大文件展开成成千上万个字符串切片（实测 128 MB 的 Codex 会话光 split 就要 2.4 秒），
/// 而标题、目录这些元数据永远在文件头部，所以按块流式切分、拿到就停。
enum LineReader {
    /// 从块流中逐行切分。process 返回 true 表示提前结束。
    static func consume(chunks: () -> Data?, process: (Data) -> Bool) {
        var pending = Data()
        let newline = Data([0x0A])
        while let chunk = chunks(), !chunk.isEmpty {
            pending.append(chunk)
            var cursor = pending.startIndex
            while let nl = pending.range(of: newline, in: cursor..<pending.endIndex) {
                if process(pending[cursor..<nl.lowerBound]) { return }
                cursor = nl.upperBound
            }
            pending = Data(pending[cursor..<pending.endIndex])
        }
        // 最后一行可能没有换行符
        if !pending.isEmpty { _ = process(pending) }
    }

    /// 从单块数据里逐行切分。
    static func consume(_ data: Data, process: (Data) -> Bool) {
        var iterator = [data].makeIterator()
        consume(chunks: { iterator.next() }, process: process)
    }
}

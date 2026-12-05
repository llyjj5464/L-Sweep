// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// 会话排序方式。
public enum SessionSort: String, CaseIterable, Sendable {
    case modifiedDesc = "最新在前"
    case modifiedAsc = "最旧在前"
    case sizeDesc = "大小从大到小"
    case tool = "按工具"

    public func sort(_ a: SessionRecord, _ b: SessionRecord) -> Bool {
        switch self {
        case .modifiedDesc: return a.modified > b.modified
        case .modifiedAsc: return a.modified < b.modified
        case .sizeDesc: return a.bytes > b.bytes
        case .tool: return a.tool.rawValue < b.tool.rawValue || (a.tool == b.tool && a.modified > b.modified)
        }
    }
}

/// 列表筛选条件：工具过滤 + 关键字搜索。
public struct SessionFilter: Sendable {
    /// nil = 全部工具
    public var tool: SessionTool?
    /// 标题、项目目录、工具名里搜索的关键词。
    public var query: String

    public init(tool: SessionTool? = nil, query: String = "") {
        self.tool = tool
        self.query = query
    }

    /// 按条件筛选并排序。
    public func apply(to records: [SessionRecord], sort: SessionSort) -> [SessionRecord] {
        var list = records
        if let tool {
            list = list.filter { $0.tool == tool }
        }
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            list = list.filter {
                $0.title.localizedCaseInsensitiveContains(q)
                    || $0.projectLabel.localizedCaseInsensitiveContains(q)
                    || $0.tool.rawValue.localizedCaseInsensitiveContains(q)
            }
        }
        return list.sorted(by: sort.sort)
    }
}

/// 批量选择操作。全部只作用于"当前可见（筛选后）的会话"。
public enum SessionSelection {
    /// 全选 / 取消全选：可见的都已选中就取消，否则全部选中。
    public static func toggleAll(visible: [String], current: Set<String>) -> Set<String> {
        var next = current
        if visible.allSatisfy(current.contains) {
            next.subtract(visible)
        } else {
            next.formUnion(visible)
        }
        return next
    }

    /// 反选：可见的取消，没选中的选中。
    public static func invert(visible: [String], current: Set<String>) -> Set<String> {
        let inView = Set(visible)
        var next = current
        next.subtract(inView)
        next.formUnion(inView.subtracting(current))
        return next
    }

    /// 选中某个工具的全部会话。
    public static func adding(tool: SessionTool, in records: [SessionRecord]) -> Set<String> {
        Set(records.filter { $0.tool == tool }.map(\.id))
    }
}

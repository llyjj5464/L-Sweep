// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import SweepCore

/// 列表筛选、排序、批量选择的纯逻辑。
@Suite struct SessionQueryTests {
    func record(_ id: String, _ tool: SessionTool, _ title: String,
                 _ cwd: String? = "/work/app", modified: Date = .now, bytes: Int64 = 0) -> SessionRecord {
        SessionRecord(id: id, tool: tool, sessionId: id, title: title, cwd: cwd,
                      modified: modified, bytes: bytes,
                      mainFile: URL(fileURLWithPath: "/tmp/\(id)"), urls: [])
    }

    @Test func filterByToolAndKeyword() {
        let records = [
            record("a", .codex, "修复登录页", modified: Date(timeIntervalSince1970: 3000)),
            record("b", .claude, "写个测试", "/work/other", modified: Date(timeIntervalSince1970: 2000)),
            record("c", .codex, "性能优化", "/work/other", modified: Date(timeIntervalSince1970: 1000)),
        ]
        #expect(SessionFilter(tool: .codex).apply(to: records, sort: .modifiedDesc).map(\.id) == ["a", "c"])
        #expect(SessionFilter(query: "测试").apply(to: records, sort: .modifiedDesc).map(\.id) == ["b"])
        #expect(SessionFilter(query: "other").apply(to: records, sort: .modifiedDesc).map(\.id).sorted() == ["b", "c"])
        #expect(SessionFilter(query: "codex").apply(to: records, sort: .modifiedDesc).map(\.id).sorted() == ["a", "c"])
        #expect(SessionFilter(query: "  ").apply(to: records, sort: .modifiedDesc).count == 3)
        #expect(SessionFilter(query: "没有的东西").apply(to: records, sort: .modifiedDesc).isEmpty)
    }

    @Test func filterMatchesUnknownDirectoryLabel() {
        let records = [record("a", .kimi, "标题", nil)]
        #expect(SessionFilter(query: "未知目录").apply(to: records, sort: .modifiedDesc).map(\.id) == ["a"])
    }

    @Test func sortModes() {
        let old = record("old", .codex, "旧", modified: Date(timeIntervalSince1970: 1000), bytes: 10)
        let new = record("new", .codex, "新", modified: Date(timeIntervalSince1970: 2000), bytes: 20)
        let big = record("big", .claude, "大", modified: Date(timeIntervalSince1970: 1500), bytes: 99)
        let all = [old, new, big]
        #expect(SessionSort.modifiedDesc.apply(all).map(\.id) == ["new", "big", "old"])
        #expect(SessionSort.modifiedAsc.apply(all).map(\.id) == ["old", "big", "new"])
        #expect(SessionSort.sizeDesc.apply(all).map(\.id) == ["big", "new", "old"])
        // 同工具按时间倒序，不同工具按名称
        #expect(SessionSort.tool.apply(all).map(\.id) == ["big", "new", "old"])
    }

    @Test func toggleAllSelectsThenDeselects() {
        let visible = ["a", "b"]
        let once = SessionSelection.toggleAll(visible: visible, current: [])
        #expect(once == ["a", "b"])
        let twice = SessionSelection.toggleAll(visible: visible, current: once)
        #expect(twice.isEmpty)
        // 只影响可见的部分
        let partial = SessionSelection.toggleAll(visible: visible, current: ["c"])
        #expect(partial == ["a", "b", "c"])
    }

    @Test func invertFlipsOnlyVisible() {
        let next = SessionSelection.invert(visible: ["a", "b"], current: ["b", "c"])
        #expect(next == ["a", "c"])
    }

    @Test func selectToolPicksOnlyThatTool() {
        let records = [
            record("a", .codex, "x"),
            record("b", .codex, "y"),
            record("c", .claude, "z"),
        ]
        #expect(SessionSelection.adding(tool: .codex, in: records) == ["a", "b"])
        #expect(SessionSelection.adding(tool: .claude, in: records) == ["c"])
    }
}

extension SessionSort {
    /// 方便断言的排序入口。
    func apply(_ records: [SessionRecord]) -> [SessionRecord] {
        records.sorted(by: sort)
    }
}

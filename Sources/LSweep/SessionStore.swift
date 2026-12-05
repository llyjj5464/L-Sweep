// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation
import SweepCore

@MainActor
final class SessionStore: ObservableObject {
    @Published var sessions: [SessionRecord] = [] { didSet { recomputeFiltered() } }
    @Published var selection = Set<String>() { didSet { loadDetail() } }
    @Published var query = "" { didSet { recomputeFiltered() } }
    /// nil = 显示全部工具
    @Published var toolFilter: SessionTool? { didSet { recomputeFiltered() } }
    @Published var sortMode: SessionSort = .modifiedDesc { didSet { recomputeFiltered() } }
    @Published var loading = false
    @Published var showConfirm = false
    @Published var message: String?
    /// 最近一条提示是不是错误（决定提示颜色）。
    @Published var messageIsError = false
    private var messageDismissTask: Task<Void, Never>?

    /// 设提示：成功提示 3.5s 自动消失（否则"已移入废纸篓"会一直挂在底栏），
    /// 失败提示常驻——破坏性操作的结果必须看得见。
    func setMessage(_ text: String, isError: Bool) {
        messageDismissTask?.cancel()
        message = text
        messageIsError = isError
        guard !isError else { return }
        messageDismissTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            if self.message == text { self.message = nil }
        }
    }
    @Published private(set) var detail: SessionRecord?
    @Published private(set) var transcript: [TranscriptMessage] = []
    @Published private(set) var detailLoading = false

    /// 当前筛选结果。缓存起来：筛选条件变化时算一次，而不是每次视图求值都全量过滤 + 排序
    /// （列表、空态判断、底部统计在同一次渲染里各取一次，搜索框每敲一个字符都会触发）。
    @Published private(set) var filtered: [SessionRecord] = []
    /// 当前筛选结果的总大小。
    @Published private(set) var filteredBytes: Int64 = 0

    private let scanner = SessionScanner()

    private func recomputeFiltered() {
        let list = SessionFilter(tool: toolFilter, query: query).apply(to: sessions, sort: sortMode)
        filtered = list
        filteredBytes = list.reduce(0) { $0 + $1.bytes }
    }

    var selectedRecords: [SessionRecord] {
        sessions.filter { selection.contains($0.id) }
    }

    /// 全选当前筛选/搜索出来的会话；再点一次是取消全选。
    func toggleSelectAll() {
        selection = SessionSelection.toggleAll(visible: filtered.map(\.id), current: selection)
    }

    /// 选中当前筛选结果里某个工具的全部会话。
    func selectTool(_ tool: SessionTool) {
        selection.formUnion(SessionSelection.adding(tool: tool, in: filtered))
    }

    /// 反选当前筛选结果（已选的取消，没选的选中）。
    func invertSelection() {
        selection = SessionSelection.invert(visible: filtered.map(\.id), current: selection)
    }

    func reload() {
        loading = true
        let scanner = scanner
        Task.detached {
            let outcome = scanner.scan()
            let found = outcome.records.sorted { $0.modified > $1.modified }
            await MainActor.run {
                self.sessions = found
                self.selection = self.selection.intersection(found.map(\.id))
                self.loading = false
                if !outcome.failedTools.isEmpty {
                    let names = outcome.failedTools.map(\.rawValue).joined(separator: "、")
                    self.setMessage("读取 \(names) 会话失败（数据库损坏或被占用），对应会话未显示", isError: true)
                }
            }
        }
    }

    /// 只选中一个会话时加载它的对话内容；对话在后台线程读取。
    private func loadDetail() {
        transcript = []
        guard selection.count == 1, let id = selection.first,
              let s = sessions.first(where: { $0.id == id }) else {
            detail = nil
            detailLoading = false
            return
        }
        detail = s
        detailLoading = true
        let scanner = scanner
        Task.detached {
            let msgs = scanner.transcript(of: s)
            await MainActor.run {
                // 用户可能已经切换到别的会话，丢弃过期结果
                guard self.detail?.id == s.id else { return }
                self.transcript = msgs
                self.detailLoading = false
            }
        }
    }

    func copyResumeCommand() {
        guard let d = detail else { return }
        copyResumeCommand(d)
    }

    func copyResumeCommand(_ record: SessionRecord) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(record.resumeCommand, forType: .string)
        setMessage("已复制恢复命令", isError: false)
    }

    func revealInFinder(_ record: SessionRecord) {
        guard FileManager.default.fileExists(atPath: record.mainFile.path) else {
            setMessage("会话文件已不存在", isError: true)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([record.mainFile])
    }

    func confirmTrash(_ record: SessionRecord) {
        if !selection.contains(record.id) { selection = [record.id] }
        showConfirm = true
    }

    func openDirectory() {
        guard let cwd = detail?.cwd, FileManager.default.fileExists(atPath: cwd) else {
            setMessage("目录未知或已不存在", isError: true)
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: cwd))
    }

    /// 把所选会话移入废纸篓；共享数据库先备份再删除记录。列表先更新，磁盘操作放到后台线程。
    func trashSelected() {
        let records = selectedRecords
        let count = records.count
        let ids = Set(records.map(\.id))
        let scanner = scanner
        sessions.removeAll { ids.contains($0.id) }
        selection = []
        loading = true
        Task.detached {
            let failed = scanner.trash(records)
            await MainActor.run {
                self.setMessage(failed == 0
                    ? "已移入废纸篓：\(count) 个会话"
                    : "有 \(failed) 个会话处理失败，其余 \(count - failed) 个会话已处理", isError: failed != 0)
                if failed == 0 { self.loading = false } else { self.reload() }
            }
        }
    }
}

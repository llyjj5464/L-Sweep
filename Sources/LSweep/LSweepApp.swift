// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import SweepCore

@main
struct LSweepApp: App {
    @StateObject private var store = SessionStore()

    var body: some Scene {
        WindowGroup("L-Sweep · 会话清理") {
            ContentView(store: store)
                .frame(minWidth: 720, minHeight: 560)
                .onAppear { store.reload() }
        }
        .commands {
            // 用户明确不要键盘快捷键（避免与其他 app 打架），菜单栏只提供无快捷键的命令入口。
            CommandMenu("会话") {
                Button("刷新") { store.reload() }.disabled(store.loading)
                Divider()
                Button("全选 / 取消全选") { store.toggleSelectAll() }
                Button("反选") { store.invertSelection() }
                Divider()
                Button("移到废纸篓…") { store.showConfirm = true }
                    .disabled(store.selection.isEmpty || store.loading)
            }
        }
    }
}

struct ContentView: View {
    @ObservedObject var store: SessionStore

    var body: some View {
        HSplitView {
            sessionList
                .frame(minWidth: 380)
            DetailView(store: store)
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .searchable(text: $store.query, prompt: "搜索标题、目录或工具")
        .toolbar {
            // 三个菜单合并成一个，避免窄窗口下搜索框挤压工具栏
            ToolbarItem {
                Menu("筛选") {
                    Menu("多选") {
                        Button("全选 / 取消全选") { store.toggleSelectAll() }
                        Button("反选") { store.invertSelection() }
                        Divider()
                        ForEach(SessionTool.alphabeticalCases, id: \.self) { t in
                            Button("选中当前筛选的 \(t.rawValue)") { store.selectTool(t) }
                        }
                    }
                    Menu("工具: \(store.toolFilter?.rawValue ?? "全部")") {
                        Button("全部") { store.toolFilter = nil }
                        ForEach(SessionTool.alphabeticalCases, id: \.self) { t in
                            Button(t.rawValue) { store.toolFilter = t }
                        }
                    }
                    Menu("排序: \(store.sortMode.rawValue)") {
                        ForEach(SessionSort.allCases, id: \.self) { m in
                            Button(m.rawValue) { store.sortMode = m }
                        }
                    }
                }
            }
            ToolbarItem {
                HStack(spacing: 6) {
                    Button("刷新") { store.reload() }
                        .disabled(store.loading)
                    // 已经有数据时的刷新进度：小指示器挂在刷新按钮旁，不遮整个界面
                    if store.loading && !store.sessions.isEmpty {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            ToolbarItem {
                Button("移到废纸篓") { store.showConfirm = true }
                    .tint(.red)
                    .disabled(store.selection.isEmpty || store.loading)
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 12) {
                if let msg = store.message {
                    Label {
                        Text(msg).foregroundStyle(store.messageIsError ? Color.orange : Color.green)
                    } icon: {
                        Image(systemName: store.messageIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(store.messageIsError ? Color.orange : Color.green)
                    }
                }
                Spacer()
                // 口径一致：个数和体积都按当前筛选算，同时给出总数
                HStack(spacing: 0) {
                    Text("会话 \(store.filtered.count)/\(store.sessions.count)（\(ByteCountFormatter.string(fromByteCount: store.filteredBytes, countStyle: .file))），已选 ")
                    Text("\(store.selection.count) 个")
                        .foregroundStyle(store.selection.isEmpty ? Color.secondary : Color.accentColor)
                    Text(" ")
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.bar)
        }
        .alert("移到废纸篓？", isPresented: $store.showConfirm) {
            Button("移到废纸篓", role: .destructive) { store.trashSelected() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将移走 \(store.selection.count) 个会话。普通会话文件会进入废纸篓；MCode、OpenCode 和 MiMo Code 会先将数据库备份放入废纸篓，再删除选中的记录。")
        }
    }

    /// 空态 / 加载态只盖左栏列表，不再盖住右侧详情。
    /// 分支：首次扫描中 / 完全没有会话 / 有会话但当前筛选为空。
    private var listStateOverlay: some View {
        Group {
            if store.loading && store.sessions.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在扫描所有工具的会话…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else if store.sessions.isEmpty {
                VStack(spacing: 10) {
                    EmptyBadge(systemName: "tray")
                    Text("没有找到任何会话")
                        .foregroundStyle(.secondary)
                }
            } else if store.filtered.isEmpty {
                VStack(spacing: 10) {
                    EmptyBadge(systemName: "magnifyingglass")
                    Text(store.query.isEmpty ? "当前筛选下没有会话" : "没有匹配“\(store.query)”的会话")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.bar.opacity(0.001))
    }

    private var sessionList: some View {
        List(store.filtered, selection: $store.selection) { s in
            HStack(alignment: .top, spacing: 10) {
                HStack(spacing: 4) {
                    ToolTag(text: s.tool.rawValue, color: s.tool.tint)
                        .opacity(s.softDeleted ? 0.55 : 1)
                    if s.softDeleted {
                        Text("已删")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.4), lineWidth: 1))
                    }
                }
                .frame(width: 108, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.title).lineLimit(1)
                    Text(s.projectLabel)
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text(s.modified, format: .dateTime.month().day().hour().minute())
                        .monospacedDigit()
                    Text(ByteCountFormatter.string(fromByteCount: s.bytes, countStyle: .file))
                        .monospacedDigit()
                }
                // 定宽右列：日期宽度随数字变化时，标题可用宽度不再逐行跳动
                .frame(width: 118, alignment: .trailing)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 3)
            .contextMenu {
                Button("拷贝恢复命令") { store.copyResumeCommand(s) }
                Button("在访达中显示") { store.revealInFinder(s) }
                Divider()
                Button("移到废纸篓", role: .destructive) { store.confirmTrash(s) }
            }
        }
        .overlay { listStateOverlay.allowsHitTesting(false) }
    }
}

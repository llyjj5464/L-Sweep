// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import SweepCore

private extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

extension SessionTool {
    /// 每个工具一个主色：列表色条、徽章、气泡、按钮都用它。
    /// 注意避开 .orange——那是错误提示色。
    var tint: Color {
        switch self {
        case .codex: return .indigo
        case .kimi: return .teal
        case .claude: return Color(hex: 0xC96442) // Claude 的陶土色，不再与错误色撞车
        case .dsh: return Color(hex: 0x4D6BFE)
        case .mcode: return Color(hex: 0xB4393C)
        case .mimocode: return Color(hex: 0xFF6900)
        case .opencode: return Color(hex: 0x007AFF)
        case .pi: return Color(hex: 0x6F875F)
        case .workbuddy: return Color(hex: 0x00A3A3)
        }
    }
}

/// 设计 token（最小集）：圆角与间距只有这几档，别再各处随手写。
enum DSRadius {
    /// 卡片 / 大容器的圆角。
    static let card: CGFloat = 10
    /// 代码块等内嵌元素的圆角。
    static let code: CGFloat = 8
}

/// 主色实心的小胶囊标签。底色统一压暗一档：
/// 中间调底色（.orange、#FF6900 这类）配 caption2 白字对比度多数低于 4.5:1。
struct ToolTag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(.white)
            .background(
                Capsule()
                    .fill(color)
                    .overlay(Capsule().fill(Color.black.opacity(0.24)))
            )
    }
}

/// 主色圆点，用在“谁说的”这类标签前面。
struct Dot: View {
    let color: Color

    var body: some View {
        Circle().fill(color).frame(width: 7, height: 7)
    }
}

extension View {
    /// 统一的浅色卡片：主色淡底 + 折线圆角。
    func cardStyle(tint: Color, radius: CGFloat = DSRadius.card) -> some View {
        padding(8)
            .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

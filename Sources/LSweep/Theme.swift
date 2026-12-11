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
    /// 筛选菜单里的工具按字母顺序列；核心逻辑仍按枚举声明序，这里只排界面。
    static var alphabeticalCases: [SessionTool] {
        allCases.sorted { $0.rawValue < $1.rawValue }
    }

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
        case .grok: return Color(hex: 0xEC4899)
        case .cursor: return Color(hex: 0x475569)
        case .qoder: return Color(hex: 0x7C3AED)
        case .hermes: return Color(hex: 0xD97706)
        case .openclaw: return Color(hex: 0x0D9488)
        case .zcode: return Color(hex: 0x3F3F46) // ZCode 的黑白图标，用石墨色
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

extension Color {
    /// 朝某个方向预混色（比如朝黑压暗徽章底）。用 NSColor.blended 预先算出纯色，
    /// 而不是叠一个黑色遮罩视图——遮罩会让徽章边缘多一层半透明像素，打印/缩放时发灰。
    func blended(toward target: Color, fraction: Double) -> Color {
        guard let base = NSColor(self).usingColorSpace(.sRGB),
              let goal = NSColor(target).usingColorSpace(.sRGB) else { return self }
        return Color(nsColor: base.blended(withFraction: fraction, of: goal) ?? base)
    }
}

/// 主色实心的小胶囊标签。底色压暗一档：
/// 中间调底色（.orange、#FF6900 这类）配 caption2 白字对比度多数低于 4.5:1。
/// 浅色模式下没有系统级的深色补偿，需要压得更狠（0.35）才能达标；
/// 深色模式下 0.24 即可（#007AFF 压暗后 ≈ 4.6:1，#FF6900 ≈ 5.5:1）。
struct ToolTag: View {
    let text: String
    let color: Color

    @Environment(\.colorScheme) private var colorScheme

    /// 白字压暗底的混合比例：与旧遮罩方案等值（遮罩透明度即混合比例），
    /// 中间调底色（.orange、#FF6900 这类）配 caption2 白字才够 4.5:1。
    private var darkening: Double { colorScheme == .dark ? 0.24 : 0.35 }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(.white)
            .background(
                Capsule()
                    .fill(color.blended(toward: .black, fraction: darkening))
                    // 顶边一线白高光：徽章边缘在深色窗口里不发闷的关键。
                    .overlay(
                        Capsule()
                            .strokeBorder(.white.opacity(colorScheme == .dark ? 0.18 : 0.25), lineWidth: 0.5)
                    )
            )
    }
}

/// 空态图标底托：毛玻璃圆盘 + 主符号。空态不再是一个裸符号漂在窗口里。
struct EmptyBadge: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.title)
            .foregroundStyle(.secondary)
            .frame(width: 52, height: 52)
            // macOS 13 没有 Liquid Glass（26+ 才有），standard material 是这里
            // 能用的最厚材质：比实底灰块轻，又不依赖新系统。
            .background(.thinMaterial, in: Circle())
            .overlay(Circle().strokeBorder(.separator.opacity(0.6), lineWidth: 1))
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
    /// 统一的浅色卡片：主色淡底 + 同色系 hairline 描边 + 折线圆角。
    /// 描边是这套界面质感的主要来源——暗色模式下淡底色容易糊成一团，
    /// 1pt 的 tint 描边把卡片轮廓从窗口背景里托出来。
    func cardStyle(tint: Color, radius: CGFloat = DSRadius.card) -> some View {
        padding(8)
            .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(tint.opacity(0.25), lineWidth: 1)
            )
    }
}

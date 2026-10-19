import SwiftUI

/// 导出记录的状态机。两态单向推进：
///
///     已导出（导出成功即诞生）──右键标记──▶ 已报销（终态）
///
/// - 直接导出模型下记录只在「导出报销包」成功那一刻生成，生而「已导出」；
///   pending 仅是新建对象在内存中的初始值，正常流程不会落库
///   （历史遗留的 pending 记录已由 V4 迁移清除）。
/// - 已报销为终态：不回退，避免丢失报销标记。
/// - 重新导出报销包 / 单独导出 Excel 不改变状态。
enum ReimburseStatus: String, CaseIterable, Identifiable {
    case pending     = "pending"      // 未导出
    case exported    = "exported"     // 已导出
    case reimbursed  = "reimbursed"   // 已报销（终态）

    /// 展示名。
    var displayName: String {
        switch self {
        case .pending:    return "未导出"
        case .exported:   return "已导出"
        case .reimbursed: return "已报销"
        }
    }

    /// 徽标颜色：灰 → 蓝 → 绿，体现进度推进。
    var color: Color {
        switch self {
        case .pending:    return .secondary
        case .exported:   return .blue
        case .reimbursed: return .green
        }
    }

    /// 圆点图标。
    var systemImage: String {
        switch self {
        case .pending:    return "circle"
        case .exported:   return "circle.fill"
        case .reimbursed: return "checkmark.circle.fill"
        }
    }

    /// 排序权重：未导出 > 已导出 > 已报销（未处理的排前）。
    var sortOrder: Int {
        switch self {
        case .pending:    return 0
        case .exported:   return 1
        case .reimbursed: return 2
        }
    }

    // Identifiable
    var id: String { rawValue }
}

extension Color {
    /// 小字号警示文字（待核对/缺金额/待建档）专用橙：
    /// 浅色模式比系统橙深一档（白底 ≈5:1，caption 字号达标），
    /// 深色模式回亮橙（深底本身够对比）。图标可继续用系统橙。
    static let warningText = Color(nsColor: NSColor(
        name: nil,
        dynamicProvider: { appearance in
            let isDark = appearance.bestMatch(from: [
                .darkAqua, .vibrantDark,
                .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark
            ]) != nil
            return isDark
                ? NSColor(red: 1.00, green: 0.62, blue: 0.04, alpha: 1)
                : NSColor(red: 0.68, green: 0.34, blue: 0.02, alpha: 1)
        }
    ))
}

import Foundation
import SwiftData

/// 导出记录：一次报销的存档（「导出报销包」成功那一刻自动生成）。
/// 单用户使用，无申请人概念，仅用一个标题区分记录（如“示例-10月报销”）。
/// 历史上它曾是手动创建的“报销单分组”（先建容器再装票）；主客易位后
/// 不再有手动创建入口，只作为导出边界、状态机与终态锁的载体。
@Model
final class ReimburseGroup {
    @Attribute(.unique) var id: UUID
    var title: String          // 分组标题
    var reason: String         // 报销事由/备注
    var date: Date             // 报销日期
    var createdAt: Date

    /// 状态原始值（SwiftData 对 enum 迁移有兼容坑，用 String 存储 + 计算属性桥接）。
    /// 取值见 ReimburseStatus.rawValue：pending / exported / reimbursed。
    /// 注意：声明处必须给默认值，SwiftData 才能对旧库做 lightweight migration（自动加列）。
    var statusValue: String = ReimburseStatus.pending.rawValue

    // ponytail: 为兼容现有 SwiftData 库暂保留 cascade；删除入口必须先解除发票归属。
    // 若未来出现第二个删除入口，再用版本化迁移统一改为 nullify。
    @Relationship(deleteRule: .cascade, inverse: \Invoice.group)
    var invoices: [Invoice] = []

    init(title: String, reason: String, date: Date = .now, createdAt: Date = .now) {
        self.id = UUID()
        self.title = title
        self.reason = reason
        self.date = date
        self.createdAt = createdAt
        self.statusValue = ReimburseStatus.pending.rawValue
    }

    /// 业务层状态：桥接 statusValue ↔ ReimburseStatus。
    var status: ReimburseStatus {
        get { ReimburseStatus(rawValue: statusValue) ?? .pending }
        set { statusValue = newValue.rawValue }
    }

    /// 导出报销包后调用：未导出 → 已导出。
    /// 已报销为终态，不回退（保持报销标记不丢失）。
    func markExported() {
        if status == .pending {
            status = .exported
        }
    }

    /// 分组总额 = 其下所有发票金额之和（不再冗余存储 amount 列）。
    var totalAmount: Double {
        invoices.reduce(0) { $0 + ($1.amount ?? 0) }
    }
}

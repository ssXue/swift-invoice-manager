import Foundation
import SwiftData

/// 报销主体：多主体报销场景下的「购方抬头」清单。
///
/// 派生归属模型：发票**不存储**与主体的关系 —— 归属由
/// `EntityTitleMatcher` 按「票面 buyerCode ↔ 主体 taxCode」实时匹配得出。
/// 因此：
/// - 建档即刻生效，无需回填任何发票；
/// - 在发票详情里手改税号，归属实时跟随；
/// - 删除主体无级联影响，其发票自然回到「待建档」队列。
///
/// taxCode 可为空：无税号的主体（个人）不参与自动匹配，仅供人工参照。
@Model
final class ReimburseEntity {
    @Attribute(.unique) var id: UUID
    var name: String            // 显示名，可与票面名称不同
    var taxCode: String?        // 统一社会信用代码；个人主体为空
    var createdAt: Date

    init(name: String, taxCode: String? = nil, createdAt: Date = .now) {
        self.id = UUID()
        self.name = name
        self.taxCode = taxCode
        self.createdAt = createdAt
    }
}

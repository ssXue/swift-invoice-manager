import Foundation
import SwiftData

/// 发票：OCR 识别结果 + PDF 原件引用。
/// 字段与现有 invoice2data 输出逐一对齐：
/// invoice_number / date / amount / buyer_name / seller_name / item_name / buyer_code。
@Model
final class Invoice {
    @Attribute(.unique) var id: UUID
    var invoiceNumber: String?
    var invoiceDate: Date?
    var amount: Double?
    var buyerName: String?
    var sellerName: String?
    var itemName: String?
    var buyerCode: String?
    var originalFileName: String
    var storedFileName: String   // 仅存文件名，PDF 在 Application Support 下
    var createdAt: Date

    var group: ReimburseGroup?

    init(originalFileName: String,
         storedFileName: String,
         createdAt: Date = .now) {
        self.id = UUID()
        self.originalFileName = originalFileName
        self.storedFileName = storedFileName
        self.createdAt = createdAt
    }

    /// 原子批量归属的模型层守卫：整批先校验，再统一修改。
    /// 直接导出模型下的口径：
    /// - 已报销记录为终态，任何移动都不允许；
    /// - 已进「已导出」记录的票**内容锁定**——唯一出路是删除整条记录
    ///   （此时 target == nil 解除归属），禁止记录间转移或移出个别票，
    ///   防止记录与已导出的报销包内容不一致。
    /// - 不再有状态回退：记录生而「已导出」，不产生「未导出」态。
    @discardableResult
    static func reassign(_ invoices: [Invoice], to target: ReimburseGroup?) -> Bool {
        guard !invoices.isEmpty,
              target?.status != .reimbursed,
              invoices.allSatisfy({ $0.group?.status != .reimbursed }),
              // 已进记录的票只允许解除归属（target == nil，删除记录路径）。
              target == nil || invoices.allSatisfy({ $0.group == nil })
        else {
            return false
        }

        var changed = false
        for invoice in invoices where invoice.group?.id != target?.id {
            invoice.group = target
            changed = true
        }
        return changed
    }
}

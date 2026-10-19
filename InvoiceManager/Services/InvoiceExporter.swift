import Foundation
import SwiftData

/// 发票导出：把分组内的发票转成 Excel 详单行。
enum InvoiceExporter {

    /// 详单列（顺序即 Excel 列顺序）。
    static let columns = [
        "序号", "发票号码", "开票日期", "金额(元)",
        "购买方", "销售方", "商品分类", "统一社会信用代码", "原文件名"
    ]

    /// 把分组内发票（按创建时间升序）转成 xlsx 数据行。
    static func rows(of group: ReimburseGroup) -> [XlsxWriter.Row] {
        let invoices = group.invoices.sorted { $0.createdAt < $1.createdAt }
        return invoices.enumerated().map { idx, inv in
            XlsxWriter.Row(cells: [
                String(idx + 1),
                inv.invoiceNumber ?? "",
                inv.invoiceDate.map { Self.dateFmt.string(from: $0) } ?? "",
                inv.amount.map { String(format: "%.2f", $0) } ?? "",
                inv.buyerName ?? "",
                inv.sellerName ?? "",
                inv.itemName ?? "",
                inv.buyerCode ?? "",
                inv.originalFileName
            ])
        }
    }

    /// 建议的默认文件名。
    static func suggestedFilename(_ group: ReimburseGroup) -> String {
        let d = fileDateFmt.string(from: Date())
        let safe = group.title.replacingOccurrences(of: "/", with: "-")
        // 文件名带总金额，方便一眼看出本批次金额。
        let amount = String(format: "%.2f", group.totalAmount)
        return "\(safe)_\(amount)元_\(d).xlsx"
    }

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let fileDateFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyyMMdd"
        return f
    }()
}

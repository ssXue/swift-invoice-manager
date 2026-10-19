import Foundation

/// 一条用于聚合的发票数据（与 SwiftData 模型解耦，便于纯逻辑单测）。
public struct AnalyticsInvoice: Equatable {
    public let amount: Double?
    public let sellerName: String?
    public let itemName: String?
    public let invoiceDate: Date?
    public let groupTitle: String?

    public init(amount: Double?, sellerName: String?, itemName: String?,
                invoiceDate: Date?, groupTitle: String?) {
        self.amount = amount
        self.sellerName = sellerName
        self.itemName = itemName
        self.invoiceDate = invoiceDate
        self.groupTitle = groupTitle
    }
}

/// 饼图的一个扇区。
public struct ChartSlice: Identifiable, Equatable {
    public let id = UUID()
    public let label: String
    public let value: Double
    /// 占比 0~1。
    public var fraction: Double { total > 0 ? value / total : 0 }
    public let total: Double

    public init(label: String, value: Double, total: Double) {
        self.label = label
        self.value = value
        self.total = total
    }
}

/// 发票数据聚合：把一批发票按各维度汇总成饼图数据。
/// 纯逻辑、无 UI/SwiftData 依赖，便于单测。
public enum InvoiceAnalytics {

    /// 通用聚合：按 key 函数分组求和，降序排列，超过 topN 的合并为「其他」。
    public static func aggregate(_ invoices: [AnalyticsInvoice],
                                 by key: (AnalyticsInvoice) -> String?,
                                 topN: Int = 5) -> [ChartSlice] {
        var buckets: [String: Double] = [:]
        for inv in invoices {
            guard let amount = inv.amount, amount > 0 else { continue }
            let k = key(inv)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let label = k.isEmpty ? "未分类" : k
            buckets[label, default: 0] += amount
        }
        let total = buckets.values.reduce(0, +)
        let sorted = buckets.sorted { $0.value > $1.value }
        var result: [ChartSlice] = []
        if sorted.count > topN {
            result = sorted.prefix(topN).map { ChartSlice(label: $0.key, value: $0.value, total: total) }
            let other = sorted.dropFirst(topN).reduce(0) { $0 + $1.value }
            if other > 0 { result.append(ChartSlice(label: "其他", value: other, total: total)) }
        } else {
            result = sorted.map { ChartSlice(label: $0.key, value: $0.value, total: total) }
        }
        return result
    }

    public static func bySeller(_ invoices: [AnalyticsInvoice]) -> [ChartSlice] {
        aggregate(invoices, by: { $0.sellerName }, topN: 5)
    }

    public static func byItem(_ invoices: [AnalyticsInvoice]) -> [ChartSlice] {
        aggregate(invoices, by: { $0.itemName }, topN: 5)
    }

    public static func byMonth(_ invoices: [AnalyticsInvoice]) -> [ChartSlice] {
        aggregate(invoices, by: { monthLabel($0.invoiceDate) }, topN: 12)
    }

    public static func byGroup(_ invoices: [AnalyticsInvoice]) -> [ChartSlice] {
        aggregate(invoices, by: { $0.groupTitle }, topN: 8)
    }

    /// 总金额。
    public static func totalAmount(_ invoices: [AnalyticsInvoice]) -> Double {
        invoices.compactMap { $0.amount }.filter { $0 > 0 }.reduce(0, +)
    }

    /// 格式化“2026年3月”这样的月份标签。
    private static func monthLabel(_ date: Date?) -> String? {
        guard let date else { return nil }
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month], from: date)
        guard let y = comps.year, let m = comps.month else { return nil }
        return "\(y)年\(m)月"
    }
}

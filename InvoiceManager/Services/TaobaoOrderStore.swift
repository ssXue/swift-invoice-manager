import Foundation

/// 淘宝订单导入的持久化：JSON 文件，**不进 SwiftData**。
///
/// 订单表是可随时重新导入的派生数据，不值得为它动 schema
/// （参见 InvoiceSchema 关于 8-7 数据丢失事故的说明）；对账结果更不入库，
/// 每次由 TaobaoMatcher 现算。
enum TaobaoOrderStore {

    struct Snapshot: Codable, Equatable {
        /// 导入的源文件名（展示用）。
        var sourceFileName: String
        var importedAt: Date
        var orders: [TaobaoOrder]
        /// 订单号 → 人工修正后的实付金额（退费未体现在导出表时）。
        /// 对账、统计、缺票清单一律用 effectiveOrders 的修正后金额。
        var amountOverrides: [String: Double]

        init(sourceFileName: String, importedAt: Date, orders: [TaobaoOrder],
             amountOverrides: [String: Double] = [:]) {
            self.sourceFileName = sourceFileName
            self.importedAt = importedAt
            self.orders = orders
            self.amountOverrides = amountOverrides
        }

        private enum CodingKeys: String, CodingKey {
            case sourceFileName, importedAt, orders, amountOverrides
        }

        /// 旧版 JSON 没有 amountOverrides 键——必须容忍缺失，
        /// 否则升级后整个订单表“消失”（丢库红线）。
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            sourceFileName = try c.decode(String.self, forKey: .sourceFileName)
            importedAt = try c.decode(Date.self, forKey: .importedAt)
            orders = try c.decode([TaobaoOrder].self, forKey: .orders)
            amountOverrides =
                try c.decodeIfPresent([String: Double].self, forKey: .amountOverrides) ?? [:]
        }

        /// 应用金额修正后的订单（原 orders 不动，修正随时可清除）。
        /// 修成 0/小于 1 元的订单会自然走低值放行口径。
        var effectiveOrders: [TaobaoOrder] {
            guard !amountOverrides.isEmpty else { return orders }
            return orders.map { o in
                guard let v = amountOverrides[o.orderID] else { return o }
                var copy = o
                copy.paidAmount = v
                return copy
            }
        }
    }

    static var fileURL: URL {
        InvoiceStore.dataDirectory.appendingPathComponent("taobao-orders.json")
    }

    /// 读取。未导入过或文件损坏返回 nil——对账页显示空态，坏文件不拖垮页面。
    static func load() -> Snapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? decoder.decode(Snapshot.self, from: data)
    }

    static func save(_ snapshot: Snapshot) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        try data.write(to: fileURL, options: .atomic)
    }

    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

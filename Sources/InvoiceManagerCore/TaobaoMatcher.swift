import Foundation

// MARK: - 对账类型

/// 对账输入侧的发票快照（纯值类型）。App 层由 SwiftData 的 Invoice 转换而来，
/// 测试里直接构造。对账是随时可重算的派生计算，不落 SwiftData。
struct TaobaoInvoiceRef: Codable, Hashable, Identifiable {
    let id: UUID
    var number: String?
    var date: Date?
    var amount: Double?
    var sellerName: String?
    var itemName: String?

    init(id: UUID = UUID(),
         number: String? = nil,
         date: Date? = nil,
         amount: Double? = nil,
         sellerName: String? = nil,
         itemName: String? = nil) {
        self.id = id
        self.number = number
        self.date = date
        self.amount = amount
        self.sellerName = sellerName
        self.itemName = itemName
    }
}

/// 匹配方式。
enum TaobaoMatchKind: String, Codable {
    /// 单笔订单 ↔ 一张发票（金额精确相等）。
    case single
    /// 同店铺多笔订单合开一张发票。
    case combined
}

/// 单笔订单的对账结果。
struct TaobaoOrderMatch: Codable, Hashable {
    let orderID: String
    /// 匹配到的发票 id；nil = 未到位。
    var invoiceID: UUID?
    var kind: TaobaoMatchKind?
    /// 实付低于 lowValueThreshold 的缺票订单：已放行，不计入缺票口径。
    var lowValue = false

    var matched: Bool { invoiceID != nil }
}

/// 对账结果。
struct TaobaoReconcileResult: Equatable {
    /// 订单号 → 匹配结果（键覆盖输入的每一笔订单）。
    let matchesByOrderID: [String: TaobaoOrderMatch]
    /// 未匹配到任何订单的发票（含缺少金额、无法参与匹配的）。
    let unmatchedInvoices: [TaobaoInvoiceRef]
    /// 缺票（未到位且未放行）订单的实付金额合计。
    let missingPaidTotal: Double

    var matchedOrderCount: Int { matchesByOrderID.values.filter(\.matched).count }
    /// 缺票 = 未到位且非低值放行。
    var missingOrderCount: Int {
        matchesByOrderID.values.filter { !$0.matched && !$0.lowValue }.count
    }
}

// MARK: - 匹配器

/// 淘宝订单 × 发票 对账。
///
/// 业务口径（与使用方对齐）：
/// 1. **金额优先**：发票价税合计与订单实付精确相等（±一分容差）才可能匹配，
///    另尝试“实付−运费”变体（有的发票不含运费）。
/// 2. **日期只做单向约束**：开票日期不得早于下单日期，不设上界——
///    电子发票可能任意晚开（报销前集中补开是常态），不能假设开票时效。
/// 3. **店名次之**：发票销售方是公司全称，与店铺昵称无硬关联，只用于
///    （a）同金额多候选时消歧（b）合开匹配时把发票圈到店铺。
/// 4. **合开**（多笔订单开一张发票）只在同一店铺内做金额子集和，绝不跨店铺拼凑。
///
/// 两阶段执行：
/// - 阶段一：全局单笔金额匹配，一对一贪心（按 店名/商品 相似度降序消费候选对）；
/// - 阶段二：对剩余发票，按“与销售方名称相似度”从高到低尝试各店铺的订单子集和。
///
/// 全程确定性：无随机、无时钟依赖，同样的输入永远得到同样的输出。
enum TaobaoMatcher {

    /// 店铺名 ↔ 销售方名称 相似度达到该值，视为“名称强关联”。
    /// 关联上的店铺允许单笔兜底与优先合开；未关联的只做 ≥2 笔的合开。
    static let nameLinkThreshold = 0.5

    /// 实付金额严格低于该值的缺票订单标记为「低值」放行——金额太小不值得追票，
    /// 不计入缺票统计、不进缺票清单。实付未识别（nil）不放行。
    static let lowValueThreshold = 1.0

    /// 对账入口。
    static func reconcile(orders: [TaobaoOrder],
                          invoices: [TaobaoInvoiceRef],
                          tolerance: Double = 0.005) -> TaobaoReconcileResult {
        // —— 预处理：无金额的订单/发票无法作为金额锚点，不参与匹配 ——
        let usableOrders = orders.enumerated().compactMap { pair -> OrderNode? in
            guard let paid = pair.element.paidAmount, paid > 0 else { return nil }
            var variants: [Double] = []
            func add(_ v: Double) {
                let cents = (v * 100).rounded() / 100
                if cents > 0, !variants.contains(cents) { variants.append(cents) }
            }
            add(paid)
            if pair.element.freight > 0 { add(paid - pair.element.freight) }
            return OrderNode(index: pair.offset, order: pair.element, variants: variants)
        }
        let usableInvoices = invoices.filter { ($0.amount ?? 0) > 0 }

        var assignment: [Int: (invoice: TaobaoInvoiceRef, kind: TaobaoMatchKind)] = [:]
        var consumedIDs = Set<UUID>()

        // —— 阶段一：单笔金额匹配（金额优先，全局一对一）——
        struct Pair {
            let order: OrderNode
            let invoice: TaobaoInvoiceRef
            let score: Double
        }
        var pairs: [Pair] = []
        for o in usableOrders {
            for inv in usableInvoices {
                guard let amt = inv.amount,
                      o.variants.contains(where: { abs($0 - amt) <= tolerance }),
                      dateOK(o.order, inv) else { continue }
                pairs.append(Pair(order: o, invoice: inv,
                                  score: matchScore(o.order, inv)))
            }
        }
        pairs.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            let an = a.invoice.number ?? "", bn = b.invoice.number ?? ""
            if an != bn { return an < bn }
            return a.order.order.orderID < b.order.order.orderID
        }
        for pair in pairs
        where assignment[pair.order.index] == nil && !consumedIDs.contains(pair.invoice.id) {
            assignment[pair.order.index] = (pair.invoice, .single)
            consumedIDs.insert(pair.invoice.id)
        }

        // —— 阶段二：合开（店名次之）——
        var pool = usableOrders.filter { assignment[$0.index] == nil }
        let remaining = usableInvoices
            .filter { !consumedIDs.contains($0.id) }
            .sorted { a, b in
                let an = a.number ?? "", bn = b.number ?? ""
                if an != bn { return an < bn }
                return a.id.uuidString < b.id.uuidString
            }
        for inv in remaining {
            guard let target = inv.amount else { continue }
            // 店铺按与该发票销售方的名称相似度降序，再按店铺名升序（确定性）
            let shops = Dictionary(grouping: pool, by: { $0.order.shopName })
                .sorted { a, b in
                    let sa = shopSellerScore(a.key, inv.sellerName)
                    let sb = shopSellerScore(b.key, inv.sellerName)
                    if sa != sb { return sa > sb }
                    return a.key < b.key
                }
            for (shop, group) in shops {
                let linked = shopSellerScore(shop, inv.sellerName) >= nameLinkThreshold
                let minCount = linked ? 1 : 2
                guard group.count >= minCount else { continue }
                let sorted = group.sorted { (a: OrderNode, b: OrderNode) -> Bool in
                    let ap = a.order.paidAmount ?? 0, bp = b.order.paidAmount ?? 0
                    if ap != bp { return ap > bp }
                    return a.order.orderID < b.order.orderID
                }
                guard let subset = findSubset(in: sorted, target: target,
                                              tolerance: tolerance,
                                              minCount: minCount, invoice: inv) else {
                    continue
                }
                let kind: TaobaoMatchKind = subset.count >= 2 ? .combined : .single
                for node in subset {
                    assignment[node.index] = (inv, kind)
                    pool.removeAll { $0.index == node.index }
                }
                consumedIDs.insert(inv.id)
                break
            }
        }

        // —— 汇总 ——
        var matches: [String: TaobaoOrderMatch] = [:]
        var missingTotal = 0.0
        for (i, order) in orders.enumerated() {
            if let hit = assignment[i] {
                matches[order.orderID] = TaobaoOrderMatch(orderID: order.orderID,
                                                          invoiceID: hit.invoice.id,
                                                          kind: hit.kind)
            } else {
                // 低值放行：实付明确低于阈值才算，nil ≠ 0，不放行。
                let low = order.paidAmount.map { $0 < Self.lowValueThreshold } ?? false
                matches[order.orderID] = TaobaoOrderMatch(orderID: order.orderID,
                                                          invoiceID: nil, kind: nil,
                                                          lowValue: low)
                if !low { missingTotal += order.paidAmount ?? 0 }
            }
        }
        let unmatched = invoices.filter { !consumedIDs.contains($0.id) }
        return TaobaoReconcileResult(matchesByOrderID: matches,
                                      unmatchedInvoices: unmatched,
                                      missingPaidTotal: missingTotal)
    }

    // MARK: - 阶段二的子集和搜索

    /// 在同一店铺的订单里找子集：实付（或实付−运费）之和 == target（±tolerance），
    /// 每笔都要求开票日期不早于下单日。
    /// DFS 按实付降序、命中即返回；组超过 14 笔放弃（防组合爆炸，
    /// 真实报销单中单店铺未匹配订单极少超过个位数）。
    private static func findSubset(in nodes: [OrderNode],
                                   target: Double,
                                   tolerance: Double,
                                   minCount: Int,
                                   invoice: TaobaoInvoiceRef) -> [OrderNode]? {
        let candidates = nodes.filter { dateOK($0.order, invoice) }
        guard candidates.count >= minCount, candidates.count <= 14 else { return nil }

        // 后缀最大和：剪枝“剩余全加也够不到 target”的分支
        var suffixMax = [Double](repeating: 0, count: candidates.count + 1)
        for i in stride(from: candidates.count - 1, through: 0, by: -1) {
            suffixMax[i] = suffixMax[i + 1] + (candidates[i].variants.max() ?? 0)
        }

        var chosen: [OrderNode] = []
        func dfs(_ i: Int, _ sum: Double) -> [OrderNode]? {
            if chosen.count >= minCount, abs(sum - target) <= tolerance {
                return chosen
            }
            guard i < candidates.count, sum + suffixMax[i] >= target - tolerance else {
                return nil
            }
            let node = candidates[i]
            for v in node.variants {
                guard sum + v <= target + tolerance else { continue }
                chosen.append(node)
                if let hit = dfs(i + 1, sum + v) { return hit }
                chosen.removeLast()
            }
            return dfs(i + 1, sum)
        }
        return dfs(0, 0)
    }

    // MARK: - 软信号打分

    /// 阶段一的候选对得分：店名相似度为主，商品分类相似度为辅。
    private static func matchScore(_ order: TaobaoOrder,
                                   _ invoice: TaobaoInvoiceRef) -> Double {
        0.65 * shopSellerScore(order.shopName, invoice.sellerName)
            + 0.35 * itemScore(order: order, invoice: invoice)
    }

    /// 店铺名 ↔ 发票销售方（公司全称）的相似度（0…1）。
    /// 取店铺名去店招后缀后的品牌词，看它在销售方名称里出现的比例：
    /// 完整命中得 1（“星河旗舰店”→“深圳星河电子有限公司”），
    /// 否则按最长公共子串占品牌词长度的比例（“高温电线电缆工厂店”这类长品牌词
    /// 可能被公司名部分包含）。
    static func shopSellerScore(_ shopName: String?, _ sellerName: String?) -> Double {
        guard let shop = shopName?.trimmingCharacters(in: .whitespacesAndNewlines), !shop.isEmpty,
              let seller = sellerName?.trimmingCharacters(in: .whitespacesAndNewlines), !seller.isEmpty else {
            return 0
        }
        let tokens = brandTokens(from: shop)
        guard !tokens.isEmpty else { return 0 }
        let sellerLower = seller.lowercased()
        var best = 0.0
        for token in tokens {
            let t = token.lowercased()
            if sellerLower.contains(t) { return 1.0 }
            let ratio = Double(longestCommonSubstring(t, sellerLower).count) / Double(t.count)
            best = max(best, min(ratio, 1.0))
        }
        return best
    }

    /// 发票商品分类 ↔ 订单商品文本的相似度（0…1，字符二元组 Dice 系数）。
    /// 发票 itemName 只是分类（如“信息技术服务”），信号很弱，仅用于辅助消歧。
    static func itemScore(order: TaobaoOrder, invoice: TaobaoInvoiceRef) -> Double {
        guard let item = invoice.itemName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !item.isEmpty else { return 0 }
        let text = order.items.map { "\($0.name) \($0.model)" }
            .joined(separator: " ")
            .lowercased()
        guard !text.isEmpty else { return 0 }
        let a = bigrams(item.lowercased())
        let b = bigrams(text)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let common = a.intersection(b).count
        return Double(2 * common) / Double(a.count + b.count)
    }

    // MARK: - 名称工具

    /// 常见店招后缀，从店铺名词尾反复剥掉，剩下品牌词。
    private static let shopSuffixes = [
        "旗舰店", "专卖店", "专营店", "官方店", "直营店", "企业店", "工厂店",
        "折扣店", "品牌店", "自营店", "一站式供应商", "供应商", "经销商", "专销",
        "在线商店", "商城", "商店", "官方", "店"
    ]

    /// 店铺名 → 品牌词列表：按空白/标点分词，去店招后缀，保留 ≥2 字符、按序去重。
    /// 例：“欧欧电气 专业级一站式供应商”→[“欧欧电气”, “专业级一站式”]。
    static func brandTokens(from shopName: String) -> [String] {
        let separators = CharacterSet(charactersIn: " \t　/、，,；;·-—()（）")
        var tokens: [String] = []
        for part in shopName.lowercased().components(separatedBy: separators) {
            let stripped = stripShopSuffixes(part)
            if stripped.count >= 2, !tokens.contains(stripped) {
                tokens.append(stripped)
            }
        }
        return tokens
    }

    private static func stripShopSuffixes(_ s: String) -> String {
        var s = s
        var changed = true
        while changed {
            changed = false
            for suffix in shopSuffixes where s.hasSuffix(suffix) && s.count > suffix.count {
                s.removeLast(suffix.count)
                changed = true
                break
            }
        }
        return s
    }

    /// 最长公共子串（两串都很短，DP 即可）。
    private static func longestCommonSubstring(_ a: String, _ b: String) -> String {
        let ac = Array(a), bc = Array(b)
        guard !ac.isEmpty, !bc.isEmpty else { return "" }
        var bestLen = 0, bestEnd = 0
        var prev = [Int](repeating: 0, count: bc.count + 1)
        for i in 1...ac.count {
            var cur = [Int](repeating: 0, count: bc.count + 1)
            for j in 1...bc.count where ac[i - 1] == bc[j - 1] {
                cur[j] = prev[j - 1] + 1
                if cur[j] > bestLen {
                    bestLen = cur[j]
                    bestEnd = i
                }
            }
            prev = cur
        }
        return String(ac[(bestEnd - bestLen)..<bestEnd])
    }

    private static func bigrams(_ s: String) -> Set<String> {
        let chars = Array(s)
        guard chars.count >= 2 else { return chars.isEmpty ? [] : [String(chars)] }
        return Set((0..<(chars.count - 1)).map { String(chars[$0...$0 + 1]) })
    }

    // MARK: - 日期

    /// 东八区公历，保证跨机器结果一致（订单/发票日期均按该时区解析）。
    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }()

    /// 单向日期约束：开票日期（按日）不早于下单日期（按日）。
    /// 任一侧缺日期时无法校验，放行（金额仍是最硬的约束）。
    static func dateOK(_ order: TaobaoOrder, _ invoice: TaobaoInvoiceRef) -> Bool {
        guard let orderDate = order.date, let invoiceDate = invoice.date else { return true }
        return calendar.startOfDay(for: invoiceDate) >= calendar.startOfDay(for: orderDate)
    }

    // MARK: - 内部

    private struct OrderNode {
        let index: Int          // 在输入 orders 里的下标
        let order: TaobaoOrder
        let variants: [Double]  // 可匹配金额：实付、实付−运费（去重、取整到分）
    }
}

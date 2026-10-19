import Foundation

/// 解析结果：与现有 invoice2data 输出字段对齐。
struct ParsedInvoice: Equatable {
    var invoiceNumber: String?
    var date: Date?
    var amount: Double?
    var buyerName: String?
    var sellerName: String?
    var itemName: String?
    var buyerCode: String?
    /// 命中的发票类型（issuer），便于调试/展示。
    var issuer: String?
    /// 全文只有一个统一社会信用代码时放在这里。个人票的这个码属于销方，
    /// 不写入 buyerCode；重识别用它把已经误记到购方的税号清掉。
    var soleSellerCode: String?

    var isMeaningful: Bool {
        invoiceNumber != nil || amount != nil
    }
}

/// 模板匹配 + 正则解析。
///
/// 注意：PDFKit 提取出的文本布局与 Python pdfplumber 不同（值常被换行
/// 到下一行、买卖方分处“名称:”标签的两次出现），因此这里的正则是针对
/// PDFKit 文本布局重新设计的，而非照搬 YAML 模板。设计依据见测试样本。
enum TemplateMatcher {

    /// 在文本中匹配模板并解析；返回第一个有效结果。
    static func match(text: String) -> ParsedInvoice {
        // 铁路客票特化
        if isTrain(text) {
            let parsed = parseTrain(text: text)
            if parsed.isMeaningful { return parsed }
        }
        // 增值税普票
        if isVatGeneral(text) {
            let parsed = parseVatGeneral(text: text)
            if parsed.isMeaningful { return parsed }
        }
        return ParsedInvoice()
    }

    // MARK: - 模板判别

    private static func isTrain(_ text: String) -> Bool {
        // 只认客票标题。销方叫「中国铁路××有限公司」的增值税发票不是客票。
        text.localizedContains("铁路电子客票")
    }

    private static func isVatGeneral(_ text: String) -> Bool {
        text.localizedContains("电子发票")
    }

    // MARK: - 增值税普通发票

    private static func parseVatGeneral(text: String) -> ParsedInvoice {
        var r = ParsedInvoice()
        r.issuer = "中国增值税普通发票"

        r.invoiceNumber = clean(firstMatch(in: text,
            pattern: "发票号码[：:]?[\\s\\S]{0,20}?(\\d{18,26})"))
        r.date = parseDate(firstMatch(in: text,
            pattern: "开票日期[：:]?[\\s\\S]{0,30}?(\\d{4}年\\d{1,2}月\\d{1,2}日)"))
        r.amount = firstMatch(in: text,
            pattern: "价税合计[\\s\\S]{0,40}?[¥￥](\\d+\\.?\\d*)").flatMap { Double($0) }
        r.itemName = clean(firstMatch(in: text, pattern: "\\*([^\\*\\n]{1,40}?)\\*"))

        // 购销方税号：数电票文本流里标签与值经常错位，标签锚定不可靠。
        // 对公票有两个统一社会信用代码，阅读顺序上购方在前，取第一个。
        // 个人票购方税号留空，全文只剩销方一个码、一个公司名，不能记到购方。
        let codes = uniqueUSCCs(in: text)
        let companies = companyNames(in: text)
        if codes.count >= 2 {
            r.buyerCode = codes[0]
            assignCompanyParties(companies, to: &r)
        } else if codes.count == 1, companies.count <= 1 {
            r.soleSellerCode = codes[0]
            r.sellerName = clean(companies.first)
        } else {
            if codes.count == 1 { r.buyerCode = codes[0] }
            assignCompanyParties(companies, to: &r)
        }

        return r
    }

    /// 两个及以上机构名：第 1 个是买方、第 2 个是卖方（数电票购方块在前）。
    private static func assignCompanyParties(_ companies: [String], to result: inout ParsedInvoice) {
        if companies.count >= 1 { result.buyerName = clean(companies[0]) }
        if companies.count >= 2 { result.sellerName = clean(companies[1]) }
    }

    // MARK: - 中国铁路电子客票

    private static func parseTrain(text: String) -> ParsedInvoice {
        var r = ParsedInvoice()
        r.issuer = "中国铁路电子客票"

        r.invoiceNumber = clean(firstMatch(in: text,
            pattern: "发票号码[：:]?[\\s\\S]{0,20}?(\\d{18,26})"))
        r.date = parseDate(firstMatch(in: text,
            pattern: "开票日期[：:]?[\\s\\S]{0,30}?(\\d{4}年\\d{1,2}月\\d{1,2}日)"))
        r.amount = firstMatch(in: text,
            pattern: "票价[：:]?[\\s\\S]{0,5}?[¥￥](\\d+\\.?\\d*)").flatMap { Double($0) }
        r.buyerName = clean(firstMatch(in: text,
            pattern: "购买方名称[：:]?\\s*(.+?)(?:\n|\\s+购|\\s+统一)"))
        r.buyerCode = firstMatch(in: text,
            pattern: "统一社会信用代码[：:]?\\s*([A-Z0-9]{6,})")

        return r
    }

    // MARK: - 公司名提取

    /// 在全文按文档顺序匹配所有公司/机构名，去重保序。
    /// 名称以法定后缀结尾。重叠时取更长的那段，避免「集团有限公司」停在「集团」、
    /// 「有限公司北京分公司」丢掉分公司。工厂（厂）是注释里已有、正则原先漏掉的后缀。
    private static let companyMatchers: [NSRegularExpression] = {
        let body = "[\\u4e00-\\u9fa5A-Za-z0-9（）()·、/\\-]{2,40}?"
        let branch = "(?:[\\u4e00-\\u9fa5A-Za-z0-9]{1,12}分公司)?"
        let suffixes = [
            "个体工商户", "有限责任公司", "股份有限公司", "有限公司",
            "研究院", "研究所", "合作社", "事务所",
            "大学", "学院", "中心", "集团", "商行", "商店", "厂"
        ]
        return suffixes.compactMap { suffix in
            let pattern = body + NSRegularExpression.escapedPattern(for: suffix) + branch
            return try? NSRegularExpression(pattern: pattern)
        }
    }()

    private static func companyNames(in text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        var found: [(range: NSRange, value: String)] = []
        for regex in companyMatchers {
            for match in regex.matches(in: text, options: [], range: range) {
                guard let span = Range(match.range, in: text) else { continue }
                found.append((match.range, String(text[span])))
            }
        }
        found.sort { lhs, rhs in
            if lhs.range.length != rhs.range.length { return lhs.range.length > rhs.range.length }
            return lhs.range.location < rhs.range.location
        }
        var accepted: [(range: NSRange, value: String)] = []
        for candidate in found {
            if accepted.contains(where: { rangesOverlap($0.range, candidate.range) }) { continue }
            accepted.append(candidate)
        }
        accepted.sort { $0.range.location < $1.range.location }
        var seen = Set<String>()
        var uniq: [String] = []
        for item in accepted where seen.insert(item.value).inserted {
            uniq.append(item.value)
        }
        return uniq
    }

    private static func rangesOverlap(_ lhs: NSRange, _ rhs: NSRange) -> Bool {
        let lhsEnd = lhs.location + lhs.length
        let rhsEnd = rhs.location + rhs.length
        return lhs.location < rhsEnd && rhs.location < lhsEnd
    }

    // MARK: - 正则工具

    /// 全文里按出现顺序去重后的统一社会信用代码。
    /// - 字符集排除 I/O/Z/S/V（USCC 编码不使用）；
    /// - 前后断言防止从更长的数字串（20 位发票号码、密码区）中截取；
    /// - 纯数字串也可能匹配（存在纯数字 USCC），依赖密码区在文本层被
    ///   打碎成短片段这一事实（实测样本皆如此）。
    private static func uniqueUSCCs(in text: String) -> [String] {
        var seen = Set<String>()
        var codes: [String] = []
        for code in allMatches(
            in: text,
            pattern: "(?<![0-9A-Z])([0-9A-HJ-NPQRTUWXY]{18})(?![0-9A-Z])"
        ) where seen.insert(code).inserted {
            codes.append(code)
        }
        return codes
    }

    private static func firstMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern,
                                                    options: [.dotMatchesLineSeparators]) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let m = regex.firstMatch(in: text, options: [], range: range),
              m.numberOfRanges >= 2,
              let g = Range(m.range(at: 1), in: text) else {
            return nil
        }
        return String(text[g])
    }

    private static func allMatches(in text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern,
                                                    options: [.dotMatchesLineSeparators]) else {
            return []
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { m -> String? in
            guard m.numberOfRanges >= 2,
                  let g = Range(m.range(at: 1), in: text) else { return nil }
            return String(text[g])
        }
    }

    private static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.timeZone = TimeZone(identifier: "Asia/Shanghai")
        df.dateFormat = "yyyy年M月d日"
        return df.date(from: raw)
    }

    private static func clean(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private extension String {
    /// 兼容全角/半角括号的“包含”判断。
    func localizedContains(_ other: String) -> Bool {
        if self.contains(other) { return true }
        let swapped = other
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: "(", with: "（")
            .replacingOccurrences(of: ")", with: "）")
        return swapped != other && self.contains(swapped)
    }
}

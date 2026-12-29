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
/// OFD 转出来的 PDF 另有三种偏差，匹配时都要容忍：字间距被抽成空格
/// （「电 子 发 票」）、「子」被字体映射成康熙部首「⼦」（U+2F26）、「¥」后带空格。
enum TemplateMatcher {

    /// 几何定位器：给出文本里某段的范围，返回它左边缘在页面上的横向位置（0 页左缘、1 页右缘）。
    /// 由 PDFKit 提供；纯文本调用不传。
    typealias Locator = (NSRange) -> Double?

    /// 在文本中匹配模板并解析；返回第一个有效结果。
    /// - locate：数电票购方栏在页左、销方栏在页右，用它按左右栏给购销方定序；
    ///   不传则按文本出现顺序。
    static func match(text rawText: String, locate: Locator? = nil) -> ParsedInvoice {
        let text = normalizingKangxiRadicals(rawText)
        // 铁路客票特化
        if isTrain(text) {
            let parsed = parseTrain(text: text)
            if parsed.isMeaningful { return parsed }
        }
        // 增值税普票
        if isVatGeneral(text) {
            let parsed = parseVatGeneral(text: text, locate: locate)
            if parsed.isMeaningful { return parsed }
        }
        return ParsedInvoice()
    }

    // MARK: - 模板判别

    private static func isTrain(_ text: String) -> Bool {
        // 只认客票标题。销方叫「中国铁路××有限公司」的增值税发票不是客票。
        containsLabel("铁路电子客票", in: text)
    }

    private static func isVatGeneral(_ text: String) -> Bool {
        containsLabel("电子发票", in: text)
    }

    /// 标签正则：字与字之间允许任意空白。
    /// 有些票的标题和标签带字间距，PDFKit 会把间距抽成空格（「电 子 发 票」）。
    private static func labelPattern(_ label: String) -> String {
        label.map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: "\\s*")
    }

    private static func containsLabel(_ label: String, in text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: labelPattern(label)) else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    /// 康熙部首（U+2F00–2FD5）换成对应的统一汉字。
    /// 部分字体损坏的 ToUnicode 表会把「子」映射成「⼦」（U+2F26），肉眼一样、比较不等。
    /// 只动这一段码位，不做全局 NFKC：那会把公司名里的全角括号改成半角。
    private static func normalizingKangxiRadicals(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if (0x2F00...0x2FD5).contains(scalar.value) {
                out += String(scalar).precomposedStringWithCompatibilityMapping.unicodeScalars
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }

    // MARK: - 增值税普通发票

    private static func parseVatGeneral(text: String, locate: Locator?) -> ParsedInvoice {
        var r = ParsedInvoice()
        r.issuer = "中国增值税普通发票"

        r.invoiceNumber = clean(firstMatch(in: text,
            pattern: labelPattern("发票号码") + "[：:]?[\\s\\S]{0,20}?(\\d{18,26})"))
        r.date = parseDate(firstMatch(in: text,
            pattern: labelPattern("开票日期") + "[：:]?[\\s\\S]{0,30}?(\\d{4}年\\d{1,2}月\\d{1,2}日)"))
        r.amount = firstMatch(in: text,
            pattern: labelPattern("价税合计") + "[\\s\\S]{0,40}?[¥￥]\\s*(\\d+\\.?\\d*)").flatMap { Double($0) }
        r.itemName = clean(firstMatch(in: text, pattern: "\\*([^\\*\\n]{1,40}?)\\*"))

        // 购销方税号：数电票文本流里标签与值经常错位，标签锚定不可靠。
        // 对公票有两个统一社会信用代码，购方栏在页左，校正左右顺序后取第一个。
        // 个人票购方税号留空，全文只剩销方一个码、一个公司名，不能记到购方。
        let codes = leftColumnFirst(uniqueUSCCs(in: text), locate: locate)
        let companies = leftColumnFirst(companyNames(in: text), locate: locate)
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

    /// 购方栏在页左、销方栏在页右。文本流乱序时销方会排在购方前面
    /// （实测见 OFD 转的票），前两个候选若第二个明显更靠左，就对调回来。
    /// 只看前两个：备注里的银行名也像公司名，按中线全量重排会把它挤到销方位。
    /// 没有定位器、定位不到或差距不明显时保持文本顺序。
    private static func leftColumnFirst(_ items: [(range: NSRange, value: String)],
                                        locate: Locator?) -> [String] {
        guard items.count >= 2, let locate,
              let first = locate(items[0].range), let second = locate(items[1].range),
              first - second > 0.25 else {
            return items.map(\.value)
        }
        return [items[1].value, items[0].value] + items.dropFirst(2).map(\.value)
    }

    // MARK: - 中国铁路电子客票

    private static func parseTrain(text: String) -> ParsedInvoice {
        var r = ParsedInvoice()
        r.issuer = "中国铁路电子客票"

        r.invoiceNumber = clean(firstMatch(in: text,
            pattern: labelPattern("发票号码") + "[：:]?[\\s\\S]{0,20}?(\\d{18,26})"))
        r.date = parseDate(firstMatch(in: text,
            pattern: labelPattern("开票日期") + "[：:]?[\\s\\S]{0,30}?(\\d{4}年\\d{1,2}月\\d{1,2}日)"))
        r.amount = firstMatch(in: text,
            pattern: labelPattern("票价") + "[：:]?[\\s\\S]{0,5}?[¥￥]\\s*(\\d+\\.?\\d*)").flatMap { Double($0) }
        r.buyerName = clean(firstMatch(in: text,
            pattern: labelPattern("购买方名称") + "[：:]?\\s*(.+?)(?:\n|\\s+购|\\s+统一)"))
        r.buyerCode = firstMatch(in: text,
            pattern: labelPattern("统一社会信用代码") + "[：:]?\\s*([A-Z0-9]{6,})")

        return r
    }

    // MARK: - 公司名提取

    /// 在全文按文档顺序匹配所有公司/机构名，去重保序，连同各自在文本里的范围。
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

    private static func companyNames(in text: String) -> [(range: NSRange, value: String)] {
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
        return accepted.filter { seen.insert($0.value).inserted }
    }

    private static func rangesOverlap(_ lhs: NSRange, _ rhs: NSRange) -> Bool {
        let lhsEnd = lhs.location + lhs.length
        let rhsEnd = rhs.location + rhs.length
        return lhs.location < rhsEnd && rhs.location < lhsEnd
    }

    // MARK: - 正则工具

    /// 全文里按出现顺序去重后的统一社会信用代码，连同各自在文本里的范围。
    /// - 字符集排除 I/O/Z/S/V（USCC 编码不使用）；
    /// - 前后断言防止从更长的数字串（20 位发票号码、密码区）中截取；
    /// - 纯数字串也可能匹配（存在纯数字 USCC），依赖密码区在文本层被
    ///   打碎成短片段这一事实（实测样本皆如此）。
    private static func uniqueUSCCs(in text: String) -> [(range: NSRange, value: String)] {
        guard let regex = try? NSRegularExpression(
            pattern: "(?<![0-9A-Z])([0-9A-HJ-NPQRTUWXY]{18})(?![0-9A-Z])") else { return [] }
        var seen = Set<String>()
        var codes: [(range: NSRange, value: String)] = []
        for m in regex.matches(in: text, options: [], range: NSRange(text.startIndex..., in: text)) {
            guard let g = Range(m.range(at: 1), in: text) else { continue }
            let code = String(text[g])
            if seen.insert(code).inserted { codes.append((m.range(at: 1), code)) }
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

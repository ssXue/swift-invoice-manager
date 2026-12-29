import XCTest
import PDFKit
import CoreText
@testable import InvoiceManagerCore

/// 用虚构的发票文本层片段验证字段抽取（不依赖任何真实 PDF 样本）。
/// 文本布局模拟 PDFKit 提取结果：标签与值可能换行、购销方分处不同位置。
final class FapiaoParserTests: XCTestCase {

    private func ymd(_ d: Date?) -> String? {
        guard let d else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return "\(c.year!)-\(c.month!)-\(c.day!)"
    }

    func testVatInvoice_BasicFields() {
        let text = """
        电子发票（普通发票）
        发票号码:26000000000000000001
        开票日期:2026年03月05日
        购买方信息
        名称:示例大学
        统一社会信用代码/纳税人识别号:12XXXXXXXXXXXXXX01
        销售方信息
        名称:样例科技有限公司
        统一社会信用代码/纳税人识别号:91XXXXXXXXXXXXXX02
        *信息技术服务*信息系统增值服务 1 98.00
        价税合计(大写) 玖拾捌圆整 (小写)¥98.00
        """
        let p = TemplateMatcher.match(text: text)
        XCTAssertEqual(p.invoiceNumber, "26000000000000000001")
        XCTAssertEqual(p.amount, 98.0)
        XCTAssertEqual(p.buyerName, "示例大学")
        XCTAssertEqual(p.sellerName, "样例科技有限公司")
        XCTAssertEqual(p.buyerCode, "12XXXXXXXXXXXXXX01")
        XCTAssertEqual(p.itemName, "信息技术服务")
        XCTAssertEqual(p.issuer, "中国增值税普通发票")
        XCTAssertEqual(ymd(p.date), "2026-3-5")
    }

    func testTrainTicket() {
        let text = """
        电子发票（铁路电子客票）
        发票号码:26000000000000000002
        开票日期:2026年01月31日
        甲站 G0001 乙站
        票价:￥338.00
        购买方名称:示例贸易有限公司 统一社会信用代码:91XXXXXXXXXXXXXX03
        买票请到12306 发货请到95306
        """
        let p = TemplateMatcher.match(text: text)
        XCTAssertEqual(p.invoiceNumber, "26000000000000000002")
        XCTAssertEqual(p.amount, 338.0)
        XCTAssertEqual(p.buyerName, "示例贸易有限公司")
        XCTAssertEqual(p.buyerCode, "91XXXXXXXXXXXXXX03")
        XCTAssertEqual(p.issuer, "中国铁路电子客票")
        XCTAssertEqual(ymd(p.date), "2026-1-31")
    }

    func testAmountWithDecimals() {
        let text = """
        电子发票
        发票号码:26000000000000000003
        名称:示例大学
        名称:样例商贸有限公司
        *医药*药品
        价税合计(小写) ¥26.90
        """
        let p = TemplateMatcher.match(text: text)
        XCTAssertEqual(p.amount, 26.9)
        XCTAssertEqual(p.itemName, "医药")
    }

    /// 数电票购方税号标签有序：购方税号出现在销方名称之后。
    func testBuyerCodeOrderedLayout() {
        let text = """
        电子发票（数电票）
        发票号码:26000000000000000004
        购买方名称:示例科技有限责任公司
        销售方名称:样例电子商务有限公司
        统一社会信用代码/纳税人识别号:91XXXXXXXXXXXXXX04
        价税合计 ¥242.37
        """
        let p = TemplateMatcher.match(text: text)
        XCTAssertEqual(p.buyerName, "示例科技有限责任公司")
        XCTAssertEqual(p.sellerName, "样例电子商务有限公司")
        XCTAssertEqual(p.buyerCode, "91XXXXXXXXXXXXXX04")
        XCTAssertEqual(p.amount, 242.37)
    }

    /// 乱序版式：税号标签后跟的是名称，税号值漂在两个「名称:」标签之后。
    func testBuyerCodeScrambledLayout() {
        let text = """
        电子发票（数电票）
        发票号码:26000000000000000005
        统一社会信用代码/纳税人识别号:
        示例科技有限责任公司
        名称:
        名称:
        91XXXXXXXXXXXXXX04
        样例电子商务有限公司
        """
        let p = TemplateMatcher.match(text: text)
        XCTAssertEqual(p.invoiceNumber, "26000000000000000005")
        XCTAssertEqual(p.buyerName, "示例科技有限责任公司")
        XCTAssertEqual(p.buyerCode, "91XXXXXXXXXXXXXX04")
    }

    /// 20 位发票号码不能被截出 18 位当作税号。
    func testInvoiceNumberNotMistakenForBuyerCode() {
        let text = """
        电子发票
        发票号码:26000000000000000006
        名称:示例大学
        名称:样例科技有限公司
        价税合计 ¥10.00
        """
        XCTAssertNil(TemplateMatcher.match(text: text).buyerCode)
    }

    func testUnrecognizedTextIsNotMeaningful() {
        XCTAssertFalse(TemplateMatcher.match(text: "无关内容").isMeaningful)
    }

    /// 个人票购方是姓名、没有税号。唯一的公司和税号都属于销方。
    func testPersonalBuyerDoesNotTakeSellerIdentity() {
        let text = """
        电子发票（普通发票）
        发票号码:26000000000000000022
        名称:张三
        名称:样例科技有限公司
        统一社会信用代码/纳税人识别号:91XXXXXXXXXXXXXX02
        价税合计 ¥10.00
        """
        let p = TemplateMatcher.match(text: text)
        XCTAssertNil(p.buyerName)
        XCTAssertNil(p.buyerCode)
        XCTAssertEqual(p.sellerName, "样例科技有限公司")
        XCTAssertEqual(p.soleSellerCode, "91XXXXXXXXXXXXXX02")
        XCTAssertEqual(p.amount, 10)
        XCTAssertEqual(p.issuer, "中国增值税普通发票")
    }

    /// 销方名称里的「中国铁路」不是铁路客票。
    func testChinaRailwayCompanyVatInvoiceIsNotTrainTicket() {
        let text = """
        电子发票（普通发票）
        发票号码:26000000000000000021
        名称:示例大学
        名称:中国铁路网络有限公司
        价税合计 ¥88.00
        """
        let p = TemplateMatcher.match(text: text)
        XCTAssertEqual(p.issuer, "中国增值税普通发票")
        XCTAssertEqual(p.invoiceNumber, "26000000000000000021")
        XCTAssertEqual(p.amount, 88)
        XCTAssertEqual(p.buyerName, "示例大学")
        XCTAssertEqual(p.sellerName, "中国铁路网络有限公司")
    }

    func testGroupLimitedCompanyKeepsFullName() {
        let text = """
        电子发票
        发票号码:26000000000000000031
        名称:示例大学
        名称:样例科技集团有限公司
        """
        let p = TemplateMatcher.match(text: text)
        XCTAssertEqual(p.buyerName, "示例大学")
        XCTAssertEqual(p.sellerName, "样例科技集团有限公司")
    }

    func testBranchCompanyNameKept() {
        let text = """
        电子发票
        发票号码:26000000000000000032
        名称:示例大学
        名称:样例科技有限公司北京分公司
        """
        let p = TemplateMatcher.match(text: text)
        XCTAssertEqual(p.buyerName, "示例大学")
        XCTAssertEqual(p.sellerName, "样例科技有限公司北京分公司")
    }

    func testFactorySellerName() {
        let text = """
        电子发票
        发票号码:26000000000000000033
        名称:示例大学
        名称:杭州液压件厂
        """
        let p = TemplateMatcher.match(text: text)
        XCTAssertEqual(p.buyerName, "示例大学")
        XCTAssertEqual(p.sellerName, "杭州液压件厂")
    }

    // MARK: - OFD 转 PDF 的文本层偏差

    /// 标题带字间距，PDFKit 把间距抽成空格；标签和值分处两行。
    func testSpacedTitleStillRecognized() {
        let text = """
        电子 发票（ 普 通 发 票 ） 发票号码：
        开票日期：
        26000000000000000041
        2026年12月28日
        名 称： 示例科技有限责任公司
        购
        买
        方
        信
        息 统一社会信用代码/纳税人识别号：
        91XXXXXXXXXXXXXX01
        名 称：
        样例电子商务有限公司
        销
        售
        方
        信
        息 统一社会信用代码/纳税人识别号：
        91XXXXXXXXXXXXXX02
        *信息技术服务*系统运维
        价税合计 （ 大写） 柒佰零肆圆整 ¥704.00
        """
        let p = TemplateMatcher.match(text: text)
        XCTAssertEqual(p.invoiceNumber, "26000000000000000041")
        XCTAssertEqual(p.amount, 704.0)
        XCTAssertEqual(p.buyerName, "示例科技有限责任公司")
        XCTAssertEqual(p.sellerName, "样例电子商务有限公司")
        XCTAssertEqual(p.buyerCode, "91XXXXXXXXXXXXXX01")
        XCTAssertEqual(p.itemName, "信息技术服务")
        XCTAssertEqual(p.issuer, "中国增值税普通发票")
        XCTAssertEqual(ymd(p.date), "2026-12-28")
    }

    /// 标签本身也被拆开（「发 票 号码」「开票 日期」），且「¥」后带空格。
    func testSpacedLabelsAndYenSignStillRecognized() {
        let text = """
        电子发票（普通发票）
        发 票 号码：26000000000000000042
        开票 日期：2026年09月11日
        价 税 合 计（小写） ¥ 108.00
        """
        let p = TemplateMatcher.match(text: text)
        XCTAssertEqual(p.invoiceNumber, "26000000000000000042")
        XCTAssertEqual(p.amount, 108.0)
        XCTAssertEqual(ymd(p.date), "2026-9-11")
    }

    /// 标题里的「子」被字体的 ToUnicode 表映射成康熙部首「⼦」（U+2F26）。
    func testKangxiRadicalTitleStillRecognized() {
        let text = """
        电\u{2F26}发票（普通发票）
        发票号码:26000000000000000043
        开票日期:2026年09月11日
        价税合计 ¥10.00
        """
        let p = TemplateMatcher.match(text: text)
        XCTAssertEqual(p.issuer, "中国增值税普通发票")
        XCTAssertEqual(p.invoiceNumber, "26000000000000000043")
        XCTAssertEqual(p.amount, 10.0)
    }

    /// 归一化只动康熙部首：公司名里的全角括号保持原样，不做全局 NFKC。
    func testFullWidthParensKeptInCompanyName() {
        let text = """
        电子发票（普通发票）
        发票号码:26000000000000000044
        名称:样例科技（苏州）有限公司
        价税合计 ¥10.00
        """
        let p = TemplateMatcher.match(text: text)
        XCTAssertEqual(p.amount, 10.0)
        XCTAssertEqual(p.buyerName, "样例科技（苏州）有限公司")
    }

    // MARK: - 购销方按左右栏定序

    /// 乱序版式的文本层：销方名和销方税号在文本流里都排在购方前面。
    private var scrambledText: String {
        """
        电子发票（普通发票）
        发票号码:26000000000000000051
        名称:样例电子商务有限公司
        名称:示例科技有限责任公司
        统一社会信用代码/纳税人识别号:91XXXXXXXXXXXXXX02
        统一社会信用代码/纳税人识别号:91XXXXXXXXXXXXXX01
        价税合计 ¥10.00
        """
    }

    /// 合成定位器：给几段文字各指定左边缘的横向位置（0 页左缘、1 页右缘），其余定位不到。
    private func locator(in text: String, _ positions: [String: Double]) -> TemplateMatcher.Locator {
        let ns = text as NSString
        return { range in positions[ns.substring(with: range)] }
    }

    /// 购方栏在页左、销方栏在页右，按位置把对调的购销方名和税号换回来。
    func testPartiesOrderedByPageColumn() {
        let p = TemplateMatcher.match(text: scrambledText, locate: locator(in: scrambledText, [
            "样例电子商务有限公司": 0.58, "示例科技有限责任公司": 0.10,
            "91XXXXXXXXXXXXXX02": 0.74, "91XXXXXXXXXXXXXX01": 0.26,
        ]))
        XCTAssertEqual(p.buyerName, "示例科技有限责任公司")
        XCTAssertEqual(p.sellerName, "样例电子商务有限公司")
        XCTAssertEqual(p.buyerCode, "91XXXXXXXXXXXXXX01")
    }

    /// 不给定位器（纯文本调用）时仍按文本出现顺序。
    func testPartiesFallBackToTextOrderWithoutLocator() {
        let p = TemplateMatcher.match(text: scrambledText)
        XCTAssertEqual(p.buyerName, "样例电子商务有限公司")
        XCTAssertEqual(p.sellerName, "示例科技有限责任公司")
        XCTAssertEqual(p.buyerCode, "91XXXXXXXXXXXXXX02")
    }

    /// 两栏挤在同一侧（上下排版的版式）差距不明显，不做对调。
    func testPartiesKeptWhenColumnsNotSeparated() {
        let p = TemplateMatcher.match(text: scrambledText, locate: locator(in: scrambledText, [
            "样例电子商务有限公司": 0.32, "示例科技有限责任公司": 0.30,
        ]))
        XCTAssertEqual(p.buyerName, "样例电子商务有限公司")
    }

    /// 备注里的银行名也像公司名、也在左半边：只看前两个候选，不能把它挤到销方位。
    func testRemarkBankNameDoesNotDisplaceSeller() {
        let text = """
        电子发票（普通发票）
        发票号码:26000000000000000052
        名称:示例科技有限责任公司
        名称:样例电子商务有限公司
        统一社会信用代码/纳税人识别号:91XXXXXXXXXXXXXX01
        统一社会信用代码/纳税人识别号:91XXXXXXXXXXXXXX02
        价税合计 ¥10.00
        收款单位:样例银行股份有限公司
        """
        let p = TemplateMatcher.match(text: text, locate: locator(in: text, [
            "示例科技有限责任公司": 0.10, "样例电子商务有限公司": 0.58, "样例银行股份有限公司": 0.15,
        ]))
        XCTAssertEqual(p.buyerName, "示例科技有限责任公司")
        XCTAssertEqual(p.sellerName, "样例电子商务有限公司")
    }

    /// 端到端：用 CoreText 画一张合成票，销方名基线比购方名高出一行，PDFKit 就会把
    /// 销方名排到购方名前面（实测 OFD 转的票如此）。走 PDFKit 定位应按左右栏认回。
    func testScrambledPDFPartiesResolvedByGeometry() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("scrambled-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try syntheticInvoicePDF().write(to: url)

        // 前提：这张合成票的文本流确实乱序，否则下面的断言测不到对调逻辑。
        let pageText = try XCTUnwrap(PDFDocument(url: url)?.page(at: 0)?.string)
        XCTAssertLessThan(pageText.range(of: "样例电子商务有限公司")!.lowerBound,
                          pageText.range(of: "示例科技有限责任公司")!.lowerBound)

        let p = try XCTUnwrap(FapiaoParser.parse(pdf: url))
        XCTAssertEqual(p.invoiceNumber, "26000000000000000053")
        XCTAssertEqual(p.amount, 10.0)
        XCTAssertEqual(p.buyerName, "示例科技有限责任公司")
        XCTAssertEqual(p.sellerName, "样例电子商务有限公司")
        XCTAssertEqual(p.buyerCode, "91XXXXXXXXXXXXXX01")
    }

    /// 合成发票 PDF：文字用 CoreText 直接画在指定位置（595x396，同数电票）。
    private func syntheticInvoicePDF() -> Data {
        let runs: [(text: String, x: CGFloat, y: CGFloat)] = [
            ("电子发票（普通发票）", 230, 370),
            ("发票号码：26000000000000000053", 420, 355),
            ("开票日期：2026年09月11日", 420, 340),
            ("样例电子商务有限公司", 340, 302),
            ("示例科技有限责任公司", 56, 288),
            ("91XXXXXXXXXXXXXX01", 150, 255),
            ("91XXXXXXXXXXXXXX02", 440, 255),
            ("*信息技术服务*系统运维", 56, 200),
            ("价税合计（大写）壹拾圆整 ¥10.00", 56, 100),
            ("收款单位：样例银行股份有限公司", 56, 60),
        ]
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 396)
        let data = NSMutableData()
        let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!,
                                mediaBox: &mediaBox, nil)!
        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 9, nil)
        for run in runs {
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: run.text,
                attributes: [kCTFontAttributeName as NSAttributedString.Key: font]))
            context.textPosition = CGPoint(x: run.x, y: run.y)
            CTLineDraw(line, context)
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}

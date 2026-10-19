import XCTest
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
}

import XCTest
@testable import InvoiceManagerCore

/// 回归测试：买卖方在 PDFKit 多种文本布局下的提取（虚构文本，不依赖真实样本）。
/// 这些布局曾触发识别错误（卖方被识别成“购/销/税号”等），
/// 用公司名全文匹配策略修复后纳入回归。
final class RegressionTests: XCTestCase {

    private let buyer = "示例大学"
    private let seller = "样例科技有限公司"

    /// 买方/卖方分离在不同行，“名称:”标签与值隔开。
    func testBuyerSellerSeparated() {
        let text = """
        电子发票
        发票号码:26000000000000000011
        购买方 名称:
        销售方 名称:
        示例大学
        样例科技有限公司
        统一社会信用代码/纳税人识别号: 12XXXXXXXXXXXXXX01
        价税合计 ¥1507.00
        """
        let p = TemplateMatcher.match(text: text)
        XCTAssertEqual(p.invoiceNumber, "26000000000000000011")
        XCTAssertEqual(p.amount, 1507.00)
        XCTAssertEqual(p.buyerName, buyer)
        XCTAssertEqual(p.sellerName, seller)
    }

    /// 卖方名在“统一社会信用代码”标签之后、买方名在“名称:”同行。
    func testSellerAfterCodeLabel() {
        let text = """
        电子发票
        发票号码:26000000000000000012
        名称:示例大学
        统一社会信用代码/纳税人识别号:
        样例科技有限公司
        """
        let p = TemplateMatcher.match(text: text)
        XCTAssertEqual(p.buyerName, buyer)
        XCTAssertEqual(p.sellerName, seller)
    }

    /// 卖方紧跟买方税号之后。
    func testSellerAfterBuyerCode() {
        let text = """
        电子发票
        发票号码:26000000000000000013
        购 名称:示例大学 12XXXXXXXXXXXXXX01
        样例科技有限公司
        销
        """
        let p = TemplateMatcher.match(text: text)
        XCTAssertEqual(p.buyerName, buyer)
        XCTAssertEqual(p.sellerName, seller)
    }

    /// 多联重复文本层：同行多个“名称:”前缀、同一公司名重复出现。
    func testMultiCopyTextLayer() {
        let one = """
        名称： 名称： 示例大学
        销
        名称：
        样例科技有限公司
        """
        let text = "电子发票\n发票号码:26000000000000000014\n" + one + "\n" + one
        let p = TemplateMatcher.match(text: text)
        XCTAssertEqual(p.buyerName, buyer)
        XCTAssertEqual(p.sellerName, seller)
    }

    /// 正常布局，确保策略未破坏原有正确识别。
    func testNormalLayout() {
        let text = """
        电子发票
        发票号码:26000000000000000015
        开票日期:2026年05月06日
        名称:示例大学 名称:样例科技有限公司
        价税合计 ¥222.56
        """
        let p = TemplateMatcher.match(text: text)
        XCTAssertEqual(p.invoiceNumber, "26000000000000000015")
        XCTAssertEqual(p.amount, 222.56)
        XCTAssertEqual(p.buyerName, buyer)
        XCTAssertEqual(p.sellerName, seller)
    }
}

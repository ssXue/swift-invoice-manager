import XCTest
@testable import InvoiceManagerCore

final class InvoiceAnalyticsTests: XCTestCase {

    private func inv(_ amount: Double?,
                     seller: String? = nil,
                     item: String? = nil,
                     month: Int? = nil,
                     group: String? = nil) -> AnalyticsInvoice {
        let date: Date? = {
            guard let month else { return nil }
            var comps = DateComponents()
            comps.year = 2026
            comps.month = month
            comps.day = 10
            return Calendar(identifier: .gregorian).date(from: comps)
        }()
        return AnalyticsInvoice(amount: amount, sellerName: seller, itemName: item,
                                invoiceDate: date, groupTitle: group)
    }

    func testBySeller_sumsAndOrders() {
        let list = [inv(100, seller: "A公司"), inv(50, seller: "B公司"),
                    inv(30, seller: "A公司"), inv(0, seller: "C公司")]
        let slices = InvoiceAnalytics.bySeller(list)
        // C公司金额为 0 被过滤，剩 A(130)/B(50)
        XCTAssertEqual(slices.count, 2)
        XCTAssertEqual(slices[0].label, "A公司")
        XCTAssertEqual(slices[0].value, 130)
        XCTAssertEqual(slices[1].label, "B公司")
        XCTAssertEqual(slices[1].value, 50)
        XCTAssertEqual(slices[0].fraction, 130.0 / 180.0, accuracy: 1e-6)
    }

    func testBySeller_topNmergesOthers() {
        var list: [AnalyticsInvoice] = []
        for i in 1...8 { list.append(inv(Double(i), seller: "公司\(i)")) }
        let slices = InvoiceAnalytics.bySeller(list)
        // topN=5，故 5 个公司 + “其他”
        XCTAssertEqual(slices.count, 6)
        XCTAssertEqual(slices.last?.label, "其他")
    }

    func testByItem_treatsEmptyAsUnclassified() {
        let list = [inv(10, item: ""), inv(20, item: "  "), inv(30, item: "电子元件")]
        let slices = InvoiceAnalytics.byItem(list)
        XCTAssertEqual(slices.count, 2)
        XCTAssertTrue(slices.contains { $0.label == "未分类" && $0.value == 30 })
    }

    func testByMonth_groupsByYearMonth() {
        let list = [inv(10, month: 3), inv(20, month: 3), inv(5, month: 5)]
        let slices = InvoiceAnalytics.byMonth(list)
        XCTAssertEqual(slices.count, 2)
        XCTAssertTrue(slices.contains { $0.label == "2026年3月" && $0.value == 30 })
        XCTAssertTrue(slices.contains { $0.label == "2026年5月" && $0.value == 5 })
    }

    func testByGroup() {
        let list = [inv(100, group: "差旅"), inv(40, group: "采购"), inv(60, group: "差旅")]
        let slices = InvoiceAnalytics.byGroup(list)
        XCTAssertEqual(slices.count, 2)
        XCTAssertEqual(slices[0].label, "差旅")
        XCTAssertEqual(slices[0].value, 160)
    }

    func testTotalAmount_filtersNonPositive() {
        let list = [inv(100), inv(-5), inv(nil)]
        XCTAssertEqual(InvoiceAnalytics.totalAmount(list), 100)
    }

    func testEmptyInput() {
        XCTAssertTrue(InvoiceAnalytics.bySeller([]).isEmpty)
        XCTAssertEqual(InvoiceAnalytics.totalAmount([]), 0)
    }
}

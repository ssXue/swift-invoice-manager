import XCTest
@testable import InvoiceManagerCore

/// 淘宝对账核心逻辑测试：xlsx 解析 + 三层匹配。
///
/// fixture 在测试里用 /usr/bin/zip 现场生成，结构与真实淘宝导出一致：
/// 所有单元格（含数字）都走 sharedStrings（t="s"）。
final class TaobaoReconcileTests: XCTestCase {

    // MARK: - fixture

    /// 表结构覆盖：多行订单（1001 两行）、运费变体（1002）、
    /// 同店铺合开（1003+1004）、无发票订单（1005）。
    private var fixtureRows: [[String]] {
        let header = ["订单号", "订单提交时间", "订单状态", "店铺名称", "商品名称",
                      "商品链接", "型号款式", "商品数量", "商品金额", "实付金额", "运费"]
        return [
            header,
            ["1001", "2026-09-01 10:00:00", "交易成功", "星河旗舰店", "ESP32开发板",
             "https://item.taobao.com/x", "7寸", "1", "￥60.00", "￥100.00", "￥0.00"],
            ["", "", "", "", "屏幕配件",
             "https://item.taobao.com/x", "标配", "1", "￥40.00", "", ""],
            ["1002", "2026-09-03 11:00:00", "交易成功", "OUKD旗舰店", "雷达线",
             "https://item.taobao.com/x", "0.5m", "1", "￥30.50", "￥30.50", "￥0.50"],
            ["1003", "2026-09-10 09:00:00", "交易成功", "CORS经销商", "cors账号",
             "https://item.taobao.com/x", "1天", "1", "￥12.00", "￥12.00", "￥0.00"],
            ["1004", "2026-09-12 09:00:00", "交易成功", "CORS经销商", "cors账号",
             "https://item.taobao.com/x", "特价", "1", "￥8.00", "￥8.00", "￥0.00"],
            ["1005", "2026-09-15 09:00:00", "交易成功", "明德智造旗舰店", "烙铁",
             "https://item.taobao.com/x", "TB1", "1", "￥55.00", "￥55.00", "￥0.00"],
        ]
    }

    /// 生成最小但结构合规的 xlsx（sharedStrings 版）。
    private func makeXlsx(rows: [[String]]) throws -> URL {
        let workdir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("taobao_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workdir, withIntermediateDirectories: true)

        func write(_ relative: String, _ content: String) throws {
            let url = workdir.appendingPathComponent(relative)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
        }

        // —— 所有单元格进 sharedStrings（淘宝导出即如此）——
        var sst: [String] = []
        var sstIndex: [String: Int] = [:]
        func idx(_ s: String) -> Int {
            if let i = sstIndex[s] { return i }
            sst.append(s)
            sstIndex[s] = sst.count - 1
            return sst.count - 1
        }

        var sheet = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
        """
        for (ri, row) in rows.enumerated() {
            sheet += "<row r=\"\(ri + 1)\">"
            for (ci, v) in row.enumerated() where !v.isEmpty {
                sheet += "<c r=\"\(Self.colLetter(ci + 1))\(ri + 1)\" t=\"s\"><v>\(idx(v))</v></c>"
            }
            sheet += "</row>"
        }
        sheet += "</sheetData></worksheet>"

        let sstXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="\(sst.count)" uniqueCount="\(sst.count)">\
        \(sst.map { "<si><t>\($0)</t></si>" }.joined())</sst>
        """

        try write("[Content_Types].xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
        <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
        <Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/>
        <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
        </Types>
        """)
        try write("_rels/.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
        </Relationships>
        """)
        try write("xl/workbook.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">\
        <sheets><sheet xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" name="订单数据" sheetId="1" state="visible" r:id="rId1"/></sheets></workbook>
        """)
        try write("xl/_rels/workbook.xml.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="/xl/worksheets/sheet1.xml"/>
        <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings" Target="sharedStrings.xml"/>
        </Relationships>
        """)
        try write("xl/styles.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">\
        <fonts count="1"><font/></fonts><fills count="1"><fill><patternFill patternType="none"/></fill></fills>\
        <borders count="1"><border/></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>\
        <cellXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/></cellXfs></styleSheet>
        """)
        try write("xl/sharedStrings.xml", sstXML)
        try write("xl/worksheets/sheet1.xml", sheet)

        let out = workdir.deletingLastPathComponent()
            .appendingPathComponent("fixture-\(UUID().uuidString).xlsx")
        let zip = Process()
        zip.currentDirectoryURL = workdir
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "-X", out.path,
                         "[Content_Types].xml", "_rels/.rels", "xl/workbook.xml",
                         "xl/_rels/workbook.xml.rels", "xl/styles.xml",
                         "xl/sharedStrings.xml", "xl/worksheets/sheet1.xml"]
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0, "fixture 打包失败")
        return out
    }

    private static func colLetter(_ n: Int) -> String {
        var n = n, out = ""
        while n > 0 {
            n -= 1
            out = String(UnicodeScalar(65 + n % 26)!) + out
            n /= 26
        }
        return out
    }

    private func date(_ s: String) -> Date {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(identifier: "Asia/Shanghai")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return df.date(from: s)!
    }

    private func mkOrder(id: String, paid: Double, date d: String, shop: String,
                         freight: Double = 0) -> TaobaoOrder {
        TaobaoOrder(orderID: id, date: date(d), status: "交易成功", shopName: shop,
                    items: [TaobaoOrderItem(name: "商品\(id)", model: "", quantity: 1,
                                            amount: paid)],
                    paidAmount: paid, freight: freight)
    }

    // MARK: - 解析

    func testParseTaobaoExportFixture() throws {
        let url = try makeXlsx(rows: fixtureRows)
        let orders = try TaobaoXlsxReader.readOrders(url: url)

        XCTAssertEqual(orders.count, 5, "续行应归并，不产生新订单")

        let first = orders[0]
        XCTAssertEqual(first.orderID, "1001")
        XCTAssertEqual(first.shopName, "星河旗舰店")
        XCTAssertEqual(first.paidAmount ?? 0, 100.0, accuracy: 1e-9)
        XCTAssertEqual(first.items.count, 2, "续行商品应归并到上一订单")
        XCTAssertEqual(first.items[1].amount ?? 0, 40.0, accuracy: 1e-9)
        XCTAssertEqual(first.date, date("2026-09-01 10:00:00"))

        XCTAssertEqual(orders[1].freight, 0.5, accuracy: 1e-9)
        XCTAssertEqual(orders[3].shopName, "CORS经销商")
        XCTAssertEqual(TaobaoXlsxReader.parseAmount("￥518.00"), 518.0)
        XCTAssertEqual(TaobaoXlsxReader.parseAmount("1,234.50"), 1234.5)
        XCTAssertNil(TaobaoXlsxReader.parseAmount(""))
    }

    func testRejectsNonXlsx() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("bad-\(UUID().uuidString).xlsx")
        try Data("这不是一个zip文件".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try TaobaoXlsxReader.readOrders(url: url))
    }

    // MARK: - 匹配

    /// 单笔 / 运费变体 / 同店铺合开 / 未到位 / 未匹配发票，一次全覆盖。
    func testReconcileCoversAllLayers() throws {
        let orders = try TaobaoXlsxReader.readOrders(url: try makeXlsx(rows: fixtureRows))
        let x = TaobaoInvoiceRef(number: "26000000000000000021",
                                 date: date("2026-09-02 10:00:00"), amount: 100.0,
                                 sellerName: "深圳市星河电子有限公司")
        let y = TaobaoInvoiceRef(number: "26000000000000000022",
                                 date: date("2026-09-05 10:00:00"), amount: 30.0,
                                 sellerName: "深圳北辰科技有限公司")
        let z = TaobaoInvoiceRef(number: "26000000000000000023",
                                 date: date("2026-09-16 10:00:00"), amount: 20.0,
                                 sellerName: "武汉南风信息技术有限公司")
        let w = TaobaoInvoiceRef(number: "26000000000000000024",
                                 date: date("2026-09-20 10:00:00"), amount: 77.0,
                                 sellerName: "无关公司")

        let result = TaobaoMatcher.reconcile(orders: orders, invoices: [x, y, z, w])

        // 单笔精确匹配（店名证据也在）
        XCTAssertEqual(result.matchesByOrderID["1001"]?.invoiceID, x.id)
        XCTAssertEqual(result.matchesByOrderID["1001"]?.kind, .single)
        // 发票不含运费：实付 30.50 − 运费 0.50 = 30.00
        XCTAssertEqual(result.matchesByOrderID["1002"]?.invoiceID, y.id)
        // 同店铺合开：12 + 8 = 20（销售方与店名无关联，走纯金额兜底）
        XCTAssertEqual(result.matchesByOrderID["1003"]?.invoiceID, z.id)
        XCTAssertEqual(result.matchesByOrderID["1004"]?.invoiceID, z.id)
        XCTAssertEqual(result.matchesByOrderID["1003"]?.kind, .combined)
        // 没有发票
        XCTAssertFalse(result.matchesByOrderID["1005"]?.matched ?? true)

        XCTAssertEqual(result.unmatchedInvoices.map(\.id), [w.id])
        XCTAssertEqual(result.matchedOrderCount, 4)
        XCTAssertEqual(result.missingOrderCount, 1)
        XCTAssertEqual(result.missingPaidTotal, 55.0, accuracy: 1e-9)
    }

    /// 日期只做单向约束：早于订单的发票不匹配，晚开没有上界。
    func testInvoiceCannotPrecedeOrderAndHasNoUpperBound() {
        let order = mkOrder(id: "2001", paid: 50, date: "2026-09-10 10:00:00", shop: "某店")
        let early = TaobaoInvoiceRef(number: "N1", date: date("2026-09-01 10:00:00"),
                                     amount: 50.0, sellerName: nil)
        let late = TaobaoInvoiceRef(number: "N2", date: date("2027-03-20 10:00:00"),
                                    amount: 50.0, sellerName: nil)

        let r1 = TaobaoMatcher.reconcile(orders: [order], invoices: [early])
        XCTAssertFalse(r1.matchesByOrderID["2001"]?.matched ?? true)
        XCTAssertEqual(r1.unmatchedInvoices.map(\.id), [early.id])

        let r2 = TaobaoMatcher.reconcile(orders: [order], invoices: [late])
        XCTAssertTrue(r2.matchesByOrderID["2001"]?.matched ?? false)
    }

    /// 同金额歧义时店名消歧：明德智造/星河 各 50 元，各自配对。
    func testNameBreaksAmountTie() {
        let a = mkOrder(id: "3001", paid: 50, date: "2026-09-01 10:00:00",
                        shop: "明德智造旗舰店")
        let b = mkOrder(id: "3002", paid: 50, date: "2026-09-02 10:00:00",
                        shop: "星河旗舰店")
        let n1 = TaobaoInvoiceRef(number: "N1", date: date("2026-09-20 10:00:00"),
                                  amount: 50.0, sellerName: "广州市明德智造科技有限公司")
        let n2 = TaobaoInvoiceRef(number: "N2", date: date("2026-09-21 10:00:00"),
                                  amount: 50.0, sellerName: "深圳市星河电子有限公司")

        let r = TaobaoMatcher.reconcile(orders: [a, b], invoices: [n1, n2])
        XCTAssertEqual(r.matchesByOrderID["3001"]?.invoiceID, n1.id)
        XCTAssertEqual(r.matchesByOrderID["3002"]?.invoiceID, n2.id)
    }

    /// 合开绝不跨店铺：两家店各有订单，总额凑巧等于一张发票时不算匹配。
    func testCombinedNeverCrossesShops() {
        let a = mkOrder(id: "4001", paid: 12, date: "2026-09-01 10:00:00", shop: "甲店")
        let b = mkOrder(id: "4002", paid: 8, date: "2026-09-02 10:00:00", shop: "乙店")
        let inv = TaobaoInvoiceRef(number: "N1", date: date("2026-09-10 10:00:00"),
                                   amount: 20.0, sellerName: "某公司")

        let r = TaobaoMatcher.reconcile(orders: [a, b], invoices: [inv])
        XCTAssertFalse(r.matchesByOrderID["4001"]?.matched ?? true)
        XCTAssertFalse(r.matchesByOrderID["4002"]?.matched ?? true)
        XCTAssertEqual(r.unmatchedInvoices.count, 1)
    }

    /// 同样的输入必须得到同样的输出（无随机、无时钟依赖）。
    func testDeterministic() throws {
        let orders = try TaobaoXlsxReader.readOrders(url: try makeXlsx(rows: fixtureRows))
        let invs = (1...8).map { i in
            TaobaoInvoiceRef(number: String(format: "N%03d", i),
                             date: date("2026-10-0\(i % 9 + 1) 10:00:00"),
                             amount: Double(i) * 7.5,
                             sellerName: "销售方\(i)号有限公司")
        }
        let r1 = TaobaoMatcher.reconcile(orders: orders, invoices: invs)
        let r2 = TaobaoMatcher.reconcile(orders: orders, invoices: invs)
        XCTAssertEqual(r1, r2)
    }

    /// 实付 < ¥1 的缺票订单标记为低值放行：不进缺票统计与清单口径。
    /// 恰好 ¥1 仍算缺票；实付未识别（nil）不放行；低值订单有发票时照常到位。
    func testLowValueMissingOrdersAreReleased() {
        let cheap = mkOrder(id: "5001", paid: 0.5, date: "2026-09-01 10:00:00", shop: "甲店")
        let edge = mkOrder(id: "5002", paid: 1.0, date: "2026-09-02 10:00:00", shop: "乙店")
        let normal = mkOrder(id: "5003", paid: 30, date: "2026-09-03 10:00:00", shop: "丙店")
        let funded = mkOrder(id: "5004", paid: 0.8, date: "2026-09-04 10:00:00", shop: "丁店")
        let unknown = TaobaoOrder(orderID: "5005", date: date("2026-09-05 10:00:00"),
                                  status: "交易成功", shopName: "戊店",
                                  items: [TaobaoOrderItem(name: "商品5005", model: "",
                                                          quantity: 1, amount: nil)],
                                  paidAmount: nil, freight: 0)
        let inv = TaobaoInvoiceRef(number: "N1", date: date("2026-09-10 10:00:00"),
                                   amount: 0.8, sellerName: nil)

        let r = TaobaoMatcher.reconcile(orders: [cheap, edge, normal, funded, unknown],
                                        invoices: [inv])

        XCTAssertEqual(r.matchesByOrderID["5001"]?.lowValue, true)
        XCTAssertEqual(r.matchesByOrderID["5002"]?.lowValue, false, "恰好 ¥1 不算低值")
        XCTAssertEqual(r.matchesByOrderID["5005"]?.lowValue, false, "实付未识别不算低值")
        XCTAssertTrue(r.matchesByOrderID["5004"]?.matched ?? false, "低值订单有发票时照常到位")
        XCTAssertEqual(r.matchesByOrderID["5004"]?.lowValue, false)

        XCTAssertEqual(r.missingOrderCount, 3, "缺票只数 ¥1、¥30 与实付未识别三笔")
        XCTAssertEqual(r.missingPaidTotal, 31.0, accuracy: 1e-9, "¥0.5 低值放行不计入")
    }

    // MARK: - 名称相似度

    func testShopSellerScore() {
        XCTAssertEqual(TaobaoMatcher.shopSellerScore("星河旗舰店",
                                                     "深圳市星河电子有限公司"), 1.0)
        XCTAssertEqual(TaobaoMatcher.shopSellerScore("明德智造旗舰店",
                                                     "广州明德智造科技有限公司"), 1.0)
        XCTAssertLessThan(TaobaoMatcher.shopSellerScore("CORS经销商",
                                                        "武汉南风信息技术有限公司"),
                          TaobaoMatcher.nameLinkThreshold)
        XCTAssertGreaterThan(TaobaoMatcher.shopSellerScore("高温电线电缆工厂店",
                                                           "某高温电线股份有限公司"),
                             0.5, "长品牌词允许部分命中：高温电线 4/6")
        XCTAssertEqual(TaobaoMatcher.shopSellerScore(nil, "某公司"), 0)
        XCTAssertEqual(TaobaoMatcher.shopSellerScore("星河旗舰店", nil), 0)
    }
}

import XCTest
import Foundation
import SwiftData
@testable import InvoiceManager

final class P0SafetyTests: XCTestCase {

    func testFillMissingFieldsPreservesManualCorrections() {
        let invoice = Invoice(originalFileName: "manual.pdf", storedFileName: "manual.pdf")
        invoice.invoiceNumber = "MANUAL-NUMBER"
        invoice.amount = 88

        var parsed = ParsedInvoice()
        parsed.invoiceNumber = "PARSED-NUMBER"
        parsed.amount = 99
        parsed.buyerName = "测试购买方"
        parsed.sellerName = "测试销售方"

        XCTAssertTrue(ImportService.fillMissingFields(in: invoice, from: parsed))
        XCTAssertEqual(invoice.invoiceNumber, "MANUAL-NUMBER")
        XCTAssertEqual(invoice.amount, 88)
        XCTAssertEqual(invoice.buyerName, "测试购买方")
        XCTAssertEqual(invoice.sellerName, "测试销售方")
    }

    func testMergeMovesSoleSellerCodeOffBuyer() {
        let invoice = Invoice(originalFileName: "personal.pdf", storedFileName: "personal.pdf")
        invoice.buyerName = "样例科技有限公司"
        invoice.buyerCode = "91xxxxxxxxxxxxxx02"

        var parsed = ParsedInvoice()
        parsed.sellerName = "样例科技有限公司"
        parsed.soleSellerCode = "91XXXXXXXXXXXXXX02"

        XCTAssertTrue(ImportService.mergeRecognition(into: invoice, from: parsed))
        XCTAssertNil(invoice.buyerName)
        XCTAssertNil(invoice.buyerCode)
        XCTAssertEqual(invoice.sellerName, "样例科技有限公司")
    }

    func testMergeKeepsManualBuyerCode() {
        let invoice = Invoice(originalFileName: "manual.pdf", storedFileName: "manual.pdf")
        invoice.buyerName = "张三"
        invoice.buyerCode = "MANUAL"

        var parsed = ParsedInvoice()
        parsed.sellerName = "样例科技有限公司"
        parsed.soleSellerCode = "91XXXXXXXXXXXXXX02"

        XCTAssertTrue(ImportService.mergeRecognition(into: invoice, from: parsed))
        XCTAssertEqual(invoice.buyerName, "张三")
        XCTAssertEqual(invoice.buyerCode, "MANUAL")
        XCTAssertEqual(invoice.sellerName, "样例科技有限公司")
    }

    func testMergeExtendsTruncatedCompanyName() {
        let invoice = Invoice(originalFileName: "group.pdf", storedFileName: "group.pdf")
        invoice.buyerName = "示例大学"
        invoice.sellerName = "样例科技集团"
        invoice.buyerCode = "12XXXXXXXXXXXXXX01"

        var parsed = ParsedInvoice()
        parsed.buyerName = "示例大学"
        parsed.sellerName = "样例科技集团有限公司"
        parsed.buyerCode = "12XXXXXXXXXXXXXX01"

        XCTAssertTrue(ImportService.mergeRecognition(into: invoice, from: parsed))
        XCTAssertEqual(invoice.buyerName, "示例大学")
        XCTAssertEqual(invoice.sellerName, "样例科技集团有限公司")
        XCTAssertEqual(invoice.buyerCode, "12XXXXXXXXXXXXXX01")
    }

    func testExportValidatorReturnsPerInvoiceBlockingIssue() {
        let group = ReimburseGroup(title: "测试分组", reason: "")
        let invoice = Invoice(
            originalFileName: "missing.pdf",
            storedFileName: "\(UUID().uuidString).pdf"
        )
        invoice.group = group
        group.invoices = [invoice]

        // 未传主体清单：无税号发票另触发一条「购方抬头未建档」软提醒。
        let report = ExportValidator.validate(group: group)

        XCTAssertEqual(report.issues(for: invoice).count, 4)
        XCTAssertEqual(report.blockingIssues.count, 1)
        XCTAssertTrue(report.hasBlockingIssues)
    }

    func testExportValidatorTitleConsistency() {
        let group = ReimburseGroup(title: "混合抬头", reason: "")
        let a = Invoice(originalFileName: "a.pdf", storedFileName: "a.pdf")
        a.buyerCode = "91XXXXXXXXXXXXXX05"
        a.buyerName = "示例科技"
        a.amount = 10
        a.invoiceNumber = "A1"
        let b = Invoice(originalFileName: "b.pdf", storedFileName: "b.pdf")
        b.buyerCode = "12XXXXXXXXXXXXXX06"
        b.buyerName = "示例大学"
        b.amount = 20
        b.invoiceNumber = "B1"
        a.group = group
        b.group = group
        group.invoices = [a, b]

        // 两组不同税号：每张票 = 「抬头不一致」+「抬头未建档」+「PDF 原件缺失」(阻断)。
        let report = ExportValidator.validate(group: group)
        XCTAssertEqual(report.issues(for: a).count, 3)
        XCTAssertEqual(report.issues(for: b).count, 3)
        XCTAssertTrue(report.hasBlockingIssues)

        // 建档其中一方后：该方票的「未建档」消失，仅剩「不一致」+「原件缺失」。
        let entities = [ReimburseEntitySnapshot(
            id: UUID(), name: "示例科技", taxCode: "91xxxxxxxxxxxxxx05"
        )]
        let after = ExportValidator.validate(group: group, entities: entities)
        XCTAssertEqual(after.issues(for: a).count, 2)
        XCTAssertEqual(after.issues(for: b).count, 3)
    }

    func testMissingPDFDoesNotReplaceExistingPackage() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent("invoice-p0-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let target = dir.appendingPathComponent("existing.zip")
        let original = Data("keep-existing-package".utf8)
        try original.write(to: target)

        let group = ReimburseGroup(title: "缺失原件", reason: "")
        let invoice = Invoice(
            originalFileName: "missing.pdf",
            storedFileName: "\(UUID().uuidString).pdf"
        )
        invoice.group = group
        group.invoices = [invoice]

        XCTAssertThrowsError(try ReimbursementPackageExporter.export(group: group, to: target))
        XCTAssertEqual(try Data(contentsOf: target), original)
    }

    func testPackageReplacementDoesNotKeepStalePDFs() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent("invoice-p0-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let storedNames = (0..<3).map { _ in "\(UUID().uuidString).pdf" }
        for name in storedNames {
            try Data("%PDF-1.4 test".utf8)
                .write(to: InvoiceFileStore.url(forStoredName: name))
        }
        defer {
            for name in storedNames {
                try? InvoiceFileStore.remove(storedName: name)
            }
        }

        let first = ReimburseGroup(title: "第一次", reason: "")
        first.invoices = [
            readyInvoice(original: "a.pdf", stored: storedNames[0], group: first),
            readyInvoice(original: "b.pdf", stored: storedNames[1], group: first)
        ]
        let target = dir.appendingPathComponent("package.zip")
        try ReimbursementPackageExporter.export(group: first, to: target)

        let second = ReimburseGroup(title: "第二次", reason: "")
        second.invoices = [
            readyInvoice(original: "c.pdf", stored: storedNames[2], group: second)
        ]
        try ReimbursementPackageExporter.export(group: second, to: target)

        XCTAssertEqual(try pdfEntryCount(in: target), 1)
    }

    func testDotDotGroupTitleCannotEscapePackageRoot() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent("invoice-p0-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let storedName = "\(UUID().uuidString).pdf"
        try Data("%PDF-1.4 test".utf8)
            .write(to: InvoiceFileStore.url(forStoredName: storedName))
        defer { try? InvoiceFileStore.remove(storedName: storedName) }

        let group = ReimburseGroup(title: "..", reason: "")
        group.invoices = [
            readyInvoice(original: "invoice.pdf", stored: storedName, group: group)
        ]
        let target = dir.appendingPathComponent("package.zip")
        try ReimbursementPackageExporter.export(group: group, to: target)

        let entries = try archiveEntries(in: target)
        XCTAssertFalse(entries.isEmpty)
        let roots = Set(entries.compactMap {
            $0.split(separator: "/", omittingEmptySubsequences: true).first.map(String.init)
        })
        XCTAssertEqual(roots.count, 1)
        XCTAssertFalse(roots.contains("."))
        XCTAssertFalse(roots.contains(".."))
        XCTAssertFalse(entries.contains { $0.hasPrefix("/") || $0.contains("../") })
    }

    func testRestoreMissingOriginalUsesExistingStoredName() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent("invoice-p0-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let source = dir.appendingPathComponent("source.pdf")
        let original = Data("%PDF-1.4 restored".utf8)
        try original.write(to: source)
        let storedName = "\(UUID().uuidString).pdf"
        defer { try? InvoiceFileStore.remove(storedName: storedName) }

        try InvoiceFileStore.restoreMissingOriginal(from: source, storedName: storedName)

        XCTAssertEqual(
            try Data(contentsOf: InvoiceFileStore.url(forStoredName: storedName)),
            original
        )
    }

    private func readyInvoice(original: String,
                              stored: String,
                              group: ReimburseGroup) -> Invoice {
        let invoice = Invoice(originalFileName: original, storedFileName: stored)
        invoice.invoiceNumber = UUID().uuidString
        invoice.amount = 1
        invoice.group = group
        return invoice
    }

    private func pdfEntryCount(in archive: URL) throws -> Int {
        try archiveEntries(in: archive)
            .filter { $0.lowercased().hasSuffix(".pdf") }
            .count
    }

    private func archiveEntries(in archive: URL) throws -> [String] {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-Z1", archive.path]
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
    }
}

@MainActor
final class InvoiceFirstWorkflowTests: XCTestCase {

    func testInvoiceCanPersistWithoutGroup() throws {
        let context = try makeContext()
        let invoice = Invoice(
            originalFileName: "unassigned.pdf",
            storedFileName: "unassigned.pdf"
        )
        invoice.invoiceNumber = "1001"
        context.insert(invoice)
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<Invoice>())
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched.first?.invoiceNumber, "1001")
        XCTAssertNil(fetched.first?.group)
    }

    func testBatchReassignLocksExportedRecords() throws {
        let context = try makeContext()
        let source = ReimburseGroup(title: "旧记录", reason: "")
        let target = ReimburseGroup(title: "新记录", reason: "")
        source.status = .exported
        target.status = .exported

        let unassigned = Invoice(
            originalFileName: "unassigned.pdf",
            storedFileName: "unassigned.pdf"
        )
        let assigned = Invoice(
            originalFileName: "assigned.pdf",
            storedFileName: "assigned.pdf"
        )
        assigned.group = source
        [source, target].forEach(context.insert)
        [unassigned, assigned].forEach(context.insert)
        try context.save()

        // 已进「已导出」记录的票内容锁定：混合批次整体拒绝（原子），
        // 状态不回退——不产生「未导出」记录（直接导出模型的口径）。
        XCTAssertFalse(Invoice.reassign([unassigned, assigned], to: target))
        XCTAssertEqual(unassigned.group, nil)
        XCTAssertEqual(assigned.group?.id, source.id)
        XCTAssertEqual(source.status, .exported)
        XCTAssertEqual(target.status, .exported)

        // 未进记录的票可以归入新记录（直接导出流程内部使用）。
        XCTAssertTrue(Invoice.reassign([unassigned], to: target))
        try context.save()
        XCTAssertEqual(unassigned.group?.id, target.id)

        // 解除归属（target == nil）是删除记录路径，对已进记录的票放行。
        XCTAssertTrue(Invoice.reassign([assigned], to: nil))
        try context.save()
        XCTAssertNil(assigned.group)
    }

    func testBatchReassignRejectsReimbursedSourceOrTargetAtomically() throws {
        let context = try makeContext()
        let lockedSource = ReimburseGroup(title: "已报销", reason: "")
        let openTarget = ReimburseGroup(title: "可用", reason: "")
        lockedSource.status = .reimbursed
        let locked = Invoice(originalFileName: "locked.pdf", storedFileName: "locked.pdf")
        let unassigned = Invoice(originalFileName: "free.pdf", storedFileName: "free.pdf")
        locked.group = lockedSource

        [lockedSource, openTarget].forEach(context.insert)
        [locked, unassigned].forEach(context.insert)
        try context.save()

        XCTAssertFalse(Invoice.reassign([locked, unassigned], to: openTarget))
        XCTAssertEqual(locked.group?.id, lockedSource.id)
        XCTAssertNil(unassigned.group)

        openTarget.status = .reimbursed
        XCTAssertFalse(Invoice.reassign([unassigned], to: openTarget))
        XCTAssertNil(unassigned.group)
    }

    func testDeletingGroupAfterDetachKeepsInvoiceAndPDF() throws {
        let context = try makeContext()
        let storedName = "\(UUID().uuidString).pdf"
        let storedURL = InvoiceFileStore.url(forStoredName: storedName)
        try Data("%PDF-1.4 invoice-first".utf8).write(to: storedURL)
        defer { try? InvoiceFileStore.remove(storedName: storedName) }

        let group = ReimburseGroup(title: "待删除", reason: "")
        let invoice = Invoice(originalFileName: "keep.pdf", storedFileName: storedName)
        invoice.group = group
        context.insert(group)
        context.insert(invoice)
        try context.save()

        let invoices = Array(group.invoices)
        XCTAssertEqual(invoices.count, 1)
        XCTAssertTrue(Invoice.reassign(invoices, to: nil))
        context.delete(group)
        try context.save()

        XCTAssertTrue(try context.fetch(FetchDescriptor<ReimburseGroup>()).isEmpty)
        let remaining = try XCTUnwrap(context.fetch(FetchDescriptor<Invoice>()).first)
        XCTAssertNil(remaining.group)
        XCTAssertTrue(FileManager.default.fileExists(atPath: storedURL.path))
    }

    private func makeContext() throws -> ModelContext {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: Invoice.self,
            ReimburseGroup.self,
            configurations: configuration
        )
        return ModelContext(container)
    }

}

// MARK: - 淘宝订单快照存储（退费金额修正）

/// 丢库红线：旧版 JSON（无 amountOverrides 键）必须能解码而非整表“消失”；
/// effectiveOrders 的修正应用与全额退费联动低值放行也要钉住。
final class TaobaoOrderStoreSnapshotTests: XCTestCase {

    private func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    func testLegacyJSONWithoutOverridesDecodes() throws {
        let json = """
        {"importedAt":"2026-09-01T10:00:00Z","orders":[{"orderID":"1001","date":null,"status":"交易成功","shopName":"甲店","items":[],"paidAmount":100,"freight":0}],"sourceFileName":"订单.xlsx"}
        """
        let snap = try decoder().decode(TaobaoOrderStore.Snapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snap.orders.count, 1)
        XCTAssertEqual(snap.amountOverrides, [:], "旧 JSON 缺键必须落到空修正而不是解码失败")
    }

    func testOverrideRoundTripAndEffectiveOrders() throws {
        var snap = TaobaoOrderStore.Snapshot(sourceFileName: "a.xlsx", importedAt: .now,
                                             orders: [mkOrder("1001", 100), mkOrder("1002", 30)])
        snap.amountOverrides = ["1001": 80, "1002": 0]

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let back = try decoder().decode(TaobaoOrderStore.Snapshot.self,
                                        from: try enc.encode(snap))
        XCTAssertEqual(back.amountOverrides, ["1001": 80, "1002": 0])

        let eff = back.effectiveOrders
        XCTAssertEqual(eff[0].paidAmount, 80)
        XCTAssertEqual(eff[1].paidAmount, 0)
        XCTAssertEqual(back.orders[0].paidAmount, 100, "原始 orders 不可被修正覆写")
    }

    /// 全额退费修成 0 → 匹配器按低值放行，缺票统计清零。
    func testFullRefundZeroFlowsToLowValueRelease() {
        var snap = TaobaoOrderStore.Snapshot(sourceFileName: "a.xlsx", importedAt: .now,
                                             orders: [mkOrder("1001", 100)])
        snap.amountOverrides = ["1001": 0]

        let result = TaobaoMatcher.reconcile(orders: snap.effectiveOrders, invoices: [])
        XCTAssertFalse(result.matchesByOrderID["1001"]?.matched ?? true)
        XCTAssertTrue(result.matchesByOrderID["1001"]?.lowValue ?? false)
        XCTAssertEqual(result.missingOrderCount, 0)
    }

    private func mkOrder(_ id: String, _ paid: Double) -> TaobaoOrder {
        TaobaoOrder(orderID: id, date: nil, status: "交易成功", shopName: "店\(id)",
                    items: [], paidAmount: paid, freight: 0)
    }
}

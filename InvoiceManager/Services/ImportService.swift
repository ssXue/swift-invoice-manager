import Foundation
import SwiftData

/// 导入流程编排。
///
/// ⚠️ 线程安全：SwiftData 的 @Model 托管对象绑定到主队列，其属性 setter 会触发
/// SwiftUI Observation（ObservationRegistrar.withMutation），在后台线程写入会导致
/// EXC_BAD_ACCESS 崩溃。因此本服务严格分离：
///   - OCR 解析 + 文件拷贝（重 IO/CPU）→ 可在后台线程
///   - 写入 @Model（context.insert / 属性赋值）→ 必须主线程
struct ImportService {

    /// 导入结果。
    struct ImportResult {
        var succeeded: Int = 0      // 成功导入数
        var failed: Int = 0         // 解析/拷贝失败数
        var duplicated: Int = 0     // 因发票号码重复被跳过数
        var needsReview: Int = 0    // 有文本层但未识别出号码和金额，仍已导入
        /// 本次已复制进应用目录的文件名；供调用方在保存失败时回滚清理。
        var storedFileNames: [String] = []
        /// 失败项详情：文件名 + 无法导入的原因。
        var failureDetails: [(fileName: String, reason: String)] = []
        /// 重复项详情：重复发票号 → 已存在该号的分组标题（用于提示用户）。
        var duplicateDetails: [(number: String, existingGroup: String)] = []
        /// 待核对项详情：文件名 + 需人工核对的原因。
        var reviewDetails: [(fileName: String, reason: String)] = []
        /// 本次成功导入发票的购方抬头快照（按首次出现去重），
        /// 供 UI 结合主体清单做「待建档」提示 —— 导入侧引导建档的口径。
        var buyerTitles: [EntityTitleSnapshot] = []
    }

    /// 后台准备好的单条发票数据（纯值类型，不含 @Model 引用）。
    /// 主线程据此构造 Invoice 并写入。
    private struct PreparedInvoice {
        let originalFileName: String
        let storedFileName: String
        let parsed: ParsedInvoice
    }

    // MARK: - 导入

    /// 导入入口：线程安全版。在调用方指定的调度队列上做 IO，主线程写库。
    /// - 注意：此方法假定在主线程调用；内部已自行切到后台做 OCR，再回主线程写库。
    /// - onProgress：每开始处理一个文件时回调（序号从 1 起、总数、当前文件名），
    ///   已在主线程转发，供导入过程面板显示进度；默认 nil 不影响现有调用。
    static func importPDFs(_ urls: [URL],
                           into group: ReimburseGroup?,
                           context: ModelContext,
                           onProgress: ((Int, Int, String) -> Void)? = nil,
                           completion: @escaping (ImportResult) -> Void) {
        // 主线程：预取重复表（读 @Model 也建议在主线程）。
        let existing = existingNumberToGroup(context: context)
        let targetGroupTitle = group?.title ?? "未报销"

        DispatchQueue.global(qos: .userInitiated).async {
            // —— 后台：纯 IO + OCR，不碰任何 @Model ——
            var prepared: [PreparedInvoice] = []
            var result = ImportResult()
            // 数据库快照 + 本批已接受发票，避免同一次导入中出现重复号码。
            var knownNumberToGroup = existing

            for (index, url) in urls.enumerated() {
                if let onProgress {
                    let done = index + 1, total = urls.count
                    let name = url.lastPathComponent
                    DispatchQueue.main.async { onProgress(done, total, name) }
                }
                let didAccess = url.startAccessingSecurityScopedResource()
                defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

                guard let parsed = FapiaoParser.parse(pdf: url) else {
                    result.failed += 1
                    result.failureDetails.append((
                        fileName: url.lastPathComponent,
                        reason: "无法读取 PDF 或未检测到文本层"
                    ))
                    continue
                }
                if let number = parsed.invoiceNumber, !number.isEmpty,
                   let hit = knownNumberToGroup[number] {
                    result.duplicated += 1
                    result.duplicateDetails.append((number: number, existingGroup: hit))
                    continue
                }
                let storedName: String
                do {
                    storedName = try InvoiceFileStore.importPDF(from: url)
                } catch {
                    result.failed += 1
                    result.failureDetails.append((
                        fileName: url.lastPathComponent,
                        reason: error.localizedDescription
                    ))
                    continue
                }
                prepared.append(PreparedInvoice(originalFileName: url.lastPathComponent,
                                                storedFileName: storedName,
                                                parsed: parsed))
                result.storedFileNames.append(storedName)
                if let number = parsed.invoiceNumber, !number.isEmpty {
                    knownNumberToGroup[number] = targetGroupTitle
                }
                if !parsed.isMeaningful {
                    result.needsReview += 1
                    result.reviewDetails.append((
                        fileName: url.lastPathComponent,
                        reason: "未识别出发票号码和金额"
                    ))
                }
            }

            // —— 主线程：写入 @Model ——
            DispatchQueue.main.async {
                for p in prepared {
                    let invoice = Invoice(originalFileName: p.originalFileName,
                                          storedFileName: p.storedFileName)
                    invoice.invoiceNumber = p.parsed.invoiceNumber
                    invoice.invoiceDate = p.parsed.date
                    invoice.amount = p.parsed.amount
                    invoice.buyerName = p.parsed.buyerName
                    invoice.sellerName = p.parsed.sellerName
                    invoice.itemName = p.parsed.itemName
                    invoice.buyerCode = p.parsed.buyerCode
                    invoice.group = group
                    context.insert(invoice)
                    let title = EntityTitleSnapshot(taxCode: p.parsed.buyerCode,
                                                    buyerName: p.parsed.buyerName)
                    if !result.buyerTitles.contains(title) {
                        result.buyerTitles.append(title)
                    }
                    result.succeeded += 1
                }
                completion(result)
            }
        }
    }

    /// 取全局已存在的「发票号 → 所属分组标题」映射（发票号为空的不计入）。
    private static func existingNumberToGroup(context: ModelContext) -> [String: String] {
        let descriptor = FetchDescriptor<Invoice>()
        guard let all = try? context.fetch(descriptor) else { return [:] }
        var map: [String: String] = [:]
        for inv in all {
            if let n = inv.invoiceNumber, !n.isEmpty {
                map[n] = inv.group?.title ?? "未报销"
            }
        }
        return map
    }

    // MARK: - 重新识别

    /// 对任意一批发票重新识别：补空字段，并修正个人票误记的购方和截断的全称。
    /// OCR 在后台线程，主线程写回 @Model。
    /// 调用方：导入后自动补全（InvoiceWorkspaceView.autoFillEmptyFieldsIfNeeded）。
    static func reRecognize(invoices: [Invoice],
                            completion: @escaping (Int) -> Void) {
        let dir = InvoiceFileStore.invoicesDirectory
        // 主线程快照需要重识别的发票（id + storedFileName），避免后台持有 @Model。
        let snapshots: [(id: UUID, storedFileName: String)] = invoices.map {
            ($0.id, $0.storedFileName)
        }

        DispatchQueue.global(qos: .userInitiated).async {
            // —— 后台：OCR，纯计算 ——
            var updates: [(id: UUID, parsed: ParsedInvoice)] = []
            for snap in snapshots {
                let url = dir.appendingPathComponent(snap.storedFileName)
                guard FileManager.default.fileExists(atPath: url.path),
                      let parsed = FapiaoParser.parse(pdf: url) else {
                    continue
                }
                updates.append((snap.id, parsed))
            }

            // —— 主线程：按 id 回写 @Model ——
            DispatchQueue.main.async {
                var count = 0
                for invoice in invoices {
                    guard let u = updates.first(where: { $0.id == invoice.id }) else { continue }
                    if mergeRecognition(into: invoice, from: u.parsed) { count += 1 }
                }
                completion(count)
            }
        }
    }

    /// 重识别写回：先纠正已经写错的购方，再补空字段，最后把截断的法定全称补全。
    /// 手改过的税号（与票面那个唯一销方税号不同）保持不动。
    @discardableResult
    static func mergeRecognition(into invoice: Invoice, from parsed: ParsedInvoice) -> Bool {
        var didChange = correctPersonalMisassignment(in: invoice, from: parsed)
        if fillMissingFields(in: invoice, from: parsed) { didChange = true }
        if extendTruncatedName(&invoice.buyerName, to: parsed.buyerName) { didChange = true }
        if extendTruncatedName(&invoice.sellerName, to: parsed.sellerName) { didChange = true }
        return didChange
    }

    /// 个人票曾把销方税号和销方名称写进购方。只有库里的税号仍等于票面那个唯一码时才清掉。
    private static func correctPersonalMisassignment(in invoice: Invoice,
                                                    from parsed: ParsedInvoice) -> Bool {
        guard let sole = parsed.soleSellerCode,
              let stored = invoice.buyerCode,
              EntityTitleMatcher.normalize(stored) == EntityTitleMatcher.normalize(sole)
        else { return false }

        invoice.buyerCode = nil
        if let seller = parsed.sellerName, !seller.isEmpty,
           invoice.sellerName?.isEmpty ?? true {
            invoice.sellerName = seller
        }
        if let buyer = invoice.buyerName, buyer == parsed.sellerName {
            invoice.buyerName = nil
        }
        return true
    }

    /// 旧解析停在「集团」或丢掉「分公司」时，新结果是原字符串的加长，则补全。
    private static func extendTruncatedName(_ stored: inout String?, to parsed: String?) -> Bool {
        guard let parsed,
              let current = stored?.trimmingCharacters(in: .whitespacesAndNewlines),
              !current.isEmpty,
              parsed.hasPrefix(current),
              parsed.count > current.count else { return false }
        let extra = parsed.dropFirst(current.count)
        let markers = ["有限公司", "有限责任公司", "股份有限公司", "分公司", "厂"]
        guard markers.contains(where: { extra.contains($0) }) else { return false }
        stored = parsed
        return true
    }

    /// 只把新识别结果写入空字段；返回是否实际补充了内容。
    @discardableResult
    static func fillMissingFields(in invoice: Invoice, from parsed: ParsedInvoice) -> Bool {
        var didChange = false
        if invoice.invoiceNumber?.isEmpty ?? true, let value = parsed.invoiceNumber {
            invoice.invoiceNumber = value
            didChange = true
        }
        if invoice.invoiceDate == nil, let value = parsed.date {
            invoice.invoiceDate = value
            didChange = true
        }
        if invoice.amount == nil, let value = parsed.amount {
            invoice.amount = value
            didChange = true
        }
        if invoice.buyerName?.isEmpty ?? true, let value = parsed.buyerName {
            invoice.buyerName = value
            didChange = true
        }
        if invoice.sellerName?.isEmpty ?? true, let value = parsed.sellerName {
            invoice.sellerName = value
            didChange = true
        }
        if invoice.itemName?.isEmpty ?? true, let value = parsed.itemName {
            invoice.itemName = value
            didChange = true
        }
        if invoice.buyerCode?.isEmpty ?? true, let value = parsed.buyerCode {
            invoice.buyerCode = value
            didChange = true
        }
        return didChange
    }
}

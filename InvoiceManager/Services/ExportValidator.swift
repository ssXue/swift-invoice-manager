import Foundation

/// 导出前的数据就绪校验：普通问题供 UI 提醒，阻断问题由导出流程拒绝。
enum ExportValidator {

    /// 单张发票的一项导出就绪问题。
    struct Issue {
        let invoice: Invoice
        let message: String
        let isBlocking: Bool
    }

    /// 校验结果。
    struct Report {
        /// 是否存在需提醒的问题。
        var hasIssues: Bool { !issues.isEmpty }
        /// 阻止报销包完整导出的问题。
        var blockingIssues: [Issue] { issues.filter(\.isBlocking) }
        var hasBlockingIssues: Bool { !blockingIssues.isEmpty }
        /// 可供 UI 定位到具体发票的结构化问题。
        var issues: [Issue]
        func issues(for invoice: Invoice) -> [Issue] {
            issues.filter { $0.invoice.id == invoice.id }
        }
        /// 兼容现有 UI 的逐项提示文本。
        var items: [String] {
            issues.map { issue in
                let number = issue.invoice.invoiceNumber?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let locator: String
                if let number, !number.isEmpty {
                    locator = "\(issue.invoice.originalFileName)（No.\(number)）"
                } else {
                    locator = issue.invoice.originalFileName
                }
                let level = issue.isBlocking ? "阻断" : "提醒"
                return "• [\(level)] \(locator)：\(issue.message)"
            }
        }
        /// 汇总提示文案。
        var message: String {
            hasIssues ? items.joined(separator: "\n") : ""
        }
    }

    /// 校验分组内发票（= 一条导出记录的全部发票）。
    static func validate(group: ReimburseGroup,
                         entities: [ReimburseEntitySnapshot] = []) -> Report {
        validate(invoices: Array(group.invoices), entities: entities)
    }

    /// 校验任意一批发票（直接导出流程用：圈选的票还没有归属任何记录）：
    /// - 金额为空（识别失败或确实无金额）
    /// - 金额为负（红冲发票，通常不该出现在正常报销里）
    /// - 发票号码缺失（无法核验真伪）
    /// - PDF 原件缺失（无法生成完整报销包，阻断）
    /// - 购方抬头与批次内其他发票不一致（多主体错放，软提醒）
    /// - 购方抬头未建档（可能是开错抬头/个人票，软提醒）
    ///
    /// 抬头两项均为软提醒：导出侧的口径是「告警但可越过」——
    /// 真实业务里个人票、跨主体代开等情形由人最终判断。
    static func validate(invoices: [Invoice],
                         entities: [ReimburseEntitySnapshot] = []) -> Report {
        var issues: [Issue] = []

        // 抬头一致性预计算：混合抬头时全批提醒，未建档逐票提醒。
        let snapshots = invoices.map {
            EntityTitleSnapshot(taxCode: $0.buyerCode, buyerName: $0.buyerName)
        }
        let entityIndex = EntityTitleMatcher.index(entities)
        let titleKeyCount = EntityTitleMatcher.distinctKeys(snapshots).count

        for (invoice, snapshot) in zip(invoices, snapshots) {
            if titleKeyCount > 1 {
                issues.append(Issue(invoice: invoice,
                                    message: "购方抬头不一致（本批共 \(titleKeyCount) 个抬头）",
                                    isBlocking: false))
            }
            if EntityTitleMatcher.resolve(snapshot, in: entityIndex) == nil {
                issues.append(Issue(invoice: invoice,
                                    message: "购方抬头未建档：\(Self.titleLabel(for: snapshot))",
                                    isBlocking: false))
            }
            if invoice.amount == nil || invoice.amount == 0 {
                issues.append(Issue(invoice: invoice,
                                    message: "金额为空或为 0",
                                    isBlocking: false))
            } else if let amount = invoice.amount, amount < 0 {
                issues.append(Issue(invoice: invoice,
                                    message: "金额为负（红冲）",
                                    isBlocking: false))
            }
            if (invoice.invoiceNumber ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append(Issue(invoice: invoice,
                                    message: "发票号码缺失",
                                    isBlocking: false))
            }
            let pdfURL = InvoiceFileStore.url(forStoredName: invoice.storedFileName)
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: pdfURL.path,
                                                        isDirectory: &isDirectory)
            if !exists || isDirectory.boolValue {
                issues.append(Issue(invoice: invoice,
                                    message: "PDF 原件缺失，无法生成完整报销包",
                                    isBlocking: true))
            }
        }
        return Report(issues: issues)
    }

    /// 未建档抬头的提示标签：名称（税号）/ 名称（无税号）/ 税号 / 无购方信息。
    private static func titleLabel(for snapshot: EntityTitleSnapshot) -> String {
        let name = snapshot.buyerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let code = EntityTitleMatcher.normalize(snapshot.taxCode)
        if !name.isEmpty {
            return code.map { "\(name)（\($0)）" } ?? "\(name)（无税号）"
        }
        return code ?? "无购方信息"
    }
}

import SwiftUI
import SwiftData
import AppKit
import UniformTypeIdentifiers

/// 淘宝对账页：淘宝订单 Excel × 发票库 → 逐笔核对“发票是否到位”。
/// 订单清单持久化在 JSON（TaobaoOrderStore），匹配结果由 TaobaoMatcher 现算：
/// 金额优先、店名次之、日期只做“开票不早于下单”的单向约束（规则详见其注释）。
struct TaobaoReconcileView: View {
    @Query(sort: \Invoice.createdAt, order: .reverse) private var invoices: [Invoice]

    @State private var snapshot: TaobaoOrderStore.Snapshot?
    @State private var result: TaobaoReconcileResult?
    @State private var filter: Filter = .all
    @State private var searchText = ""
    @State private var showImporter = false
    @State private var operationError: String?
    @State private var confirmClear = false
    @State private var correctingOrder: TaobaoOrder?

    enum Filter: String, CaseIterable, Identifiable {
        case all = "全部"
        case missing = "缺发票"
        var id: String { rawValue }
    }

    private static let xlsxType = UTType(
        importedAs: "public.openxmlformats-officedocument.spreadsheetml.sheet")

    private static let orderTimeFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()
    private static let invoiceDateFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static let importedAtFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()
    private static let exportDateFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
    private static let fileStampFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd"
        return f
    }()

    var body: some View {
        Group {
            if snapshot != nil, let result {
                content(result)
            } else {
                emptyState
            }
        }
        .navigationTitle("淘宝对账")
        .searchable(text: $searchText, prompt: "搜索订单号 / 店铺 / 商品")
        .toolbar { toolbarContent }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [Self.xlsxType]) { outcome in
            switch outcome {
            case .success(let url): importOrders(from: url)
            case .failure(let error): operationError = error.localizedDescription
            }
        }
        .alert(operationError?.alertTitle(fallback: "操作失败") ?? "操作失败",
               isPresented: Binding(
                get: { operationError != nil },
                set: { if !$0 { operationError = nil } })) {
            Button("好", role: .cancel) { operationError = nil }
        } message: {
            Text(operationError ?? "")
        }
        .alert("清除已导入的订单？", isPresented: $confirmClear) {
            Button("清除", role: .destructive) { clearOrders() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("不影响发票库。重新导入淘宝订单表即可恢复对账。")
        }
        .sheet(item: $correctingOrder) { order in
            AmountCorrectionSheet(
                order: order,
                originalPaid: snapshot?.orders.first { $0.orderID == order.orderID }?
                    .paidAmount.map { String(format: "¥%.2f", $0) } ?? "未识别",
                originalPaidValue:
                    snapshot?.orders.first { $0.orderID == order.orderID }?.paidAmount,
                effectivePaidText: order.paidAmount.map { String(format: "%.2f", $0) } ?? "",
                isCorrected: (snapshot?.amountOverrides[order.orderID] != nil),
                onApply: { applyAmountCorrection(order.orderID, $0) },
                onRestore: { clearAmountCorrection(order.orderID) }
            )
        }
        .task {
            if snapshot == nil { snapshot = TaobaoOrderStore.load() }
        }
        // 发票库变动（导入/编辑/删除）后自动重算；发票内容被编辑而数量不变时，
        // 用工具栏“重新对账”手动触发。
        .onChange(of: invoices.count) { _, _ in recompute() }
        .onChange(of: snapshot) { _, _ in recompute() }
    }

    // MARK: - 主内容

    private func content(_ result: TaobaoReconcileResult) -> some View {
        let rows = displayRows(result)
        return Group {
            if rows.isEmpty {
                Text(filter == .missing ? "没有需要追票的订单 🎉" : "没有符合条件的订单")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ordersTable(rows)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            headerSection(result)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !result.unmatchedInvoices.isEmpty {
                unmatchedSection(result)
            }
        }
    }

    /// 固定在列表上方的头部：来源、统计卡、筛选档（.searchable 的
    /// 搜索框在工具栏，与发票库/主体页的档位条共用 ScopeBar）。
    private func headerSection(_ result: TaobaoReconcileResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let snap = snapshot {
                Text("订单来源：\(snap.sourceFileName) · \(snap.orders.count) 笔 · 导入于 \(Self.importedAtFmt.string(from: snap.importedAt))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                statCard(icon: "cart.fill", title: "订单总数",
                         value: "\(result.matchesByOrderID.count) 笔", tint: .cyan)
                statCard(icon: "checkmark.circle.fill", title: "发票到位",
                         value: "\(result.matchedOrderCount) 笔", tint: .green)
                statCard(icon: "exclamationmark.circle.fill", title: "缺发票",
                         value: "\(result.missingOrderCount) 笔 · \(String(format: "¥%.2f", result.missingPaidTotal))",
                         tint: .red, emphasized: result.missingOrderCount > 0)
                statCard(icon: "doc.questionmark", title: "没对上",
                         value: "\(result.unmatchedInvoices.count) 张", tint: .orange)
            }

            ScopeBar(options: Filter.allCases,
                     selection: $filter,
                     title: { $0.rawValue },
                     count: { $0 == .missing
                         ? result.missingOrderCount
                         : result.matchesByOrderID.count })

            Text("按金额、日期、店铺自动对；小额不追票")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.bar)
    }

    // MARK: - 订单表（原生 Table：表头/列宽/排序原生，右键菜单挂在单元格上）

    private func ordersTable(_ rows: [RowModel]) -> some View {
        Table(rows) {
            TableColumn("状态") { row in
                menuCell(row) {
                    StatusBadge(row: row)
                }
            }
            .width(min: 56, ideal: 64)

            TableColumn(Text("下单时间")) { row in
                menuCell(row) {
                    Text(row.order.date.map(Self.orderTimeFmt.string) ?? "—")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .width(min: 84, ideal: 84)

            TableColumn("店铺") { row in
                menuCell(row) {
                    Text(row.order.shopName)
                        .font(.callout)
                        .lineLimit(1)
                }
            }
            .width(min: 96, ideal: 110)

            TableColumn("商品") { row in
                menuCell(row) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.order.items.first?.name ?? "—")
                            .font(.callout)
                            .lineLimit(1)
                        if row.order.items.count > 1 {
                            Text("等 \(row.order.items.count) 项商品")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            TableColumn(Text("实付")) { row in
                menuCell(row) {
                    PaidCell(row: row, onCorrect: { correctingOrder = row.order })
                }
            }
            .width(min: 84, ideal: 96)

            TableColumn("发票号") { row in
                menuCell(row) {
                    InvoiceCell(row: row)
                }
            }

            TableColumn("开票日期") { row in
                menuCell(row) {
                    Text(row.invoice?.invoiceDate.map(Self.invoiceDateFmt.string) ?? "—")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .width(min: 84, ideal: 84)

            TableColumn("方式") { row in
                menuCell(row) {
                    Text(row.kindText)
                        .font(.caption)
                        .foregroundStyle(row.match.kind == .combined
                                         ? Color.warningText : Color.secondary)
                }
            }
            .width(min: 44, ideal: 52)
        }
    }

    /// 每列单元格统一挂行级右键菜单：在任何列上右键都是同一组动作。
    @ViewBuilder
    private func menuCell<Content: View>(_ row: RowModel,
                                         @ViewBuilder content: () -> Content) -> some View {
        content()
            .contextMenu {
                Button {
                    correctingOrder = row.order
                } label: {
                    Label("修正金额…", systemImage: "pencil")
                }
                if row.isCorrected {
                    Button {
                        clearAmountCorrection(row.order.orderID)
                    } label: {
                        Label("撤销修正", systemImage: "arrow.uturn.backward")
                    }
                }
                Divider()
                Button {
                    copyText(row.order.orderID)
                } label: {
                    Label("拷贝订单号", systemImage: "doc.on.doc")
                }
                if let number = row.invoice?.invoiceNumber, !number.isEmpty {
                    Button {
                        copyText(number)
                    } label: {
                        Label("拷贝发票号", systemImage: "doc.on.doc")
                    }
                }
            }
    }

    /// 对账时拿号去淘宝/发票库比对的常用动作。
    private func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - 未匹配发票

    private func unmatchedSection(_ result: TaobaoReconcileResult) -> some View {
        DisclosureGroup {
            VStack(spacing: 0) {
                ForEach(Array(result.unmatchedInvoices.enumerated()), id: \.element.id) { i, inv in
                    HStack(spacing: 10) {
                        Text(inv.number ?? "号码未识别")
                            .font(.callout.monospacedDigit())
                            .lineLimit(1)
                        Spacer(minLength: 12)
                        Text("¥\(inv.amount ?? 0, specifier: "%.2f")")
                            .font(.callout.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(inv.sellerName ?? "销售方未识别")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(maxWidth: 220, alignment: .leading)
                        Text(inv.date.map(Self.invoiceDateFmt.string) ?? "—")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 84, alignment: .leading)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .contextMenu {
                        if let number = inv.number, !number.isEmpty {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(number, forType: .string)
                            } label: {
                                Label("拷贝发票号", systemImage: "doc.on.doc")
                            }
                        }
                    }
                    if i < result.unmatchedInvoices.count - 1 { Divider() }
                }
            }
            .padding(.vertical, 4)
        } label: {
            Label("没对上的发票（\(result.unmatchedInvoices.count) 张），可能来自别的渠道",
                  systemImage: "doc.questionmark")
                .font(.callout.weight(.medium))
        }
        // 固定在列表底部的收起式区块（safeAreaInset）。
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(0.72),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: - 空态

    private var emptyState: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle().fill(Color.green.opacity(0.1)).frame(width: 92, height: 92)
                Circle().stroke(Color.green.opacity(0.18), lineWidth: 1)
                    .frame(width: 112, height: 112)
                Image(systemName: "cart.fill")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(.green)
            }
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("导入淘宝订单表，核对发票是否到位")
                    .font(.title2.weight(.semibold))
                Text("在淘宝「已买到的宝贝」导出订单 Excel，导入后自动与发票库按金额、日期、店铺对账，找出还没开到发票的订单。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)
            }

            Button { showImporter = true } label: {
                Label("导入订单", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial,
                    in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 1)
        }
        .padding(24)
    }

    // MARK: - 工具栏

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { showImporter = true } label: {
                Label(snapshot == nil ? "导入订单" : "更新订单",
                      systemImage: "square.and.arrow.down")
            }
            Button { recompute() } label: {
                Label("重新对账", systemImage: "arrow.triangle.2.circlepath")
            }
            Button {
                if let result { exportMissing(result) }
            } label: {
                Label("导出清单", systemImage: "square.and.arrow.up")
            }
            .help("只列缺发票的订单")
            .disabled((result?.missingOrderCount ?? 0) == 0)
            Button(role: .destructive) { confirmClear = true } label: {
                Label("清除订单", systemImage: "trash")
            }
            .disabled(snapshot == nil)
        }
    }

    // MARK: - 数据装配

    fileprivate struct RowModel: Identifiable {
        /// 修正后金额的订单；原始实付另存 originalPaid 供「已修正」角标对照。
        let order: TaobaoOrder
        let originalPaid: Double?
        let match: TaobaoOrderMatch
        let invoice: Invoice?
        var id: String { order.orderID }
        var isMatched: Bool { match.matched }
        var isLowValue: Bool { !match.matched && match.lowValue }
        var isCorrected: Bool { order.paidAmount != originalPaid }
        var kindText: String {
            switch match.kind {
            case .combined: return "合开"
            case .single: return "单笔"
            case nil: return isMatched ? "单笔" : "—"
            }
        }
    }

    private func displayRows(_ result: TaobaoReconcileResult) -> [RowModel] {
        let orders = snapshot?.effectiveOrders ?? []
        let originals = Dictionary((snapshot?.orders ?? []).map {
            ($0.orderID, $0.paidAmount)
        }, uniquingKeysWith: { a, _ in a })
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return orders.compactMap { order -> RowModel? in
            let match = result.matchesByOrderID[order.orderID]
                ?? TaobaoOrderMatch(orderID: order.orderID, invoiceID: nil, kind: nil)
            // 低值已放行，不算需要追票的缺票。
            if filter == .missing, match.matched || match.lowValue { return nil }
            if !keyword.isEmpty {
                let haystack = order.orderID + " " + order.shopName + " "
                    + order.items.map(\.name).joined(separator: " ")
                if !haystack.localizedCaseInsensitiveContains(keyword) { return nil }
            }
            let invoice = match.invoiceID.flatMap { id in invoices.first { $0.id == id } }
            return RowModel(order: order, originalPaid: originals[order.orderID] ?? nil,
                            match: match, invoice: invoice)
        }
    }

    private func recompute() {
        let refs = invoices.map { inv in
            TaobaoInvoiceRef(id: inv.id, number: inv.invoiceNumber,
                             date: inv.invoiceDate, amount: inv.amount,
                             sellerName: inv.sellerName, itemName: inv.itemName)
        }
        result = TaobaoMatcher.reconcile(orders: snapshot?.effectiveOrders ?? [], invoices: refs)
    }

    // MARK: - 操作

    private func importOrders(from url: URL) {
        // 解析是纯 IO，放后台；状态写回主线程（与 ImportService 的线程口径一致）。
        // 跨导入保留仍存在的订单的金额修正（退费修正不该因重导丢失）。
        let preservedOverrides = snapshot?.amountOverrides ?? [:]
        DispatchQueue.global(qos: .userInitiated).async {
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                let orders = try TaobaoXlsxReader.readOrders(url: url)
                let validIDs = Set(orders.map(\.orderID))
                DispatchQueue.main.async {
                    let snap = TaobaoOrderStore.Snapshot(
                        sourceFileName: url.lastPathComponent,
                        importedAt: .now,
                        orders: orders,
                        amountOverrides: preservedOverrides.filter { validIDs.contains($0.key) }
                    )
                    do {
                        try TaobaoOrderStore.save(snap)
                        snapshot = snap
                    } catch {
                        operationError = "订单数据保存失败：\(error.localizedDescription)"
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    operationError = "订单表解析失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func clearOrders() {
        TaobaoOrderStore.clear()
        snapshot = nil
    }

    // MARK: - 金额修正（退费场景）

    /// 写入金额修正并持久化；修回导出表原值时视为清除修正。
    private func applyAmountCorrection(_ orderID: String, _ value: Double) {
        guard var snap = snapshot else { return }
        let original = snap.orders.first { $0.orderID == orderID }?.paidAmount
        if let original, original == value {
            snap.amountOverrides.removeValue(forKey: orderID)
        } else {
            snap.amountOverrides[orderID] = value
        }
        persistSnapshot(snap)
    }

    private func clearAmountCorrection(_ orderID: String) {
        guard var snap = snapshot,
              snap.amountOverrides.removeValue(forKey: orderID) != nil else { return }
        persistSnapshot(snap)
    }

    private func persistSnapshot(_ snap: TaobaoOrderStore.Snapshot) {
        do {
            try TaobaoOrderStore.save(snap)
            // 赋值触发 onChange(of: snapshot) 自动重算对账。
            snapshot = snap
        } catch {
            operationError = "金额修正保存失败：\(error.localizedDescription)"
        }
    }

    private func exportMissing(_ result: TaobaoReconcileResult) {
        let missing = (snapshot?.effectiveOrders ?? []).filter {
            guard let m = result.matchesByOrderID[$0.orderID] else { return true }
            return !m.matched && !m.lowValue
        }
        guard !missing.isEmpty else {
            operationError = "当前没有缺发票的订单。"
            return
        }
        let panel = NSSavePanel()
        panel.title = "导出清单"
        panel.nameFieldStringValue =
            "缺票清单_\(Self.fileStampFmt.string(from: .now)).xlsx"
        panel.allowedContentTypes = [Self.xlsxType]
        panel.canCreateDirectories = true
        presentSavePanel(panel) { url in
            guard let url else { return }

            let columns = ["订单号", "下单时间", "店铺", "商品", "实付金额", "运费"]
            let rows = missing.map { order -> XlsxWriter.Row in
                let itemSummary = order.items.first?.name ?? ""
                return XlsxWriter.Row(cells: [
                    order.orderID,
                    order.date.map(Self.exportDateFmt.string) ?? "",
                    order.shopName,
                    itemSummary,
                    order.paidAmount.map { String(format: "%.2f", $0) } ?? "",
                    String(format: "%.2f", order.freight)
                ])
            }
            do {
                try XlsxWriter.write(columns: columns, rows: rows, to: url)
            } catch {
                operationError = error.localizedDescription
                return
            }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    // MARK: - 小组件

    private func statCard(icon: String, title: String, value: String,
                          tint: Color, emphasized: Bool = false) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(0.13))
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.title3.weight(emphasized ? .bold : .semibold))
                    .monospacedDigit()
                    .foregroundStyle(emphasized ? tint : .primary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.74))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.055), lineWidth: 1)
        }
    }
}

// MARK: - 订单单元格（原生 Table 的列内容）

/// 状态徽章列。
private struct StatusBadge: View {
    let row: TaobaoReconcileView.RowModel

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: row.isMatched ? "checkmark.circle.fill"
                                            : row.isLowValue ? "minus.circle"
                                                             : "exclamationmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
            Text(row.isMatched ? "到位" : row.isLowValue ? "小额" : "缺票")
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(row.isMatched ? Color.green
                                       : row.isLowValue ? Color.secondary : Color.red)
    }
}

/// 实付列：只有需要追票的缺票才标红；低值放行按普通金额呈现。
/// 点击金额修正（悬停时给出可见线索）。
private struct PaidCell: View {
    let row: TaobaoReconcileView.RowModel
    let onCorrect: () -> Void
    @State private var isHovered = false

    var body: some View {
        let chase = !row.isMatched && !row.isLowValue
        return VStack(alignment: .trailing, spacing: 2) {
            Text(row.order.paidAmount.map { String(format: "¥%.2f", $0) } ?? "—")
                .font(.callout.monospacedDigit().weight(chase ? .bold : .regular))
                .foregroundStyle(chase ? Color.red : Color.primary)
            if row.isCorrected {
                Text("原 \(row.originalPaid.map { String(format: "¥%.2f", $0) } ?? "未识别")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text("点击修正金额")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .opacity(isHovered ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { onCorrect() }
        .help(row.isCorrected
              ? "实付已人工修正（原值见下方小字），点击可再次修正，右键可撤销"
              : "退费未体现在订单表？点击修正金额")
    }
}

/// 发票号列：号码 + 匹配到的销售方。
private struct InvoiceCell: View {
    let row: TaobaoReconcileView.RowModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.invoice?.invoiceNumber ?? (row.isMatched ? "号码未识别" : "—"))
                .font(.callout.monospacedDigit())
                .lineLimit(1)
                .truncationMode(.middle)
            if row.isMatched, let seller = row.invoice?.sellerName {
                Text(seller)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

// MARK: - 金额修正弹窗

/// 退费未体现在导出表时的人工修正：输入净额后对账自动重算。
/// 全额退费填 0（走低值放行）；修回原值即视为清除修正。
private struct AmountCorrectionSheet: View {
    let order: TaobaoOrder
    /// 导出表原始实付（展示对照）。
    let originalPaid: String
    /// 导出表原始实付数值（定滑块上限）。
    let originalPaidValue: Double?
    /// 当前生效金额（预填）。
    let effectivePaidText: String
    let isCorrected: Bool
    let onApply: (Double) -> Void
    let onRestore: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String = ""
    /// 滚轮锚点：滚轮位于 0 时输入框对应的数值；手输即重定锚并把滚轮回中。
    @State private var base: Double = 0
    /// 滚轮当前偏移（整元）。
    @State private var wheelDelta: Int = 0
    /// 滚轮可下调的整元跨度（保证能一路滚到 0）。
    @State private var wheelSpan: Int = 10
    /// 滚轮写文本 / 文本驱动滚轮回中，两向同步的抑环标记。
    @State private var wheelWriting = false
    @State private var recentering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("修正金额").font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                infoRow("订单号", order.orderID)
                infoRow("店铺", order.shopName)
                infoRow("商品", order.items.first?.name ?? "—")
                infoRow("原实付", originalPaid)
                infoRow("运费", String(format: "¥%.2f", order.freight))
            }
            .font(.callout)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            )

            // 滚轮与「标题+输入框+提示」整块并排：右侧 90pt 由左栏自身高度吸收，
            // 不再撑高弹窗、不与下方按钮行叠挤。
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("退费后的实付")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("例如 80.00", text: $text)
                        .textFieldStyle(.roundedBorder)
                        .font(.title3.monospacedDigit())
                    Text("全额退费填 0；净额不到 ¥1 不追票")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                // iOS 闹钟式纵向滚轮：+1/0/−1 表示相对输入框当前值的整元偏移。
                DeltaWheel(delta: $wheelDelta, span: wheelSpan)
                    .frame(width: 72, height: 90)
                    .clipped()
                    .accessibilityElement()
                    .accessibilityLabel("金额微调")
                    .accessibilityValue("偏移 \(wheelDelta) 元")
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment:
                            wheelDelta = min(wheelSpan, wheelDelta + 1)
                        case .decrement:
                            wheelDelta = max(-wheelSpan, wheelDelta - 1)
                        @unknown default:
                            break
                        }
                    }
            }

            HStack {
                if isCorrected {
                    Button("还原金额") {
                        onRestore()
                        dismiss()
                    }
                }
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("确认") {
                    if let v = parsed {
                        onApply(v)
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(parsed == nil)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear {
            text = effectivePaidText
            base = parsed ?? originalPaidValue ?? 0
            wheelSpan = max(10, Int(base.rounded(.up)))
        }
        // 滚轮 → 文本：整元偏移实时写入输入框（下限 0）。
        .onChange(of: wheelDelta) { _, _ in
            guard !recentering else { recentering = false; return }
            wheelWriting = true
            text = String(format: "%.2f", max(0, base + Double(wheelDelta)))
        }
        // 文本 → 滚轮：手输合法值即重定锚，滚轮回中（0 = 不偏移）。
        .onChange(of: text) { _, newValue in
            guard !wheelWriting else { wheelWriting = false; return }
            guard let v = TaobaoXlsxReader.parseAmount(newValue), v >= 0 else { return }
            base = v
            wheelSpan = max(wheelSpan, Int(v.rounded(.up)))
            if wheelDelta != 0 {
                recentering = true
                wheelDelta = 0
            }
        }
    }

    /// 复用订单表的金额解析（容忍 ￥ 前缀与千分位），负数视为非法。
    private var parsed: Double? {
        guard let v = TaobaoXlsxReader.parseAmount(text), v >= 0 else { return nil }
        return v
    }

    private func infoRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)
            Text(value)
                .monospacedDigit()
                .textSelection(.enabled)
        }
    }
}

// MARK: - 整元偏移滚轮（AppKit 自绘）

/// iOS 闹钟式纵向滚轮：行刻度 +1 / 0 / −1，表示相对锚点的整元偏移。
/// SwiftUI 的 viewAligned 吸附在 macOS 上对不齐、wheel Picker 又不存在，
/// 改用 NSView 自绘：行 v 恒画在「中心 + (position − v) × 行高」处，
/// position 静止时即选中值——居中由构造保证，不依赖任何吸附行为。
/// 拖拽、触控板/滚轮（含惯性）统一自管，静止后吸附到最近整元。
private struct DeltaWheel: NSViewRepresentable {
    @Binding var delta: Int
    /// 对称跨度（−span…+span），保证能一路滚到 −span。
    let span: Int

    func makeNSView(context: Context) -> WheelView {
        let v = WheelView()
        v.onDelta = { d in
            if d != delta { delta = d }
        }
        return v
    }

    func updateNSView(_ v: WheelView, context: Context) {
        v.span = span
        v.setDelta(delta)
    }

    final class WheelView: NSView {
        var onDelta: ((Int) -> Void)?

        var span: Int = 10 {
            didSet { if span != oldValue { needsDisplay = true } }
        }

        private let rowH: CGFloat = 30
        /// 连续行位（静止时恰为整值 = 当前选中）。
        private var position: Double = 0
        private var lastReported = 0
        private var snapTimer: Timer?
        private var animTimer: Timer?

        override var isFlipped: Bool { true }

        private var intPosition: Int { Int(position.rounded()) }

        /// 外部赋值（手输重定锚后滚轮回中）：滚动到目标行。
        func setDelta(_ v: Int) {
            snapTimer?.invalidate()
            guard v != intPosition else { return }
            animate(to: Double(v))
        }

        // —— 输入：拖拽 ——

        private var lastDragY: CGFloat?

        override func mouseDown(with event: NSEvent) {
            snapTimer?.invalidate()
            animTimer?.invalidate(); animTimer = nil
            lastDragY = convert(event.locationInWindow, from: nil).y
        }

        override func mouseDragged(with event: NSEvent) {
            guard let last = lastDragY else { return }
            let y = convert(event.locationInWindow, from: nil).y
            lastDragY = y
            // 向上拖 → y 减小（flipped 坐标）→ 行位增大，与闹钟一致。
            apply(position + Double((last - y) / rowH))
            reportIfChanged()
        }

        override func mouseUp(with event: NSEvent) {
            lastDragY = nil
            animate(to: Double(intPosition))
        }

        // —— 输入：触控板/滚轮 ——

        override func scrollWheel(with event: NSEvent) {
            animTimer?.invalidate(); animTimer = nil
            apply(position + Double(event.scrollingDeltaY / rowH))
            reportIfChanged()
            // 惯性期间事件持续到达；静默 0.15s 再吸附。
            snapTimer?.invalidate()
            snapTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) {
                [weak self] _ in
                guard let self else { return }
                self.animate(to: Double(self.intPosition))
            }
        }

        // —— 内部 ——

        private func apply(_ p: Double) {
            position = min(max(p, -Double(span)), Double(span))
            needsDisplay = true
        }

        private func reportIfChanged() {
            guard intPosition != lastReported else { return }
            lastReported = intPosition
            onDelta?(intPosition)
        }

        private func animate(to target: Double) {
            animTimer?.invalidate()
            let start = position
            let dist = target - start
            guard abs(dist) > 1e-4 else {
                apply(target)
                reportIfChanged()
                return
            }
            var step = 0
            let steps = min(14, max(4, Int(abs(dist)) * 2))
            animTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 90, repeats: true) {
                [weak self] t in
                guard let self else { t.invalidate(); return }
                step += 1
                let p = Double(step) / Double(steps)
                self.apply(start + dist * (1 - pow(1 - p, 3)))
                if step >= steps {
                    t.invalidate()
                    self.animTimer = nil
                    self.apply(target)
                    self.reportIfChanged()
                }
            }
        }

        // —— 绘制 ——

        override func draw(_ dirtyRect: NSRect) {
            NSColor.controlBackgroundColor.withAlphaComponent(0.4).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()

            let midY = bounds.midY
            let halfRows = Double(bounds.height / rowH / 2)
            let first = Int((position - halfRows).rounded(.down))
            let last = Int((position + halfRows).rounded(.up))
            for v in max(-span, first)...min(span, last) {
                let yCenter = midY + CGFloat(position - Double(v)) * rowH
                let dist = abs(position - Double(v))
                let alpha = max(0.25, 1 - dist * 0.3)
                let selected = v == intPosition
                let text = v > 0 ? "+\(v)" : "\(v)"
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(
                        ofSize: selected ? 15 : 14,
                        weight: selected ? .bold : .regular),
                    .foregroundColor: NSColor.labelColor.withAlphaComponent(alpha)
                ]
                let sz = (text as NSString).size(withAttributes: attrs)
                (text as NSString).draw(
                    at: NSPoint(x: bounds.midX - sz.width / 2, y: yCenter - sz.height / 2),
                    withAttributes: attrs)
            }

            // 选中行（视口中心）上下沿刻度线。
            NSColor.separatorColor.withAlphaComponent(0.6).setStroke()
            for y in [midY - rowH / 2, midY + rowH / 2] {
                let line = NSBezierPath()
                line.move(to: NSPoint(x: 5, y: y))
                line.line(to: NSPoint(x: bounds.width - 5, y: y))
                line.lineWidth = 1
                line.stroke()
            }
        }
    }
}

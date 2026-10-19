import SwiftUI
import SwiftData

/// 中栏：单个报销主体视图 —— 日常主工作区。
/// 档位「未报销」= 该主体下还没进任何报销记录的发票；圈选后「导出」
/// 一步完成：导出成功自动生成记录，无需先建批次（无二次归集）。
struct EntityWorkspaceView: View {
    let entity: ReimburseEntity
    @Binding var selectedInvoice: Invoice?
    @Binding var selectedInvoiceCount: Int
    @Binding var searchText: String
    @Binding var processingMessage: String?

    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \Invoice.createdAt, order: .reverse) private var allInvoices: [Invoice]

    private enum Scope: String, CaseIterable, Identifiable {
        case unreimbursed
        case all

        var id: String { title }

        var title: String {
            switch self {
            case .unreimbursed: return "未报销"
            case .all: return "全部"
            }
        }
    }

    @State private var scope: Scope = .unreimbursed

    @State private var selectedInvoiceIDs: Set<UUID> = []
    @State private var operationError: String?
    @State private var pendingDeleteInvoice: Invoice?
    /// 批量删除待确认清单；非空时弹确认。
    @State private var pendingDeleteInvoices: [Invoice] = []
    /// 发票列表焦点：切入主体视图时自动接管，方向键立即可用
    /// （否则焦点留在侧栏，onKeyPress 收不到事件）。
    @FocusState private var listFocused: Bool

    // MARK: - 数据切片

    /// 该主体的全部发票（派生归属：与全局口径一致，按票面税号实时匹配）。
    private var entityInvoices: [Invoice] {
        guard let key = EntityTitleMatcher.normalize(entity.taxCode) else { return [] }
        return allInvoices.filter {
            EntityTitleMatcher.normalize($0.buyerCode) == key
        }
    }

    private var unreimbursed: [Invoice] {
        entityInvoices.filter { $0.group == nil }
    }

    private var invoices: [Invoice] {
        let source = scope == .unreimbursed ? unreimbursed : entityInvoices
        guard !searchText.isEmpty else { return source }
        return source.filter {
            [($0.invoiceNumber ?? ""), ($0.sellerName ?? ""),
             ($0.itemName ?? ""), ($0.buyerName ?? ""),
             $0.originalFileName, ($0.group?.title ?? "未报销")]
                .contains { $0.localizedCaseInsensitiveContains(searchText) }
        }
    }

    private var selectedInvoices: [Invoice] {
        allInvoices.filter { selectedInvoiceIDs.contains($0.id) }
    }

    /// 直接导出可用：选中非空且全部未进记录（已进记录的票要重报，去记录页处理）。
    private var canDirectExport: Bool {
        !selectedInvoices.isEmpty
            && selectedInvoices.allSatisfy { $0.group == nil }
            && processingMessage == nil
    }

    /// 批量删除可用：不含已报销记录内的票（终态锁定，与发票库同一守卫）。
    private var canBatchDelete: Bool {
        !selectedInvoices.isEmpty
            && selectedInvoices.allSatisfy { $0.group?.status != .reimbursed }
    }

    /// 批量栏锁定原因：已报销禁删；已进记录禁导出（仍可删）。
    private var batchLockLabel: String? {
        if !canBatchDelete { return "包含已报销发票" }
        if !canDirectExport { return "含已报过的发票" }
        return nil
    }

    /// 导出记录标题预填：主体名-YYYY年M月报销。
    private var exportTitlePreset: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月"
        return "\(entity.name)-\(f.string(from: .now))报销"
    }

    private var totalAmount: Double {
        entityInvoices.compactMap(\.amount).filter { $0 > 0 }.reduce(0, +)
    }

    private var displayedAmount: Double {
        invoices.reduce(0) { $0 + ($1.amount ?? 0) }
    }

    var body: some View {
        let content = AnyView(invoiceList)
        return content
    }

    /// 发票列表（顶部主体卡 + 明细行 + 全部交互修饰）。
    /// 单独成 computed：整链过长会触发表达式类型检查超时（同 InvoiceListView 的 AnyView 拆法）。
    private var invoiceList: some View {
        List(selection: $selectedInvoiceIDs) {
            EntityHeaderCard(
                entity: entity,
                invoiceCount: entityInvoices.count,
                unreimbursedCount: unreimbursed.count,
                totalAmount: totalAmount
            )
            .selectionDisabled()
            .listRowInsets(EdgeInsets(
                top: 10, leading: 12, bottom: 8, trailing: 12
            ))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            if !invoices.isEmpty {
                HStack {
                    Text(scope == .unreimbursed ? "未报销发票" : "全部发票")
                        .font(.headline)
                    Text("\(invoices.count) 张")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .selectionDisabled()
                .listRowInsets(EdgeInsets(
                    top: 5, leading: 16, bottom: 3, trailing: 16
                ))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }

            ForEach(invoices) { invoice in
                InvoiceRow(invoice: invoice,
                           issueCount: 0,
                           hasBlockingIssue: false,
                           showsAssignment: true,
                           entityName: entity.name,
                           isSelected: selectedInvoiceIDs.contains(invoice.id),
                           showsEntityBadge: false)
                    .tag(invoice.id)
                    .contextMenu { invoiceMenu(for: invoice) }
                    .listRowInsets(EdgeInsets(
                        top: 5, leading: 10, bottom: 5, trailing: 10
                    ))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .focused($listFocused)
        .arrowKeySelection(invoices: invoices, selection: $selectedInvoiceIDs)
        .background {
            LinearGradient(
                colors: [
                    Color.accentColor.opacity(0.045),
                    Color.purple.opacity(0.025),
                    Color.clear
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .safeAreaInset(edge: .top, spacing: 0) { scopeBar }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !selectedInvoiceIDs.isEmpty {
                batchActionBar
                    .transition(batchBarTransition)
            }
        }
        .overlay {
            emptyState
        }
        .navigationTitle(entity.name)
        .navigationSubtitle("\(invoices.count) 张 · ¥\(String(format: "%.2f", displayedAmount))")
        .animation(reduceMotion ? nil : .snappy(duration: 0.25, extraBounce: 0),
                   value: selectedInvoiceIDs.isEmpty)
        .onChange(of: selectedInvoiceIDs) { _, ids in
            selectedInvoiceCount = ids.count
            selectedInvoice = ids.count == 1
                ? allInvoices.first { ids.contains($0.id) }
                : nil
        }
        .onChange(of: entity.id) { _, _ in
            clearSelection()
        }
        .onAppear {
            // 切入即接管焦点：不点列表也能直接 ↑/↓ 浏览发票。
            listFocused = true
        }
        .alert(operationError?.alertTitle(fallback: "操作失败") ?? "操作失败", isPresented: Binding(
            get: { operationError != nil },
            set: { if !$0 { operationError = nil } })) {
            Button("好", role: .cancel) { operationError = nil }
        } message: {
            Text(operationError ?? "")
        }
        .alert("删除发票？",
               isPresented: Binding(
                get: { pendingDeleteInvoice != nil },
                set: { if !$0 { pendingDeleteInvoice = nil } }),
               presenting: pendingDeleteInvoice) { invoice in
            Button("删除", role: .destructive) {
                pendingDeleteInvoice = nil
                delete(invoice)
            }
            Button("取消", role: .cancel) { pendingDeleteInvoice = nil }
        } message: { invoice in
            Text("将删除“\(invoice.originalFileName)”。PDF 原件会移到系统废纸篓。")
        }
        .alert("删除发票？",
               isPresented: Binding(
                get: { !pendingDeleteInvoices.isEmpty },
                set: { if !$0 { pendingDeleteInvoices = [] } })) {
            Button("删除 \(pendingDeleteInvoices.count) 张", role: .destructive) {
                let invoices = pendingDeleteInvoices
                pendingDeleteInvoices = []
                deleteInvoices(invoices)
            }
            Button("取消", role: .cancel) { pendingDeleteInvoices = [] }
        } message: {
            Text("将删除 \(pendingDeleteInvoices.count) 张发票。PDF 原件会移到系统废纸篓。"
                 + exportedRecordDeleteNote(for: pendingDeleteInvoices))
        }
    }

    // MARK: - 顶部档位栏

    /// 顶部档位栏：与发票库筛选栏同一组件（ScopeBar）。
    private var scopeBar: some View {
        HStack(spacing: 8) {
            ScopeBar(options: Scope.allCases,
                     selection: $scope,
                     title: { $0.title },
                     count: { $0 == .unreimbursed ? unreimbursed.count : nil })

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
    }

    // MARK: - 批量操作栏

    private var batchActionBar: some View {
        BatchBar(count: selectedInvoiceIDs.count,
                 lockLabel: batchLockLabel,
                 onClear: clearSelection) {
            DirectExportButton(invoices: canDirectExport ? selectedInvoices : [],
                               defaultTitle: exportTitlePreset,
                               processingMessage: $processingMessage) { success in
                if success { clearSelection() }
            }
            .disabled(!canDirectExport)

            Button(role: .destructive) {
                pendingDeleteInvoices = selectedInvoices
            } label: {
                Label("删除", systemImage: "trash")
            }
            .buttonStyle(.bordered)
            .disabled(!canBatchDelete || processingMessage != nil)
            .help("删发票，PDF 进废纸篓")
        }
    }

    @ViewBuilder
    private func invoiceMenu(for invoice: Invoice) -> some View {
        Button("删除", role: .destructive) { pendingDeleteInvoice = invoice }
            .disabled(invoice.group?.status == .reimbursed || processingMessage != nil)
    }

    // MARK: - 空状态

    @ViewBuilder
    private var emptyState: some View {
        if invoices.isEmpty {
            if !searchText.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else if scope == .unreimbursed {
                ContentUnavailableView(
                    "都报完了",
                    systemImage: "checkmark.seal.fill",
                    description: Text("\(entityInvoices.count) 张都在报销记录里；新票会出现在这里")
                )
            } else {
                ContentUnavailableView(
                    "还没有发票",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("税号一致的发票会自动出现在这里")
                )
            }
        }
    }

    // MARK: - 数据操作（沿用 InvoiceListView 的保存纪律）


    private func delete(_ invoice: Invoice) {
        guard processingMessage == nil,
              invoice.group?.status != .reimbursed else { return }
        let storedName = invoice.storedFileName
        do {
            try context.save()
            if invoice.group?.status == .exported {
                invoice.group?.status = .pending
            }
            context.delete(invoice)
            try context.save()
            withAnimation(feedbackAnimation) {
                selectedInvoiceIDs.remove(invoice.id)
                if selectedInvoice == invoice {
                    selectedInvoice = nil
                    selectedInvoiceCount = selectedInvoiceIDs.count
                }
            }
        } catch {
            context.rollback()
            operationError = "删除失败：\(error.localizedDescription)"
            return
        }
        do {
            try InvoiceFileStore.moveToTrash(storedName: storedName)
        } catch {
            operationError = "发票记录已删除，但 PDF 未能移入废纸篓；原件仍保留在应用存储中。"
        }
    }

    /// 批量删除：口径与发票库 deleteInvoices 一致——已报销记录内的票不可删；
    /// 删除涉及已导出记录时记录退回未导出（旧导出包失效）；记录删除后 PDF 移
    /// 废纸篓，移废纸篓失败仅提示（记录已删，不回滚）。
    private func deleteInvoices(_ invoices: [Invoice]) {
        guard processingMessage == nil,
              !invoices.isEmpty,
              invoices.allSatisfy({ $0.group?.status != .reimbursed }) else { return }
        let storedNames = invoices.map(\.storedFileName)
        do {
            try context.save()
            for invoice in invoices where invoice.group?.status == .exported {
                invoice.group?.status = .pending
            }
            for invoice in invoices {
                context.delete(invoice)
            }
            try context.save()
            withAnimation(feedbackAnimation) {
                for invoice in invoices {
                    selectedInvoiceIDs.remove(invoice.id)
                }
                if let sel = selectedInvoice,
                   invoices.contains(where: { $0.id == sel.id }) {
                    selectedInvoice = nil
                }
                selectedInvoiceCount = selectedInvoiceIDs.count
            }
        } catch {
            context.rollback()
            operationError = "批量删除失败：\(error.localizedDescription)"
            return
        }
        var trashFailures = 0
        for name in storedNames {
            do {
                try InvoiceFileStore.moveToTrash(storedName: name)
            } catch {
                trashFailures += 1
            }
        }
        if trashFailures > 0 {
            operationError = "已删除 \(invoices.count) 张发票记录，但有 \(trashFailures) 份 PDF 未能移入废纸篓；原件仍保留在应用存储中。"
        }
    }

    private func clearSelection() {
        withAnimation(feedbackAnimation) {
            selectedInvoiceIDs.removeAll()
            selectedInvoice = nil
            selectedInvoiceCount = 0
        }
    }



    private var feedbackAnimation: Animation? {
        reduceMotion ? nil : .snappy(duration: 0.25, extraBounce: 0)
    }

    private var batchBarTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .move(edge: .bottom).combined(with: .opacity)
    }

}

/// 主体视图顶部卡片：名称、税号、覆盖统计。
private struct EntityHeaderCard: View {
    let entity: ReimburseEntity
    let invoiceCount: Int
    let unreimbursedCount: Int
    let totalAmount: Double

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LinearGradient.brand)

            GeometryReader { proxy in
                Circle()
                    .fill(Color.white.opacity(0.11))
                    .frame(width: 230, height: 230)
                    .blur(radius: 36)
                    .offset(x: proxy.size.width - 135, y: -125)
                Circle()
                    .fill(Color.purple.opacity(0.22))
                    .frame(width: 150, height: 150)
                    .blur(radius: 34)
                    .offset(x: proxy.size.width * 0.43, y: 92)
                Image(systemName: "building.2.fill")
                    .font(.system(size: 120, weight: .bold))
                    .foregroundStyle(.white.opacity(0.055))
                    .rotationEffect(.degrees(-10))
                    .position(x: max(0, proxy.size.width - 78),
                              y: proxy.size.height / 2)
            }
            .allowsHitTesting(false)

            HStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("报销主体", systemImage: "sparkles")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.9))
                    Text(entity.name)
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(entity.taxCode ?? "没填税号，不自动归类")
                        .font(.caption.monospaced())
                        .foregroundStyle(.white.opacity(0.78))
                    HStack(spacing: 7) {
                        chip(icon: "doc.text.fill", text: "\(invoiceCount) 张发票")
                        chip(icon: unreimbursedCount == 0
                             ? "checkmark.circle.fill" : "paperplane.fill",
                             text: unreimbursedCount == 0
                             ? "都报完了" : "\(unreimbursedCount) 张待报销")
                    }
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 6) {
                    Text("¥\(totalAmount, specifier: "%.2f")")
                        .font(.heroAmount)
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .contentTransition(.numericText(value: totalAmount))
                    Text("累计金额")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .padding(18)
            .frame(minWidth: 480, minHeight: 158, alignment: .leading)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.2), lineWidth: 1)
        }
        .shadow(color: Color.blue.opacity(0.18), radius: 6, y: 2)
        .accessibilityElement(children: .contain)
    }

    private func chip(icon: String, text: String) -> some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.11), in: Capsule())
            .overlay {
                Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1)
            }
    }
}

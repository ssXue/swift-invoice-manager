import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import AppKit

/// 中栏：全局发票库，或选中分组下的发票列表。
struct InvoiceListView: View {
    let group: ReimburseGroup?
    let isLibrary: Bool
    @Binding var selectedInvoice: Invoice?
    @Binding var selectedInvoiceCount: Int
    @Binding var searchText: String
    /// 发票库筛选档位。由上层 InvoiceWorkspaceView 持有：
    /// 侧栏「待建档」行要直达该档（工作区写入），列表内部切换走同一绑定。
    @Binding var libraryFilter: LibraryFilter
    @Binding var processingMessage: String?
    /// 导入过程面板状态（外壳持有并挂载）：手动导入/手动同步全程展示，
    /// 走 ImportService / WatchFolderSyncService 的进度回调更新。
    @Binding var importPanel: ImportPanelState?
    let onExportPackage: (ReimburseGroup) -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \Invoice.createdAt, order: .reverse) private var allInvoices: [Invoice]
    @Query(sort: \ReimburseGroup.createdAt, order: .reverse) private var groups: [ReimburseGroup]
    @Query(sort: \ReimburseEntity.createdAt) private var entities: [ReimburseEntity]
    @State private var showImporter = false
    @State private var showWatchSettings = false
    @State private var showEntityManager = false
    @State private var selectedInvoiceIDs: Set<UUID> = []
    @State private var isDropTarget = false
    @State private var operationError: String?
    @State private var assignmentMessage: String?
    @State private var pendingDeleteInvoice: Invoice?
    /// 批量删除待确认清单；非空时弹确认。
    @State private var pendingDeleteInvoices: [Invoice] = []
    @State private var showReadiness = false
    /// 快速建档草稿：从「待建档」卡片或发票右键发起，预填票面抬头。
    @State private var quickDraft: EntityDraft?
    /// 发票列表焦点：切入视图时自动接管，方向键立即可用。
    @FocusState private var listFocused: Bool
    /// 导出前的金额校验警告文案；非空时弹确认，用户确认后才真正导出。
    @State private var exportWarning: String?
    /// 待执行的导出动作（校验通过或用户确认后执行）。
    @State private var pendingExport: (() -> Void)?

    // MARK: - 主体派生归属（票面税号 ↔ 主体清单，实时匹配不存储）

    /// 主体索引（规范化税号 → 主体），行徽章/过滤/分组共用。
    private var entityIndex: [String: ReimburseEntitySnapshot] {
        EntityTitleMatcher.index(entities.map(\.snapshot))
    }

    private var entitySnapshots: [ReimburseEntitySnapshot] {
        entities.map(\.snapshot)
    }

    /// 主体维度未归属（待建档）的发票：无税号或税号未命中任何主体。
    private var unmatchedInvoices: [Invoice] {
        let index = entityIndex
        return allInvoices.filter {
            EntityTitleMatcher.resolve($0.titleSnapshot, in: index) == nil
        }
    }

    /// 待建档抬头分组（供队列卡片展示）。
    private var unmatchedTitleGroups: [UnmatchedTitleGroup] {
        EntityTitleMatcher.unmatchedGroups(allInvoices.map(\.titleSnapshot),
                                           index: entityIndex)
    }

    private func entityName(for invoice: Invoice) -> String? {
        EntityTitleMatcher.resolve(invoice.titleSnapshot, in: entityIndex)?.name
    }

    private var invoices: [Invoice] {
        let source: [Invoice]
        if isLibrary {
            switch libraryFilter {
            case .overview:
                source = searchText.isEmpty
                    ? Array(allInvoices.prefix(8))
                    : allInvoices
            case .unassigned:
                source = allInvoices.filter { $0.group == nil }
            case .unmatched:
                source = unmatchedInvoices
            case .all:
                source = allInvoices
            }
        } else {
            source = group?.invoices.sorted { $0.createdAt > $1.createdAt } ?? []
        }
        guard !searchText.isEmpty else { return source }
        return source.filter {
            [($0.invoiceNumber ?? ""), ($0.buyerName ?? ""),
             ($0.sellerName ?? ""), ($0.itemName ?? ""),
             $0.originalFileName, ($0.group?.title ?? "未报销")]
                .contains { $0.localizedCaseInsensitiveContains(searchText) }
        }
    }

    private var selectedInvoices: [Invoice] {
        allInvoices.filter { selectedInvoiceIDs.contains($0.id) }
    }

    private var subtitleInvoices: [Invoice] {
        isLibrary && libraryFilter == .overview && searchText.isEmpty
            ? allInvoices
            : invoices
    }

    private var selectionScope: String {
        "\(isLibrary)|\(group?.id.uuidString ?? "-")|\(libraryFilter.rawValue)|\(searchText)"
    }

    private var canReassignSelection: Bool {
        !selectedInvoices.isEmpty
            && selectedInvoices.allSatisfy { $0.group?.status != .reimbursed }
    }

    /// 直接导出可用：选中全部未进记录（已进记录的票重报走记录页）。
    private var canDirectExport: Bool {
        !selectedInvoices.isEmpty
            && selectedInvoices.allSatisfy { $0.group == nil }
            && processingMessage == nil
    }

    /// 发票库直接导出的标题预填（无主体上下文，只带月份）。
    private var directExportTitlePreset: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月"
        return "\(f.string(from: .now))报销"
    }

    private var navigationSubtitle: String {
        let amount = subtitleInvoices.reduce(0) { $0 + ($1.amount ?? 0) }
        return "\(subtitleInvoices.count) 张 · ¥\(String(format: "%.2f", amount))"
    }

    var body: some View {
        let report = group.map { ExportValidator.validate(group: $0, entities: entitySnapshots) }
        let showsOverview = isLibrary
            && libraryFilter == .overview
            && searchText.isEmpty
        let showsUnmatchedHeader = isLibrary
            && libraryFilter == .unmatched
            && searchText.isEmpty
        let content = AnyView(Group {
            if isLibrary || group != nil {
                List(selection: $selectedInvoiceIDs) {
                    if showsOverview {
                        LibraryOverviewCard(
                            filter: $libraryFilter,
                            totalCount: allInvoices.count,
                            unassignedCount: unassignedCount,
                            groupCount: groups.count,
                            totalAmount: libraryTotalAmount,
                            canImport: canImport,
                            onImport: { showImporter = true }
                        )
                        .selectionDisabled()
                        .listRowInsets(EdgeInsets(
                            top: 10, leading: 12, bottom: 8, trailing: 12
                        ))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                        if !allInvoices.isEmpty {
                            HStack {
                                Text("最近导入")
                                    .font(.headline)
                                Text("最近 \(invoices.count) 张")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("查看全部") {
                                    setLibraryFilter(.all)
                                }
                                .buttonStyle(.borderless)
                            }
                            .selectionDisabled()
                            .listRowInsets(EdgeInsets(
                                top: 5, leading: 16, bottom: 3, trailing: 16
                            ))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        }
                    }

                    // 待建档抬头队列：每个未知抬头一行，建档后派生归属立即生效。
                    if showsUnmatchedHeader {
                        if unmatchedTitleGroups.isEmpty {
                            Label("都建好档了", systemImage: "checkmark.seal.fill")
                                .font(.headline.weight(.medium))
                                .foregroundStyle(.secondary)
                                .selectionDisabled()
                                .listRowInsets(EdgeInsets(
                                    top: 10, leading: 16, bottom: 3, trailing: 16
                                ))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        } else {
                            HStack {
                                Text("待建档")
                                    .font(.headline)
                                Text("\(unmatchedTitleGroups.count) 个 · \(unmatchedInvoices.count) 张发票")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .selectionDisabled()
                            .listRowInsets(EdgeInsets(
                                top: 10, leading: 16, bottom: 3, trailing: 16
                            ))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)

                            ForEach(unmatchedTitleGroups) { titleGroup in
                                UnmatchedTitleCard(titleGroup: titleGroup) {
                                    quickDraft = EntityDraft(
                                        name: titleGroup.buyerName ?? "",
                                        taxCode: titleGroup.key ?? ""
                                    )
                                }
                                .selectionDisabled()
                                .listRowInsets(EdgeInsets(
                                    top: 4, leading: 12, bottom: 4, trailing: 12
                                ))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                            }
                        }
                    }

                    if let group, !isLibrary, searchText.isEmpty {
                        GroupOverviewCard(
                            group: group,
                            report: report ?? ExportValidator.validate(group: group, entities: entitySnapshots),
                            canExport: !group.invoices.isEmpty
                                && processingMessage == nil,
                            onExport: { onExportPackage(group) },
                            onShowReadiness: { showReadiness = true }
                        )
                        .selectionDisabled()
                        .listRowInsets(EdgeInsets(
                            top: 10, leading: 12, bottom: 8, trailing: 12
                        ))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                        if !group.invoices.isEmpty {
                            HStack {
                                Text("发票清单")
                                    .font(.headline)
                                Text("\(group.invoices.count) 张")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(group.status.displayName)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(group.status.color)
                            }
                            .selectionDisabled()
                            .listRowInsets(EdgeInsets(
                                top: 5, leading: 16, bottom: 3, trailing: 16
                            ))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        }
                    }

                    ForEach(invoices) { invoice in
                        let issues = report?.issues(for: invoice) ?? []
                        InvoiceRow(invoice: invoice,
                                   issueCount: issues.count,
                                   hasBlockingIssue: issues.contains(where: \.isBlocking),
                                   showsAssignment: isLibrary,
                                   entityName: entityName(for: invoice),
                                   isSelected: selectedInvoiceIDs.contains(invoice.id))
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
                .toolbar {
                    ToolbarItemGroup(placement: .secondaryAction) {
                        Button {
                            showImporter = true
                        } label: {
                            Label("导入发票", systemImage: "tray.and.arrow.down")
                        }
                        .disabled(!canImport)
                        .keyboardShortcut("i", modifiers: .command)
                        .help("选择要导入的 PDF（⌘I）")

                        // 自动导入相关只在发票库提供：同步结果固定进「未报销」，
                        // 出现在分组页会造成“导入却看不到”的困惑。
                        if isLibrary {
                            Button {
                                syncWatchFolder()
                            } label: {
                                Label("立即同步",
                                      systemImage: "arrow.triangle.2.circlepath")
                            }
                            .disabled(processingMessage != nil
                                      || WatchFolderConfig.folderURL == nil)
                            .help("扫一遍文件夹，导入新发票")

                            Button {
                                showWatchSettings = true
                            } label: {
                                Label("自动导入…",
                                      systemImage: "folder.badge.gearshape")
                            }
                        }

                        if let group {
                            Button {
                                exportExcel()
                            } label: {
                                Label("导出 Excel", systemImage: "tablecells.badge.ellipsis")
                            }
                            .disabled(group.invoices.isEmpty
                                      || processingMessage != nil)
                        }
                    }
                    if let group {
                        ToolbarItem(placement: .primaryAction) {
                            Button {
                                onExportPackage(group)
                            } label: {
                                Label("导出", systemImage: "archivebox")
                            }
                            .disabled(group.invoices.isEmpty || processingMessage != nil)
                            .keyboardShortcut("e", modifiers: .command)
                            .help("打包 Excel 和 PDF（⌘E）")
                        }
                    }
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if isLibrary {
                        libraryHeader
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !selectedInvoiceIDs.isEmpty {
                        batchActionBar
                            .transition(batchBarTransition)
                    }
                }
                .overlay {
                    emptyState
                }
                .overlay(alignment: .top) {
                    if let assignmentMessage {
                        assignmentBanner(assignmentMessage)
                            .transition(feedbackTransition)
                            .padding(.top, 12)
                    }
                }
                .overlay {
                    if isDropTarget {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.accentColor.opacity(0.06))
                            .overlay {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(Color.accentColor, style: StrokeStyle(
                                        lineWidth: 2, dash: [8, 6]
                                    ))
                            }
                            .overlay {
                                VStack(spacing: 10) {
                                    Image(systemName: "arrow.down.doc.fill")
                                        .font(.system(size: 34, weight: .medium))
                                        .foregroundStyle(.tint)
                                    Text("松开以导入 PDF")
                                        .font(.headline)
                                    Text(isLibrary ? "发票会先进入发票库" : "发票直接进这份记录")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(24)
                                .background(.ultraThinMaterial,
                                            in: RoundedRectangle(
                                                cornerRadius: 16,
                                                style: .continuous
                                            ))
                                .shadow(color: .black.opacity(0.1), radius: 18, y: 6)
                            }
                            .padding(8)
                            .allowsHitTesting(false)
                            .transition(reduceMotion
                                ? .opacity
                                : .scale(scale: 0.98).combined(with: .opacity))
                    }
                }
            } else {
                ContentUnavailableView("未选择记录",
                                       systemImage: "sidebar.left",
                                       description: Text("在左侧选择一份报销记录"))
            }
        })
        // 链过长会触发表达式类型检查超时：拆成两段（同 AnyView 拆法）。
        let interactive = content
        .navigationTitle(isLibrary ? "发票库" : (group?.title ?? "发票"))
        .navigationSubtitle(navigationSubtitle)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25, extraBounce: 0),
                   value: selectedInvoiceIDs.isEmpty)
        .animation(reduceMotion ? nil : .smooth(duration: 0.14),
                   value: isDropTarget)
        .animation(feedbackAnimation, value: assignmentMessage != nil)
        .onChange(of: selectedInvoiceIDs) { _, ids in
            selectedInvoiceCount = ids.count
            selectedInvoice = ids.count == 1
                ? allInvoices.first { ids.contains($0.id) }
                : nil
        }
        .onChange(of: selectionScope) { _, _ in
            clearSelection()
        }
        .onReceive(NotificationCenter.default.publisher(for: .openImporter)) { _ in
            // 菜单栏「文件 › 导入发票…」：工作区已先切到发票库再广播。
            if canImport { showImporter = true }
        }
        .onChange(of: group?.id) { _, _ in
            selectSoleProjectInvoiceIfNeeded()
        }
        .onAppear {
            selectSoleProjectInvoiceIfNeeded()
            // 切入即接管焦点：不点列表也能直接 ↑/↓ 浏览发票。
            listFocused = true
        }
        return interactive
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.pdf],
                      allowsMultipleSelection: true) { handleImport($0) }
        .sheet(isPresented: $showReadiness) {
            if let group {
                readinessSheet(for: group)
            }
        }
        .sheet(isPresented: $showWatchSettings) {
            WatchFolderSettingsView {
                // 先关设置弹窗再同步，让导入过程面板（窗口级）可见。
                showWatchSettings = false
                syncWatchFolder()
            }
        }
        .sheet(isPresented: $showEntityManager) {
            EntityManagementView()
        }
        .sheet(item: $quickDraft) { draft in
            EntityEditSheet(draft: draft) { name, taxCode in
                createEntity(name: name, taxCode: taxCode)
            }
        }
        .alert(operationError?.alertTitle(fallback: "操作失败") ?? "操作失败",
               isPresented: Binding(
                get: { operationError != nil }, set: { if !$0 { operationError = nil } })) {
            Button("好", role: .cancel) { operationError = nil }
        } message: {
            Text(operationError ?? "")
        }
        .alert("导出提醒", isPresented: Binding(
            get: { exportWarning != nil }, set: { if !$0 { pendingExport = nil; exportWarning = nil } })) {
            Button("仍要导出") {
                let action = pendingExport
                pendingExport = nil
                exportWarning = nil
                action?()
            }
            Button("取消", role: .cancel) {
                pendingExport = nil
                exportWarning = nil
            }
        } message: {
            Text(exportWarning ?? "")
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
            Text("将删除“\(invoice.originalFileName)”。PDF 原件会移到系统废纸篓。"
                 + exportedRecordDeleteNote(for: [invoice]))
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
        // 拖拽导入：发票库默认进未报销；记录页仍保留直接导入的快捷入口。
        .onDrop(of: [.fileURL], isTargeted: $isDropTarget) { providers in
            handleDrop(providers)
        }
    }

    /// 处理拖拽进来的文件 URL，过滤出 PDF 后走导入流程。
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard canImport else { return false }
        var urls: [URL] = []
        let dg = DispatchGroup()
        for provider in providers {
            dg.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                DispatchQueue.main.async {
                    if let url, url.pathExtension.lowercased() == "pdf" {
                        urls.append(url)
                    }
                    dg.leave()
                }
            }
        }
        dg.notify(queue: .main) {
            guard !urls.isEmpty else { return }
            performImport(urls)
        }
        return true
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            performImport(urls)
        case .failure(let error):
            operationError = error.localizedDescription
        }
    }

    /// 实际导入逻辑（file picker 与拖拽共用）。
    /// ImportService 内部自行在后台做 OCR、主线程写库；过程与结果走
    /// 导入面板（不可跳过），processingMessage 浮层不再介入导入路径。
    private func performImport(_ urls: [URL]) {
        guard canImport, !urls.isEmpty, importPanel == nil else { return }
        let targetGroup = isLibrary ? nil : group
        do {
            try context.save()
        } catch {
            operationError = "导入前无法保存当前修改：\(error.localizedDescription)"
            return
        }
        let panelTitle = targetGroup == nil
            ? "导入发票"
            : "导入到“\(targetGroup?.title ?? "")”"
        importPanel = .importing(title: panelTitle,
                                 stage: .processing(done: 0, total: urls.count, current: ""))
        let ctx = context
        ImportService.importPDFs(urls, into: targetGroup, context: ctx,
                                 onProgress: { done, total, current in
            // 已在主线程（ImportService 保证）。
            importPanel = .importing(
                title: panelTitle,
                stage: .processing(done: done, total: total, current: current))
        }) { res in
            // 已在主线程（ImportService 保证）。
            do {
                if res.succeeded > 0, targetGroup?.status == .exported {
                    targetGroup?.status = .pending
                }
                try ctx.save()
                importPanel = .finished(title: "导入完成",
                                        body: summarize(res) ?? "没有导入任何发票",
                                        hasProblem: res.failed > 0)
            } catch {
                ctx.rollback()
                var cleanupFailures = 0
                for storedName in res.storedFileNames {
                    do {
                        try InvoiceFileStore.remove(storedName: storedName)
                    } catch {
                        cleanupFailures += 1
                    }
                }
                importPanel = nil
                operationError = cleanupFailures == 0
                    ? "发票数据未能保存，已撤销本次导入：\(error.localizedDescription)"
                    : "发票数据已撤销，但有 \(cleanupFailures) 份 PDF 仍保留在应用存储中：\(error.localizedDescription)"
            }
        }
    }

    /// 同步监控文件夹：未入库的 PDF 自动进「未报销」。
    /// 两层去重（内容哈希 / 发票号）与线程口径见 WatchFolderSyncService。
    /// 过程与结果走导入面板（不可跳过），正文含来源路径。
    private func syncWatchFolder() {
        guard processingMessage == nil, importPanel == nil else { return }
        do {
            try context.save()
        } catch {
            operationError = "同步前无法保存当前修改：\(error.localizedDescription)"
            return
        }
        importPanel = .importing(title: "同步监控文件夹", stage: .scanning)
        WatchFolderSyncService.sync(context: context,
                                    onPhase: { phase in
            // 已在主线程（服务保证）。
            importPanel = .importing(title: "同步监控文件夹",
                                     stage: ImportPanelState.Stage(phase))
        }) { result in
            // 已在主线程（服务保证）。
            switch result {
            case .success(let summary):
                importPanel = .finished(
                    title: "监控文件夹同步完成",
                    body: syncPanelBody(summary),
                    hasProblem: summary.failed > 0 || !summary.note.isEmpty)
            case .failure(let error):
                importPanel = nil
                operationError = error.localizedDescription
            }
        }
    }

    /// 把导入结果转成一句话提示。含「待建档」引导（导入侧口径：提示但不打断）。
    private func summarize(_ r: ImportService.ImportResult) -> String? {
        guard r.succeeded > 0 || r.duplicated > 0 || r.failed > 0 else { return nil }
        var parts: [String] = []
        if r.succeeded > 0 { parts.append("成功 \(r.succeeded) 张") }
        if r.needsReview > 0 { parts.append("其中待核对 \(r.needsReview) 张") }
        if r.duplicated > 0 {
            let sample = r.duplicateDetails.prefix(2)
                .map { "\($0.number)（\($0.existingGroup)）" }
                .joined(separator: "、")
            parts.append("重复跳过 \(r.duplicated) 张（如 \(sample)）")
        }
        if r.failed > 0 { parts.append("失败 \(r.failed) 张") }

        // 待建档提示：本次导入里票面税号未命中任何主体的抬头。
        let unmatched = EntityTitleMatcher.unmatchedGroups(r.buyerTitles, index: entityIndex)
        if !unmatched.isEmpty {
            let total = unmatched.reduce(0) { $0 + $1.count }
            parts.append("待建档 \(total) 张（\(unmatched.count) 个新抬头）")
        }

        var details: [String] = []
        details += unmatched.prefix(2).map {
            "待建档：\($0.displayName)\($0.key.map { "（\($0)）" } ?? "（无税号）") — 可在「待建档」里一键建档"
        }
        details += r.reviewDetails.prefix(3).map { "待核对：\($0.fileName) — \($0.reason)" }
        details += r.failureDetails.prefix(3).map { "失败：\($0.fileName) — \($0.reason)" }
        return ([parts.joined(separator: "，")] + details).joined(separator: "\n")
    }

    /// 快速建档（待建档卡片 / 发票右键共用）：建档成功即派生归属生效。
    private func createEntity(name: String, taxCode: String) -> Bool {
        let normalized = EntityTitleMatcher.normalize(taxCode)
        if let normalized,
           entities.contains(where: {
               EntityTitleMatcher.normalize($0.taxCode) == normalized
           }) {
            operationError = "该税号已建档为其他主体，同一抬头无需重复建档。"
            return false
        }
        // 同名查重：防止建出同名双条目（曾导致「已建档却仍在待建档」的双主体困惑）。
        if entities.contains(where: {
            EntityTitleMatcher.trimmedName($0.name) == EntityTitleMatcher.trimmedName(name)
        }) {
            operationError = "已存在同名主体「\(name)」。若这批发票仍未归入，可能是识别缺了税号——可在详情页手填。"
            return false
        }
        let entity = ReimburseEntity(name: name, taxCode: normalized)
        context.insert(entity)
        do {
            try context.save()
            showAssignmentMessage("已建档“\(name)”，同抬头发票已自动归入")
            return true
        } catch {
            context.delete(entity)
            operationError = "建档失败：\(error.localizedDescription)"
            return false
        }
    }

    // 补全信息已自动化：解析器版本升级后的首个启动，由工作区
    // autoFillEmptyFieldsIfNeeded 对未报销的空字段发票静默重识别，
    // 不再保留手动入口。

    /// 导出 Excel：先做金额校验，有异常弹确认，通过后再弹保存对话框导出。
    private func exportExcel() {
        guard let group else { return }
        runWithValidation(group) { [self] in
            let panel = NSSavePanel()
            panel.title = "导出发票详单"
            panel.nameFieldStringValue = InvoiceExporter.suggestedFilename(group)
            panel.allowedContentTypes = [UTType(importedAs: "org.openxmlformats-officedocument.spreadsheetml.sheet")]
            panel.canCreateDirectories = true
            presentSavePanel(panel) { url in
                guard let url else { return }

                let rows = InvoiceExporter.rows(of: group)
                do {
                    try context.save()
                    try XlsxWriter.write(columns: InvoiceExporter.columns,
                                         rows: rows, to: url)
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } catch {
                    operationError = error.localizedDescription
                }
            }
        }
    }

    /// 通用导出守卫：先校验分组数据，有问题弹确认，无问题或用户确认后执行 action。
    private func runWithValidation(_ group: ReimburseGroup, action: @escaping () -> Void) {
        let report = ExportValidator.Report(
            issues: ExportValidator.validate(group: group, entities: entitySnapshots)
                .issues.filter { !$0.isBlocking }
        )
        if report.hasIssues {
            exportWarning = "导出前发现以下问题，确认仍要导出吗？\n\n" + report.message
            pendingExport = action
        } else {
            action()
        }
    }

    @ViewBuilder
    private func invoiceMenu(for invoice: Invoice) -> some View {
        if entityName(for: invoice) == nil {
            Button {
                quickDraft = EntityDraft(
                    name: invoice.buyerName?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                    taxCode: invoice.buyerCode ?? ""
                )
                            } label: {
                                Label("快速建档", systemImage: "building.2.badge.plus")
                            }
            .disabled(processingMessage != nil)
            Divider()
        }
        Button("删除", role: .destructive) { pendingDeleteInvoice = invoice }
            .disabled(invoice.group?.status == .reimbursed || processingMessage != nil)
    }

    /// 批量删除：口径与单张删除一致——已报销组的票不可删；删除涉及
    /// 已导出组时组回退未导出（旧导出包失效）；记录删除后 PDF 移废纸篓，
    /// 移废纸篓失败仅提示（记录已删，不回滚）。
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
            let originalURL = InvoiceFileStore.url(forStoredName: storedName)
            NSWorkspace.shared.activateFileViewerSelecting([originalURL])
            operationError = "发票记录已删除，但 PDF 未能移入废纸篓；原件仍保留在应用存储中，已在 Finder 中定位。"
        }
    }

    private var canImport: Bool {
        // 面板开着 = 已有导入/同步在途，不再接受新导入（防双开）。
        guard processingMessage == nil, importPanel == nil else { return false }
        if isLibrary { return true }
        return group != nil && group?.status != .reimbursed
    }

    private var unassignedCount: Int {
        allInvoices.lazy.filter { $0.group == nil }.count
    }

    private var libraryTotalAmount: Double {
        allInvoices.compactMap(\.amount).filter { $0 > 0 }.reduce(0, +)
    }

    @ViewBuilder
    private var libraryHeader: some View {
        LibraryFilterBar(
            filter: $libraryFilter,
            totalCount: allInvoices.count,
            unassignedCount: unassignedCount,
            unmatchedCount: unmatchedInvoices.count
        )
    }

    private var batchLockLabel: String? {
        if !canReassignSelection { return "包含已报销发票" }
        if !canDirectExport { return "含已报过的发票" }
        return nil
    }

    @ViewBuilder
    private var batchActionBar: some View {
        BatchBar(count: selectedInvoiceIDs.count,
                 lockLabel: batchLockLabel,
                 onClear: clearSelection) {
            if isLibrary {
                DirectExportButton(invoices: canDirectExport ? selectedInvoices : [],
                                   defaultTitle: directExportTitlePreset,
                                   processingMessage: $processingMessage) { success in
                    if success { clearSelection() }
                }
                .disabled(!canDirectExport)
            }

            Button(role: .destructive) {
                pendingDeleteInvoices = selectedInvoices
            } label: {
                Label("删除", systemImage: "trash")
            }
            .buttonStyle(.bordered)
            .disabled(!canReassignSelection || processingMessage != nil)
            .help("删发票，PDF 进废纸篓")
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if invoices.isEmpty {
            if !searchText.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else if isLibrary, libraryFilter == .overview {
                EmptyView()
            } else if isLibrary, allInvoices.isEmpty {
                libraryEmptyState(
                    icon: "arrow.down.doc.fill",
                    title: "把第一批发票放进来",
                    description: "一次导入所有 PDF，再统一决定报销去向",
                    buttonTitle: "导入 PDF",
                    tint: .accentColor
                ) { showImporter = true }
            } else if isLibrary, libraryFilter == .unassigned {
                libraryEmptyState(
                    icon: "checkmark.seal.fill",
                    title: "没有未报销的发票",
                    description: "\(allInvoices.count) 张发票都在报销记录里",
                    buttonTitle: "查看全部发票",
                    tint: .green
                ) { setLibraryFilter(.all) }
            } else if isLibrary, libraryFilter == .unmatched {
                libraryEmptyState(
                    icon: "checkmark.seal.fill",
                    title: "都建好档了",
                    description: entities.isEmpty && !allInvoices.isEmpty
                        ? "还没有主体：在「报销主体…」里建档后，发票会自动归入"
                        : "\(allInvoices.count) 张发票的购方抬头都能对应到已建档主体",
                    buttonTitle: entities.isEmpty && !allInvoices.isEmpty ? "管理报销主体" : "查看全部发票",
                    tint: .green
                ) {
                    if entities.isEmpty && !allInvoices.isEmpty {
                        showEntityManager = true
                    } else {
                        setLibraryFilter(.all)
                    }
                }
            } else if let group, group.invoices.isEmpty {
                libraryEmptyState(
                    icon: "folder.badge.plus",
                    title: "这份记录还没有发票",
                    description: "可以拖 PDF 进来，或去发票库挑",
                    buttonTitle: "直接导入",
                    tint: group.status == .pending ? .accentColor : group.status.color,
                    isEnabled: canImport
                ) { showImporter = true }
            }
        }
    }

    private func libraryEmptyState(
        icon: String,
        title: String,
        description: String,
        buttonTitle: String,
        tint: Color,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.13))
                    .frame(width: 86, height: 86)
                Circle()
                    .stroke(tint.opacity(0.2), lineWidth: 1)
                    .frame(width: 104, height: 104)
                Image(systemName: icon)
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(tint)
            }
            Text(title)
                .font(.title2.weight(.semibold))
            Text(description)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(buttonTitle, action: action)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!isEnabled)
        }
        .padding(28)
        .transition(reduceMotion
            ? .opacity
            : .scale(scale: 0.97).combined(with: .opacity))
    }

    private func assignmentBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(message)
                .font(.callout)
            Button {
                withAnimation(feedbackAnimation) {
                    assignmentMessage = nil
                }
            } label: {
                Image(systemName: "xmark")
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("关闭")
            .help("关闭")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.1), radius: 18, y: 6)
    }

    private func clearSelection() {
        withAnimation(feedbackAnimation) {
            selectedInvoiceIDs.removeAll()
            selectedInvoice = nil
            selectedInvoiceCount = 0
        }
    }

    private func setLibraryFilter(_ filter: LibraryFilter) {
        withAnimation(feedbackAnimation) {
            libraryFilter = filter
        }
    }

    private func showAssignmentMessage(_ message: String) {
        withAnimation(feedbackAnimation) {
            assignmentMessage = message
        }
    }

    private func selectSoleProjectInvoiceIfNeeded() {
        guard !isLibrary,
              searchText.isEmpty,
              let invoice = group?.invoices.first,
              group?.invoices.count == 1 else {
            return
        }
        Task { @MainActor in
            selectedInvoiceIDs = [invoice.id]
            selectedInvoiceCount = 1
            selectedInvoice = invoice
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

    private var feedbackTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .move(edge: .top).combined(with: .opacity)
    }

    private func readinessSheet(for group: ReimburseGroup) -> some View {
        let report = ExportValidator.validate(group: group, entities: entitySnapshots)
        return VStack(spacing: 0) {
            SheetHeader(
                title: "导出检查",
                subtitle: "\(group.title) · \(report.issues.count) 项待处理",
                systemImage: report.hasBlockingIssues
                    ? "xmark.octagon.fill"
                    : report.hasIssues
                        ? "exclamationmark.triangle.fill"
                        : "checkmark.circle.fill",
                tint: report.hasBlockingIssues
                    ? .red
                    : report.hasIssues ? Color.warningText : .green
            ) {
                Button("完成") { showReadiness = false }
                    .keyboardShortcut(.cancelAction)
            }

            List {
                ForEach(report.issues.indices, id: \.self) { index in
                    let issue = report.issues[index]
                    Button {
                        let invoice = issue.invoice
                        showReadiness = false
                        searchText = ""
                        Task { @MainActor in
                            selectedInvoiceIDs = [invoice.id]
                            selectedInvoiceCount = 1
                            selectedInvoice = invoice
                        }
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: issue.isBlocking
                                  ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(issue.isBlocking ? .red : Color.warningText)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(issue.message)
                                    .foregroundStyle(.primary)
                                Text(issue.invoice.originalFileName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(issue.isBlocking ? "必须处理" : "待核对")
                                .font(.caption)
                                .foregroundStyle(issue.isBlocking ? .red : Color.warningText)
                        }
                        .contentShape(Rectangle())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            Color(nsColor: .controlBackgroundColor).opacity(0.74),
                            in: RoundedRectangle(cornerRadius: 12,
                                                 style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 12,
                                             style: .continuous)
                                .stroke(Color.primary.opacity(0.055), lineWidth: 1)
                        }
                    }
                    .buttonStyle(.plain)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background {
                LinearGradient(
                    colors: [
                        Color.accentColor.opacity(0.04),
                        Color.purple.opacity(0.02),
                        Color.clear
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
        .frame(width: 560, height: 420)
    }
}

/// 待建档队列里一个未知抬头：票面名称 + 税号 + 张数 + 快速建档按钮。
/// 建档成功后派生归属立即生效，本行（及其下发票的主体徽章）自动更新。
private struct UnmatchedTitleCard: View {
    let titleGroup: UnmatchedTitleGroup
    let onQuickCreate: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.warningText.opacity(0.12))
                Image(systemName: "questionmark.folder.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.warningText)
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 3) {
                Text(titleGroup.displayName)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Text("\(titleGroup.count) 张")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            Button(action: onQuickCreate) {
                Label("建档", systemImage: "building.2.badge.plus")
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(0.74),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.055), lineWidth: 1)
        }
    }

    private var subtitle: String {
        titleGroup.key ?? "没认出税号，可在详情页手填"
    }
}

enum LibraryFilter: String, CaseIterable, Hashable, Identifiable {
    case overview
    case unassigned
    case unmatched
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "总览"
        case .unassigned: return "未报销"
        case .unmatched: return "待建档"
        case .all: return "全部"
        }
    }

    var systemImage: String {
        switch self {
        case .overview: return "sparkles"
        case .unassigned: return "tray"
        case .unmatched: return "questionmark.folder"
        case .all: return "doc.on.doc"
        }
    }
}

private struct LibraryFilterBar: View {
    @Binding var filter: LibraryFilter
    let totalCount: Int
    let unassignedCount: Int
    var unmatchedCount: Int = 0

    var body: some View {
        HStack(spacing: 8) {
            ScopeBar(options: LibraryFilter.allCases,
                     selection: $filter,
                     title: { $0.title },
                     icon: { $0.systemImage },
                     count: count(for:))

            Spacer(minLength: 0)

            Image(systemName: unassignedCount == 0
                  ? "checkmark.circle.fill"
                  : "tray.full.fill")
                .foregroundStyle(unassignedCount == 0 ? .green : Color.warningText)
                .contentTransition(.symbolEffect(.replace))
                .help(unassignedCount == 0
                      ? "没有待处理的发票"
                      : "\(unassignedCount) 张未报销")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
    }

    private func count(for filter: LibraryFilter) -> Int? {
        switch filter {
        case .overview: return nil
        case .unassigned: return unassignedCount
        case .unmatched: return unmatchedCount
        case .all: return totalCount
        }
    }
}

private struct LibraryOverviewCard: View {
    @Binding var filter: LibraryFilter
    let totalCount: Int
    let unassignedCount: Int
    let groupCount: Int
    let totalAmount: Double
    let canImport: Bool
    let onImport: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var assignedRatio: Double {
        guard totalCount > 0 else { return 0 }
        return Double(max(0, totalCount - unassignedCount)) / Double(totalCount)
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LinearGradient.brand)

            GeometryReader { proxy in
                Circle()
                    .fill(Color.cyan.opacity(0.28))
                    .frame(width: 210, height: 210)
                    .blur(radius: 38)
                    .offset(x: proxy.size.width - 120, y: -105)

                Circle()
                    .fill(Color.purple.opacity(0.3))
                    .frame(width: 150, height: 150)
                    .blur(radius: 34)
                    .offset(x: proxy.size.width * 0.42, y: 85)

                Image(systemName: "doc.text.fill")
                    .font(.system(size: 126, weight: .bold))
                    .foregroundStyle(.white.opacity(0.055))
                    .rotationEffect(.degrees(-12))
                    .position(
                        x: max(0, proxy.size.width - 78),
                        y: proxy.size.height / 2
                    )
            }
            .allowsHitTesting(false)

            ViewThatFits(in: .horizontal) {
                regularContent
                compactContent
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.2), lineWidth: 1)
        }
        .shadow(color: Color.blue.opacity(0.14), radius: 6, y: 2)
        .animation(
            reduceMotion ? nil : .smooth(duration: 0.35),
            value: assignedRatio
        )
        .accessibilityElement(children: .contain)
    }

    private var regularContent: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Label("发票总览", systemImage: "sparkles")
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.9))

                Text("¥\(totalAmount, specifier: "%.2f")")
                    .font(.heroAmount)
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .contentTransition(.numericText(value: totalAmount))

                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.78))

                HStack(spacing: 7) {
                    statusChip(icon: "doc.text.fill", text: "\(totalCount) 张发票")
                    statusChip(icon: "folder.fill", text: "\(groupCount) 份记录")
                    Button {
                        choose(.unassigned)
                    } label: {
                        statusChip(
                            icon: unassignedCount == 0
                                ? "checkmark.circle.fill"
                                : "tray.full.fill",
                            text: "\(unassignedCount) 未报销"
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 16) {
                assignmentGauge

                importButton(compact: false)
            }
        }
        .padding(18)
        .frame(minWidth: 500, minHeight: 158, alignment: .leading)
    }

    private var compactContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("发票总览", systemImage: "sparkles")
                    .font(.headline)
                Spacer()
                importButton(compact: true)
            }

            Text("¥\(totalAmount, specifier: "%.2f")")
                .font(.heroAmount)
                .monospacedDigit()
                .contentTransition(.numericText(value: totalAmount))

            HStack(spacing: 7) {
                statusChip(icon: "doc.text.fill", text: "\(totalCount) 张")
                Button {
                    choose(.unassigned)
                } label: {
                    statusChip(icon: "tray.full.fill", text: "\(unassignedCount) 未报销")
                }
                .buttonStyle(.plain)
                Spacer()
                assignmentGauge
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(minHeight: 154, alignment: .leading)
    }

    private var assignmentGauge: some View {
        VStack(spacing: 5) {
            Gauge(value: assignedRatio) {
                EmptyView()
            } currentValueLabel: {
                Text("\(Int((assignedRatio * 100).rounded()))%")
                    .font(.caption2.weight(.bold).monospacedDigit())
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(.white)
            .foregroundStyle(.white)
            .frame(width: 62, height: 62)
            .accessibilityLabel("已归类")
            .help("已归类 \(totalCount - unassignedCount) / \(totalCount) 张")
            Text("已归类")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.72))
        }
    }

    private func statusChip(icon: String, text: String) -> some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.11), in: Capsule())
            .overlay {
                Capsule()
                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
            }
    }

    private func importButton(compact: Bool) -> some View {
        // 白底胶囊用系统 prominent 样式呈现：保留品牌观感，
        // 同时获得原生按压态与键盘焦点环。
        Button(action: onImport) {
            Group {
                if compact {
                    Image(systemName: "plus")
                } else {
                    Label("导入 PDF", systemImage: "plus")
                }
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(Color.brandButtonText)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(.white)
        .disabled(!canImport)
        .help("导入 PDF")
    }

    private var summary: String {
        if totalCount == 0 {
            return "先收集全部发票，再统一决定去向"
        }
        if unassignedCount == 0 {
            return "都进了报销记录"
        }
        return "\(unassignedCount) 张还没报，等你处理"
    }

    private func choose(_ newFilter: LibraryFilter) {
        withAnimation(
            reduceMotion ? nil : .snappy(duration: 0.26, extraBounce: 0)
        ) {
            filter = newFilter
        }
    }
}

private struct GroupOverviewCard: View {
    let group: ReimburseGroup
    let report: ExportValidator.Report
    let canExport: Bool
    let onExport: () -> Void
    let onShowReadiness: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LinearGradient(
                    colors: group.status.heroStops,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))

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
                Image(systemName: group.status == .reimbursed
                      ? "checkmark.folder.fill" : "folder.fill")
                    .font(.system(size: 126, weight: .bold))
                    .foregroundStyle(.white.opacity(0.055))
                    .rotationEffect(.degrees(-10))
                    .position(x: max(0, proxy.size.width - 78),
                              y: proxy.size.height / 2)
            }
            .allowsHitTesting(false)

            ViewThatFits(in: .horizontal) {
                regularContent
                compactContent
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.2), lineWidth: 1)
        }
        .shadow(color: group.status.heroStops.first?.opacity(0.18) ?? .clear,
                radius: 6, y: 2)
        .animation(reduceMotion ? nil : .smooth(duration: 0.28),
                   value: group.totalAmount)
        .accessibilityElement(children: .contain)
    }

    private var regularContent: some View {
        HStack(spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                Label("报销记录", systemImage: "sparkles")
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.9))
                Text(group.title)
                    .font(.heroAmount)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(group.reason.isEmpty ? "没写报销事由" : group.reason)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(1)
                HStack(spacing: 7) {
                    whiteChip(icon: group.status.systemImage,
                              text: group.status.displayName)
                    whiteChip(icon: "doc.text.fill",
                              text: "\(group.invoices.count) 张发票")
                    whiteChip(
                        icon: "calendar",
                        text: group.date.formatted(
                            .dateTime.year().month().day()
                        )
                    )
                }
            }

            Spacer(minLength: 10)

            VStack(alignment: .trailing, spacing: 10) {
                Text("¥\(group.totalAmount, specifier: "%.2f")")
                    .font(.heroAmount)
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .contentTransition(.numericText(value: group.totalAmount))
                HStack(spacing: 8) {
                    readinessPill
                    exportButton(compact: false)
                }
            }
        }
        .padding(18)
        .frame(minWidth: 520, minHeight: 158, alignment: .leading)
    }

    private var compactContent: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("报销记录", systemImage: "sparkles")
                    .font(.headline)
                Spacer()
                exportButton(compact: true)
            }
            Text(group.title)
                .font(.title2.weight(.bold))
                .lineLimit(1)
            Text("¥\(group.totalAmount, specifier: "%.2f")")
                .font(.heroAmount.monospacedDigit())
                .contentTransition(.numericText(value: group.totalAmount))
            HStack(spacing: 7) {
                whiteChip(icon: group.status.systemImage,
                          text: group.status.displayName)
                whiteChip(icon: "doc.text.fill",
                          text: "\(group.invoices.count) 张")
                Spacer()
                readinessPill
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(minHeight: 154, alignment: .leading)
    }

    @ViewBuilder
    private var readinessPill: some View {
        if report.hasIssues {
            Button(action: onShowReadiness) {
                Label(readinessText, systemImage: readinessIcon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(readinessColor)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        } else {
            Label(readinessText, systemImage: readinessIcon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(readinessColor)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.94), in: Capsule())
        }
    }

    private func whiteChip(icon: String, text: String) -> some View {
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

    private func exportButton(compact: Bool) -> some View {
        // 同总览卡的导入按钮：系统 prominent 白底胶囊，带焦点环与按压态。
        Button(action: onExport) {
            Group {
                if compact {
                    Image(systemName: "archivebox.fill")
                } else {
                    Label("导出", systemImage: "archivebox.fill")
                }
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(Color.brandButtonText)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(.white)
        .disabled(!canExport)
    }

    private var readinessText: String {
        if group.invoices.isEmpty {
            return "还没发票"
        }
        if report.hasBlockingIssues {
            return "\(report.blockingIssues.count) 项必须处理"
        }
        if report.hasIssues {
            return "\(report.issues.count) 项待核对"
        }
        return "可以导出"
    }

    private var readinessIcon: String {
        if group.invoices.isEmpty {
            return "clock"
        }
        if report.hasBlockingIssues {
            return "xmark.octagon.fill"
        }
        if report.hasIssues {
            return "exclamationmark.triangle.fill"
        }
        return "checkmark.circle.fill"
    }

    private var readinessColor: Color {
        if group.invoices.isEmpty {
            return .secondary
        }
        if report.hasBlockingIssues {
            return .red
        }
        if report.hasIssues {
            return Color.warningText
        }
        return .green
    }
}

struct InvoiceRow: View {
    let invoice: Invoice
    let issueCount: Int
    let hasBlockingIssue: Bool
    let showsAssignment: Bool
    /// 派生归属的主体名；nil = 未归属（待建档）。
    let entityName: String?
    let isSelected: Bool
    /// 主体视图里整列都是同一主体，徽章冗余，可隐藏。
    var showsEntityBadge: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        libraryCard
        .onHover { isHovered = $0 }
        .animation(
            reduceMotion ? nil : .easeOut(duration: 0.12),
            value: isHovered
        )
        .animation(
            reduceMotion ? nil : .smooth(duration: 0.18),
            value: isSelected
        )
    }

    private var libraryCard: some View {
        HStack(spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(rowTint.opacity(isSelected ? 0.2 : 0.12))
                Image(systemName: isSelected ? "checkmark" : "doc.text.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.accentColor : rowTint)
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Text(invoice.invoiceNumber.map { "No.\($0)" } ?? "未识别号码")
                        .font(.caption.weight(.medium).monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if issueCount > 0 {
                        Label(
                            hasBlockingIssue ? "原件问题" : "\(issueCount) 项待核对",
                            systemImage: hasBlockingIssue
                                ? "xmark.octagon.fill"
                                : "exclamationmark.triangle.fill"
                        )
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(hasBlockingIssue ? Color.red : Color.warningText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            (hasBlockingIssue ? Color.red : Color.warningText)
                                .opacity(0.1),
                            in: Capsule()
                        )
                    }
                }

                Text(displayTitle)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)

                HStack(spacing: 7) {
                    if showsAssignment {
                        assignmentBadge
                    }

                    if showsEntityBadge {
                        entityBadge
                    }

                    if let item = nonempty(invoice.itemName) {
                        Text(item)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 6) {
                if let amount = invoice.amount {
                    Text("¥\(amount, specifier: "%.2f")")
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: amount))
                } else {
                    Text("缺金额")
                        .font(.caption)
                        .foregroundStyle(Color.warningText)
                }

                Text(invoice.invoiceDate ?? invoice.createdAt,
                     format: .dateTime.year().month().day())
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(
                    isSelected
                        ? Color.accentColor.opacity(0.13)
                        : isHovered
                            ? Color.primary.opacity(0.055)
                            : Color(nsColor: .controlBackgroundColor).opacity(0.74)
                )
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    isSelected
                        ? Color.accentColor.opacity(0.5)
                        : Color.primary.opacity(isHovered ? 0.1 : 0.055),
                    lineWidth: 1
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .help(invoice.originalFileName)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(rowAccessibilityLabel)
    }

    private var assignmentBadge: some View {
        Group {
            if let group = invoice.group {
                HStack(spacing: 4) {
                    Image(systemName: group.status.systemImage)
                    Text(group.title).lineLimit(1)
                    Text("·")
                    Text(group.status.displayName)
                }
            } else {
                Label("未报销", systemImage: "tray.fill")
            }
        }
        .id(assignmentKey)
        .font(.caption2.weight(.medium))
        .foregroundStyle(rowTint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(rowTint.opacity(0.11), in: Capsule())
        .transition(.opacity)
        .animation(
            reduceMotion ? nil : .smooth(duration: 0.18),
            value: assignmentKey
        )
    }

    /// 主体徽章：已归属显示主体名（蓝），未归属显示「待建档」（橙）。
    /// 多主体报销下这是比项目归属更根本的一层，两栏视图都展示。
    private var entityBadge: some View {
        Group {
            if let entityName {
                Label(entityName, systemImage: "building.2.fill")
            } else {
                Label("待建档", systemImage: "questionmark.folder.fill")
            }
        }
        .lineLimit(1)
        .font(.caption2.weight(.medium))
        .foregroundStyle(entityName != nil ? Color.accentColor : Color.warningText)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            (entityName != nil ? Color.accentColor : Color.warningText).opacity(0.1),
            in: Capsule()
        )
    }

    private var displayTitle: String {
        nonempty(invoice.sellerName)
            ?? nonempty(invoice.itemName)
            ?? invoice.originalFileName
    }

    private var rowTint: Color {
        invoice.group?.status.color ?? .warningText
    }

    /// VoiceOver 汇总：标题、号码、金额、归属，一段话读完。
    private var rowAccessibilityLabel: String {
        var parts = [displayTitle]
        if let number = nonempty(invoice.invoiceNumber) {
            parts.append("号码 \(number)")
        }
        parts.append(invoice.amount.map { String(format: "%.2f 元", $0) } ?? "缺金额")
        if let group = invoice.group {
            parts.append(group.title)
        } else {
            parts.append("未报销")
        }
        if entityName == nil, showsEntityBadge {
            parts.append("待建档")
        }
        return parts.joined(separator: "，")
    }

    private func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    private var assignmentKey: String {
        if let group = invoice.group {
            return "\(group.id.uuidString)-\(group.statusValue)"
        }
        return "unassigned"
    }
}

// MARK: - 方向键浏览

extension View {
    /// 发票列表的 ↑/↓ 浏览导航（完全接管，返回 .handled）：
    /// - 空选择：↓ 选中首张、↑ 选中末张（SwiftUI List 默认在空选择下无动作）；
    /// - 有选择：单步移动到上/下一张（多选时取可见序列中首个选中为基准），
    ///   边界处停住；
    /// - 移动后滚动到可见；鼠标的 shift/cmd 多选不受影响（键盘是单步浏览）。
    /// 绑定的 selection 变化由视图既有的 onChange 同步选中发票与计数。
    @ViewBuilder
    func arrowKeySelection(invoices: [Invoice],
                           selection: Binding<Set<UUID>>) -> some View {
        ScrollViewReader { proxy in
            self
                .onKeyPress(.downArrow) {
                    Self.moveArrowSelection(in: invoices,
                                            selection: selection,
                                            step: 1,
                                            proxy: proxy)
                }
                .onKeyPress(.upArrow) {
                    Self.moveArrowSelection(in: invoices,
                                            selection: selection,
                                            step: -1,
                                            proxy: proxy)
                }
        }
    }

    private static func moveArrowSelection(in invoices: [Invoice],
                                           selection: Binding<Set<UUID>>,
                                           step: Int,
                                           proxy: ScrollViewProxy) -> KeyPress.Result {
        guard !invoices.isEmpty else { return .ignored }
        let ids = invoices.map(\.id)
        let index: Int
        if let current = ids.first(where: selection.wrappedValue.contains),
           let i = ids.firstIndex(of: current) {
            index = min(max(i + step, 0), ids.count - 1)
        } else {
            index = step > 0 ? 0 : ids.count - 1
        }
        let target = ids[index]
        selection.wrappedValue = [target]
        proxy.scrollTo(target, anchor: .center)
        return .handled
    }
}

// MARK: - 共享 UI 基础件（发票库/主体页/各弹窗复用；本仓 pbxproj 手工维护，不另开文件）

extension String {
    /// 「删除失败：xxx」这类消息 → 弹窗标题取冒号前的具体事由；
    /// 无冒号（如裸 error.localizedDescription）回退默认标题。
    func alertTitle(fallback: String) -> String {
        guard let idx = firstIndex(of: "："), distance(from: startIndex, to: idx) > 0 else {
            return fallback
        }
        return String(self[..<idx])
    }
}

/// 胶囊分段选择器：发票库筛选栏与主体页档位栏共用同一视觉语言。
struct ScopeBar<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var icon: ((Option) -> String)? = nil
    var count: ((Option) -> Int?)? = nil

    @Namespace private var indicator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var animation: Animation? {
        reduceMotion ? nil : .snappy(duration: 0.26, extraBounce: 0)
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options) { option in
                Button {
                    withAnimation(animation) { selection = option }
                } label: {
                    HStack(spacing: 5) {
                        if let icon {
                            Image(systemName: icon(option))
                        }
                        Text(title(option))
                        if let value = count?(option) {
                            Text("\(value)")
                                .font(.caption2.monospacedDigit())
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                    }
                    .font(.callout.weight(selection == option ? .semibold : .medium))
                    .foregroundStyle(selection == option ? .primary : .secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .background {
                    if selection == option {
                        Capsule()
                            .fill(.regularMaterial)
                            .matchedGeometryEffect(id: "scope-indicator", in: indicator)
                            .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
                    }
                }
                .accessibilityLabel("\(title(option))\(count?(option).map { "，\($0) 张" } ?? "")")
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.055), in: Capsule())
    }
}

// MARK: - 导入过程面板（手动导入 / 手动同步 / 启动同步共用）

/// 导入过程面板的状态。手动导入与手动同步全程模态展示；
/// 启动同步仅在「有新增或有失败」时以完成态出现——平静的启动
/// 同步不打扰（与使用方确认的策略）。
enum ImportPanelState: Equatable {
    /// 进行中阶段。
    enum Stage: Equatable {
        /// 扫描监控文件夹（枚举 + 内容去重，无数量概念）。
        case scanning
        /// 逐文件解析中：已完成数 / 总数 / 当前文件名。
        case processing(done: Int, total: Int, current: String)
    }

    case importing(title: String, stage: Stage)
    case finished(title: String, body: String, hasProblem: Bool)
}

extension ImportPanelState.Stage {
    /// 同步服务的阶段回调 → 面板阶段。
    init(_ phase: WatchFolderSyncService.Phase) {
        switch phase {
        case .scanning:
            self = .scanning
        case .importing(let done, let total, let current):
            self = .processing(done: done, total: total, current: current)
        }
    }
}

/// 把同步摘要编排成面板正文：来源 + 结果明细 + 新票去向——
/// 「重启后票怎么回来的」就靠这屏交代。
func syncPanelBody(_ summary: WatchFolderSyncService.Summary) -> String {
    var lines: [String] = []
    if let folder = WatchFolderConfig.folderURL {
        lines.append("来源：\(folder.path)")
    }
    lines.append(summary.detailText)
    if summary.added > 0 {
        lines.append("新票已进入「未报销」")
    }
    return lines.joined(separator: "\n\n")
}

/// 导入过程面板：不可跳过的窗口级模态卡片。进行中没有任何关闭手段
/// （遮罩挡交互、无按钮、esc 无效）；完成态仅一个「好」（回车）。
struct ImportProgressPanel: View {
    let state: ImportPanelState
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            // 遮罩：挡住底下一切鼠标交互，模态语义的根。
            Color.black.opacity(0.16)
                .ignoresSafeArea()
                .contentShape(Rectangle())

            card
        }
    }

    private var card: some View {
        VStack(spacing: 16) {
            Image(systemName: iconSystemName)
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(iconTint)
                .accessibilityHidden(true)

            Text(headline)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)

            content

            if isFinished {
                Button("好") { onDismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 420, alignment: .center)
        .background(.regularMaterial,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.09), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.16), radius: 26, y: 8)
        .accessibilityElement(children: .contain)
    }

    private var isFinished: Bool {
        if case .finished = state { return true }
        return false
    }

    private var headline: String {
        switch state {
        case .importing(let title, _): return title
        case .finished(let title, _, _): return title
        }
    }

    private var iconSystemName: String {
        switch state {
        case .importing: return "arrow.down.doc.fill"
        case .finished(_, _, let hasProblem):
            return hasProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
        }
    }

    private var iconTint: Color {
        switch state {
        case .importing: return .accentColor
        case .finished(_, _, let hasProblem):
            return hasProblem ? .warningText : .green
        }
    }

    /// 进行中显示进度；完成显示结果正文（失败明细可能长，限高滚动）。
    @ViewBuilder
    private var content: some View {
        switch state {
        case .importing(_, .scanning):
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.regular)
                Text("正在扫描监控文件夹…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)

        case .importing(_, .processing(let done, let total, let current)):
            VStack(spacing: 8) {
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                HStack {
                    Text(current.isEmpty ? "正在准备…" : "正在解析：\(current)")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text("\(done)/\(total)")
                        .monospacedDigit()
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }

        case .finished(_, let body, _):
            ScrollView {
                Text(body)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 220)
        }
    }
}

/// 底部批量操作栏外壳：已选计数 + 锁定原因 + 动作区（调用方给）+ 清除按钮。
/// 发票库与主体页共用，避免两份复制各自漂移。
struct BatchBar<Actions: View>: View {
    let count: Int
    var lockLabel: String? = nil
    let onClear: () -> Void
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(spacing: 12) {
            Label {
                Text("\(count) 张已选择")
                    .contentTransition(.numericText(value: Double(count)))
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.tint)
            }

            Spacer()

            if let lockLabel {
                Label(lockLabel, systemImage: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            actions()

            Button(action: onClear) {
                Image(systemName: "xmark")
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("清除选择")
            .help("清除选择")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 560)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay {
            Capsule().stroke(Color.primary.opacity(0.09), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.11), radius: 18, y: 6)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
    }
}

/// 表单字段行：小标签在上、控件在下（弹窗与详情 OSD 同一模式，
/// 占位符只当示例用，不再兼任标签）。
struct FormFieldRow<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            content()
        }
    }
}

// MARK: - 品牌视觉令牌（Hero 卡/详情头共用；弹窗是任务面，用朴素样式）

extension Color {
    /// 品牌渐变三色：蓝 → 紫 → 青。
    static let brandStops: [Color] = [
        Color(red: 0.08, green: 0.32, blue: 0.86),
        Color(red: 0.34, green: 0.18, blue: 0.76),
        Color(red: 0.04, green: 0.56, blue: 0.72)
    ]
    /// 品牌渐变卡内主按钮文字色（白底上的品牌蓝）。
    static let brandButtonText = Color(red: 0.12, green: 0.3, blue: 0.76)
}

extension LinearGradient {
    /// 品牌主渐变（topLeading → bottomTrailing）。
    static let brand = LinearGradient(colors: Color.brandStops,
                                      startPoint: .topLeading,
                                      endPoint: .bottomTrailing)
}

extension ReimburseStatus {
    /// 导出记录 Hero 卡的状态渐变（品牌基调按状态偏移）。
    var heroStops: [Color] {
        switch self {
        case .pending:
            return [
                Color(red: 0.10, green: 0.30, blue: 0.80),
                Color(red: 0.36, green: 0.20, blue: 0.72),
                Color(red: 0.05, green: 0.52, blue: 0.70)
            ]
        case .exported:
            return [
                Color(red: 0.04, green: 0.38, blue: 0.86),
                Color(red: 0.18, green: 0.28, blue: 0.78),
                Color(red: 0.02, green: 0.62, blue: 0.72)
            ]
        case .reimbursed:
            return [
                Color(red: 0.03, green: 0.52, blue: 0.42),
                Color(red: 0.04, green: 0.40, blue: 0.58),
                Color(red: 0.12, green: 0.64, blue: 0.54)
            ]
        }
    }
}

extension Font {
    /// Hero 卡主视觉金额（原 32/30/28/27 多档收敛为一档）。
    static let heroAmount = Font.system(size: 30, weight: .bold, design: .rounded)
}

/// 弹窗统一头部：图标 + 标题 + 副标题 + 可选尾部动作。
/// 弹窗是任务面，用朴素样式；品牌渐变只出现在内容区 Hero 卡。
struct SheetHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: Color
    let trailing: () -> Trailing

    init(title: String,
         subtitle: String,
         systemImage: String,
         tint: Color = .accentColor,
         @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.tint = tint
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(tint.opacity(0.12))
                Image(systemName: systemImage)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.title2.weight(.bold))
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(20)
        .accessibilityElement(children: .contain)
    }
}

extension SheetHeader where Trailing == EmptyView {
    /// 无尾部动作的便捷构造（纯表单弹窗用）。
    init(title: String, subtitle: String, systemImage: String, tint: Color = .accentColor) {
        self.init(title: title, subtitle: subtitle, systemImage: systemImage, tint: tint) {
            EmptyView()
        }
    }
}

/// sheet 式保存面板：在主窗口内呈现，回调返回所选 URL（取消为 nil）。
/// 替代 runModal —— 不再冻结整个事件循环，面板期间界面动画不中断。
///
/// 锚点取最外层窗口，并等它身上的 sheet 拆完再挂：调用方常处在即将关闭的表单/告警里
/// （此时 keyWindow 就是那个 sheet），面板挂上去会随之一同被拆掉——回调拿到非 OK，
/// 导出无声取消；而窗口身上还压着 sheet 时立即挂，会被 AppKit 丢弃、回调永不触发。
func presentSavePanel(_ panel: NSSavePanel, completion: @escaping (URL?) -> Void) {
    let runModal = { completion(panel.runModal() == .OK ? panel.url : nil) }
    guard let key = NSApp.keyWindow ?? NSApp.mainWindow else { return runModal() }
    var anchor = key
    while let parent = anchor.sheetParent { anchor = parent }

    let deadline = Date().addingTimeInterval(1)
    func present() {
        // SwiftUI 告警窗不一定计入 attachedSheet，可见的 sheet 窗口一并算
        let liveSheet = anchor.attachedSheet != nil || NSApp.windows.contains { window in
            guard window.isVisible, window !== anchor else { return false }
            var top = window
            while let parent = top.sheetParent { top = parent }
            return top === anchor
        }
        if liveSheet {
            guard Date() < deadline else { return runModal() }   // 等不到（异常）：退回模态面板，不卡流程
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: present)
        } else {
            panel.beginSheetModal(for: anchor) { response in
                completion(response == .OK ? panel.url : nil)
            }
        }
    }
    present()
}

/// 删除涉及已导出记录时的补充说明（单张/批量、发票库/记录页共用）。
func exportedRecordDeleteNote(for invoices: [Invoice]) -> String {
    var titles: [String] = []
    for invoice in invoices {
        guard let group = invoice.group, group.status == .exported,
              !titles.contains(group.title) else { continue }
        titles.append(group.title)
    }
    guard !titles.isEmpty else { return "" }
    let names = titles.map { "「\($0)」" }.joined(separator: "、")
    return "\n\n涉及已导出记录\(names)：删除后这些记录作废，其余发票退回未报销，需要重新导出。"
}

import SwiftUI
import SwiftData
import AppKit
import UniformTypeIdentifiers

/// 应用主界面：单个 NavigationSplitView。
///   左栏：数据看板入口 + 报销分组列表（统一 SidebarSelection）
///   中栏：选中看板时显示 DashboardView；选中分组时显示该分组的发票列表
///   右栏：选中分组下某张发票的详情
struct InvoiceWorkspaceView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \ReimburseGroup.createdAt, order: .reverse) private var groups: [ReimburseGroup]
    @Query(sort: \ReimburseEntity.createdAt) private var entities: [ReimburseEntity]
    @Query private var allInvoices: [Invoice]

    @State private var selection: SidebarSelection = .library
    @State private var selectedInvoice: Invoice?
    @State private var selectedInvoiceCount = 0
    @State private var searchText: String = ""
    /// 发票库筛选档位（上提至此：侧栏「待建档」行直达该档）。
    @State private var libraryFilter: LibraryFilter = .overview
    @State private var editingGroup: ReimburseGroup?
    @State private var pendingDeleteGroup: ReimburseGroup?
    @State private var pendingPackageExport: ReimburseGroup?
    @State private var exportWarning: String?
    @State private var operationError: String?
    @State private var processingMessage: String?
    /// 导入过程面板（手动导入/手动同步全程、启动同步的结果交代）。
    /// 外壳统一挂载：不随中栏切换消失，模态期间挡住侧栏快捷键。
    @State private var importPanel: ImportPanelState?
    /// 列表列理想宽度：SwiftUI 不记住拖动结果，这里把用户上次拖到的
    /// 宽度存进 UserDefaults，启动时作为 ideal 还原（@State 初值只取一次，
    /// 会话内的写入不会反过来扰动当前布局）。
    @State private var listColumnIdeal: CGFloat = InvoiceWorkspaceView.restoreListWidth()

    /// 当前选中的分组对象（由 UUID 反查）。
    private var selectedGroup: ReimburseGroup? {
        if case .group(let id) = selection {
            return groups.first { $0.id == id }
        }
        return nil
    }

    /// 当前选中的报销主体（由 UUID 反查）。
    private var selectedEntity: ReimburseEntity? {
        if case .entity(let id) = selection {
            return entities.first { $0.id == id }
        }
        return nil
    }

    var body: some View {
        GeometryReader { geo in
            // sidebar 固定 280；发票列表与详情使用稳定的原生弹性宽度。
            let contentWidth = max(0, geo.size.width - 280)
            // 宽屏按比例分配：列表列上限 = 剩余宽度的 42%（不小于 900），
            // 详情列不设上限、吃掉全部余量——避免宽屏右侧留白。
            let listColumnMax = max(900, contentWidth * 0.42)
            // 链过长会触发表达式类型检查超时：拆成两段。
            let chromed = NavigationSplitView {
                // 侧栏锁定固定宽度（280：给主体行的名称 + 税号副标题
                // 留足一行空间），不可拖动。
                GroupListView(
                    groups: groups,
                    selection: $selection,
                    searchText: $searchText,
                    isProcessing: processingMessage != nil,
                    onEdit: { editingGroup = $0 },
                    onExportPackage: requestPackageExport,
                    onDelete: { pendingDeleteGroup = $0 },
                    onOpenPendingQueue: openPendingQueue
                )
                .navigationSplitViewColumnWidth(280)
            } content: {
                // 中栏
                switch selection {
                case .dashboard:
                    // 看板时中栏占满（无右栏），用 fixed 全宽。
                    DashboardView()
                        .navigationSplitViewColumnWidth(contentWidth)
                case .taobao:
                    // 对账页与看板同款布局：中栏占满，明细都在主区域。
                    TaobaoReconcileView()
                        .navigationSplitViewColumnWidth(contentWidth)
                case .entity:
                    // 主体视图：主客易位后的日常主工作区（未报销圈选 → 直接导出）。
                    if let selectedEntity {
                        EntityWorkspaceView(
                            entity: selectedEntity,
                            selectedInvoice: $selectedInvoice,
                            selectedInvoiceCount: $selectedInvoiceCount,
                            searchText: $searchText,
                            processingMessage: $processingMessage
                        )
                        .navigationSplitViewColumnWidth(
                            min: 460, ideal: listColumnIdeal, max: listColumnMax
                        )
                        .background { ColumnWidthProbe() }
                    }
                case .library, .group:
                    InvoiceListView(
                        group: selectedGroup,
                        isLibrary: selection == .library,
                        selectedInvoice: $selectedInvoice,
                        selectedInvoiceCount: $selectedInvoiceCount,
                        searchText: $searchText,
                        libraryFilter: $libraryFilter,
                        processingMessage: $processingMessage,
                        importPanel: $importPanel,
                        onExportPackage: requestPackageExport
                    )
                    .navigationSplitViewColumnWidth(
                        min: 460, ideal: listColumnIdeal, max: listColumnMax
                    )
                    .background { ColumnWidthProbe() }
                }
            } detail: {
                // 看板/对账的内容全在中栏展开：右栏收成 0 宽，
                // 不再渲染占位装饰卡。
                if case .dashboard = selection {
                    Color.clear
                        .navigationSplitViewColumnWidth(min: 0, ideal: 0, max: 0)
                } else if case .taobao = selection {
                    Color.clear
                        .navigationSplitViewColumnWidth(min: 0, ideal: 0, max: 0)
                } else {
                    Group {
                        if let selectedInvoice {
                            InvoiceDetailView(invoice: selectedInvoice)
                        } else if selectedInvoiceCount > 1 {
                            WorkspaceDetailPlaceholder(
                                title: "已选择 \(selectedInvoiceCount) 张发票",
                                description: "用底部操作栏批量处理",
                                systemImage: "checkmark.circle.fill",
                                tint: .blue
                            )
                        } else {
                            WorkspaceDetailPlaceholder(
                                title: "未选择发票",
                                description: "选择一张发票查看识别结果与 PDF 原文",
                                systemImage: "doc.text.magnifyingglass",
                                tint: .accentColor
                            )
                        }
                    }
                    .navigationSplitViewColumnWidth(
                        min: 380, ideal: 680, max: .infinity
                    )
                }
            }
            .sheet(item: $editingGroup) { group in
                CreateGroupSheet(group: group) { title, reason, date in
                    updateGroup(group, title: title, reason: reason, date: date)
                }
            }
            return chromed
            .alert("删除报销记录？",
                   isPresented: Binding(
                    get: { pendingDeleteGroup != nil },
                    set: { if !$0 { pendingDeleteGroup = nil } }),
                   presenting: pendingDeleteGroup) { group in
                Button("删除", role: .destructive) {
                    pendingDeleteGroup = nil
                    deleteGroup(group)
                }
                Button("取消", role: .cancel) { pendingDeleteGroup = nil }
            } message: { group in
                Text("将删除“\(group.title)”。其中 \(group.invoices.count) 张发票会退回未报销，PDF 原件继续保留。")
            }
            .alert("导出检查",
                   isPresented: Binding(
                    get: { exportWarning != nil },
                    set: {
                        if !$0 {
                            exportWarning = nil
                            pendingPackageExport = nil
                        }
                    })) {
                Button("仍要导出") {
                    let group = pendingPackageExport
                    pendingPackageExport = nil
                    exportWarning = nil
                    if let group { performPackageExport(group) }
                }
                Button("取消", role: .cancel) {
                    pendingPackageExport = nil
                    exportWarning = nil
                }
            } message: {
                Text(exportWarning ?? "")
            }
            .alert(operationError?.alertTitle(fallback: "操作失败") ?? "操作失败", isPresented: Binding(
                get: { operationError != nil },
                set: { if !$0 { operationError = nil } })) {
                Button("好", role: .cancel) { operationError = nil }
            } message: {
                Text(operationError ?? "")
            }
            .onChange(of: selection) { _, _ in
                withAnimation(feedbackAnimation) {
                    selectedInvoice = nil
                    selectedInvoiceCount = 0
                }
            }
            // 菜单栏「文件 › 导入发票…」：先回发票库，下一帧再让列表弹导入面板。
            .onReceive(NotificationCenter.default.publisher(for: .importInvoices)) { _ in
                requestImport()
            }
            #if DEBUG
            .onReceive(NotificationCenter.default.publisher(for: .demoImportPanel)) { note in
                let hasFailure = note.userInfo?["hasFailure"] as? Bool ?? false
                Task { await demoSyncPanel(hasFailure: hasFailure) }
            }
            #endif
            // 侧栏「待建档」行的直达入口：发票库 + 待建档档。
            .focusedSceneValue(\.sidebarSelection, $selection)
            .background { sidebarShortcuts }
            .task {
                // 启动清理：幂等维持直接导出口径——清除「未导出」记录
                // （票退回未报销；staged migration 不承担数据口径修正，
                // 见 InvoiceSchema 的禁忌说明）。正常库为空操作。
                purgePendingGroupsIfNeeded()
                // 启动同步监控文件夹：未配置则跳过。过程走轻量浮层一闪而过；
                // 有新增或有失败时弹不可跳过的结果面板，交代「票从哪来、去了哪」
                // （平静的同步不打扰——与使用方确认的策略）；启动失败
                // （文件夹失效等）仍静默，设置页「上次同步」有记录。
                if WatchFolderConfig.folderURL != nil {
                    processingMessage = "正在同步监控文件夹…"
                    WatchFolderSyncService.sync(context: context) { result in
                        processingMessage = nil
                        guard case .success(let summary) = result,
                              summary.added > 0 || summary.failed > 0 || !summary.note.isEmpty
                        else { return }
                        importPanel = .finished(
                            title: "监控文件夹同步完成",
                            body: syncPanelBody(summary),
                            hasProblem: summary.failed > 0 || !summary.note.isEmpty)
                    }
                }
                // 解析器升级后的自动补全：静默补齐未报销发票的空字段。
                autoFillEmptyFieldsIfNeeded()
            }
            .overlay {
                if let processingMessage {
                    HStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.small)
                        Text(processingMessage)
                            .font(.callout)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(.regularMaterial,
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.12), radius: 18, y: 6)
                    .transition(processingTransition)
                    .accessibilityElement(children: .combine)
                }
            }
            .animation(feedbackAnimation, value: processingMessage != nil)
            // 导入过程面板挂在浮层之上：模态挡交互，完成态点「好」解除。
            .overlay {
                if let importPanel {
                    ImportProgressPanel(state: importPanel) {
                        withAnimation(feedbackAnimation) {
                            self.importPanel = nil
                        }
                    }
                    .transition(processingTransition)
                }
            }
            .animation(feedbackAnimation, value: importPanel)
        }
    }

    private func updateGroup(_ group: ReimburseGroup,
                             title: String,
                             reason: String,
                             date: Date) -> Bool {
        guard group.status != .reimbursed,
              processingMessage == nil else { return false }
        let previous = (group.title, group.reason, group.date)
        group.title = title
        group.reason = reason
        group.date = date
        do {
            try context.save()
            return true
        } catch {
            group.title = previous.0
            group.reason = previous.1
            group.date = previous.2
            operationError = error.localizedDescription
            return false
        }
    }

    private func deleteGroup(_ group: ReimburseGroup) {
        guard processingMessage == nil else {
            operationError = "当前正在处理发票，请完成后再删除。"
            return
        }
        guard group.status != .reimbursed else {
            operationError = "已报销的记录是存档，不能删除。"
            return
        }
        let shouldResetSelection = selection == .group(group.id)
        let shouldClearInvoice = selectedInvoice?.group?.id == group.id
        let invoices = Array(group.invoices)
        do {
            try context.save()
            if !invoices.isEmpty, !Invoice.reassign(invoices, to: nil) {
                throw NSError(
                    domain: "InvoiceWorkspace",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "记录中的发票无法解除归属"]
                )
            }
            context.delete(group)
            try context.save()
        } catch {
            context.rollback()
            operationError = error.localizedDescription
            return
        }
        withAnimation(feedbackAnimation) {
            if shouldResetSelection {
                selection = .library
            }
            if shouldClearInvoice {
                selectedInvoice = nil
                selectedInvoiceCount = 0
            }
        }
    }

    /// 侧栏快捷键：⌘4…⌘9 按侧栏顺序切换报销主体（⌘1–3 已入菜单栏「前往」）。
    /// 用隐藏按钮的 keyboardShortcut 实现——窗口级生效、不依赖焦点
    /// （文本输入框获得焦点时除外，为系统保留行为）。
    /// 导入面板打开期间不挂载：快捷键不受遮罩拦截，需在此挡住。
    @ViewBuilder
    private var sidebarShortcuts: some View {
        if importPanel == nil {
            Group {
                ForEach(Array(orderedEntityIDs.prefix(6).enumerated()), id: \.offset) { index, entityID in
                    Button("报销主体 \(index + 4)") { selection = .entity(entityID) }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 4)")),
                                          modifiers: .command)
                }
            }
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }

    /// 侧栏「待建档」直达：切到发票库并选中「待建档」档。
    private func openPendingQueue() {
        withAnimation(feedbackAnimation) {
            selection = .library
            libraryFilter = .unmatched
        }
    }

    /// 发起导入：先回发票库，下一帧再让列表弹导入面板（两段式保证视图已挂载）。
    private func requestImport() {
        withAnimation(feedbackAnimation) { selection = .library }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .openImporter, object: nil)
        }
    }

    #if DEBUG
    /// DEBUG 演示（菜单「帮助」触发）：不碰真实数据，把启动同步的
    /// 导入面板完整走一遍——扫描 → 逐文件解析 → 结果交代。
    /// 摘要数字自洽：扫描 37 = 内容重复 29 + 候选 8（面板逐个走的就是这 8 个）。
    private func demoSyncPanel(hasFailure: Bool) async {
        guard importPanel == nil else { return }   // 已在演示/导入中则忽略
        let files = [
            "26000000000000000101.pdf",
            "电子发票_26000000000000000102.pdf",
            "微信图片_20261008_发票.jpg.pdf",
            "scan_20261008_001.pdf",
            "digital_26000000000000000103.pdf",
            "26000000000000000104.pdf",
            "PO票据1002_打印.pdf",
            "发票_打印版_最终v2.pdf"
        ]
        importPanel = .importing(title: "同步监控文件夹", stage: .scanning)
        try? await Task.sleep(for: .seconds(1.0))
        for (index, name) in files.enumerated() {
            importPanel = .importing(title: "同步监控文件夹",
                                     stage: .processing(done: index + 1,
                                                        total: files.count,
                                                        current: name))
            try? await Task.sleep(for: .milliseconds(380))
        }
        try? await Task.sleep(for: .seconds(0.3))
        let summary = WatchFolderSyncService.Summary(
            date: .now,
            scanned: 37,
            added: hasFailure ? 6 : 8,
            skippedContent: 29,
            duplicated: 0,
            failed: hasFailure ? 2 : 0,
            note: hasFailure
                ? "首条失败：scan_20261008_001.pdf — 无法读取 PDF 或未检测到文本层"
                : ""
        )
        importPanel = .finished(title: "监控文件夹同步完成",
                                body: syncPanelBody(summary),
                                hasProblem: hasFailure)
    }
    #endif

    /// 解析器升级后的自动校正：对全部未报销发票静默重识别。
    /// 补空字段，并修正个人票误记的购方、被截断的法定全称
    /// （ImportService.mergeRecognition）。已手改成别的税号的不覆盖。
    /// - 只碰未报销（group == nil）的发票：已导出/已报销记录是存档，
    ///   自动改存档数据（尤其翻转状态会撞上启动清理的 pending 禁忌）。
    /// - 由 FapiaoParser.parserVersion 门控：版本号变化后的首个启动跑一遍，
    ///   避免每次启动对认不出的 PDF 反复 OCR。先记版本再跑，防中断重试循环。
    private func autoFillEmptyFieldsIfNeeded() {
        let key = "IM.autoFillParserVersion"
        let current = FapiaoParser.parserVersion
        guard UserDefaults.standard.integer(forKey: key) < current else { return }
        UserDefaults.standard.set(current, forKey: key)

        // 截断的全称各字段都非空，不能只挑有空字段的票。
        let candidates = allInvoices.filter { $0.group == nil }
        guard !candidates.isEmpty else { return }
        try? context.save()
        ImportService.reRecognize(invoices: candidates) { count in
            // 已在主线程。静默完成：补上多少不打扰用户，认不出的留待下次升级。
            try? context.save()
            if count > 0 {
                NSLog("[AutoFill] 已自动补全或校正 \(count) 张发票")
            }
        }
    }

    /// 主体快捷键映射用的侧栏顺序（未报销张数降序、其次建档时间，
    /// 与 GroupListView.orderedEntities 同一口径）。
    private var orderedEntityIDs: [UUID] {
        let index = EntityTitleMatcher.index(entities.map(\.snapshot))
        var pending: [UUID: Int] = [:]
        for invoice in allInvoices where invoice.group == nil {
            if let entity = EntityTitleMatcher.resolve(invoice.titleSnapshot, in: index) {
                pending[entity.id, default: 0] += 1
            }
        }
        return entities.sorted {
            let a = pending[$0.id] ?? 0
            let b = pending[$1.id] ?? 0
            if a != b { return a > b }
            return $0.createdAt < $1.createdAt
        }
        .map(\.id)
    }

    /// 幂等清理「未导出」记录：直接导出模型下该态不应落库
    /// （staged migration 在无版本库上不执行，此处兜底；正常库为空操作）。
    private func purgePendingGroupsIfNeeded() {
        let pendingRaw = ReimburseStatus.pending.rawValue
        let descriptor = FetchDescriptor<ReimburseGroup>(
            predicate: #Predicate { $0.statusValue == pendingRaw }
        )
        guard let pending = try? context.fetch(descriptor), !pending.isEmpty else { return }
        for group in pending {
            for invoice in group.invoices {
                invoice.group = nil
            }
            context.delete(group)
        }
        do {
            try context.save()
            NSLog("[InvoiceStore] 已清除 \(pending.count) 条未导出记录（发票退回未报销）")
        } catch {
            context.rollback()
            operationError = "未导出记录清理失败：\(error.localizedDescription)"
        }
    }

    /// 两个入口共用同一套导出校验与保存流程。
    private func requestPackageExport(_ group: ReimburseGroup) {
        guard processingMessage == nil else {
            operationError = "当前正在处理发票，请完成后再导出。"
            return
        }
        guard !group.invoices.isEmpty else {
            operationError = "这份记录还没有发票，无法导出。"
            return
        }
        let report = ExportValidator.validate(group: group,
                                              entities: entities.map(\.snapshot))
        if report.hasBlockingIssues {
            if let first = report.blockingIssues.first {
                searchText = ""
                selection = .group(group.id)
                selectedInvoice = first.invoice
            }
            operationError = "以下问题必须先处理，无法继续导出：\n\n"
                + ExportValidator.Report(issues: report.blockingIssues).message
            return
        }
        if report.hasIssues {
            pendingPackageExport = group
            exportWarning = "发现以下问题，确认仍要导出吗？\n\n" + report.message
        } else {
            performPackageExport(group)
        }
    }

    private func performPackageExport(_ group: ReimburseGroup) {
        let panel = NSSavePanel()
        panel.title = "导出报销包"
        panel.nameFieldStringValue = ReimbursementPackageExporter.suggestedFilename(group)
        panel.allowedContentTypes = [UTType(importedAs: "public.zip-archive")]
        panel.canCreateDirectories = true
        presentSavePanel(panel) { url in
            guard let url else { return }

            do {
                try context.save()
                try ReimbursementPackageExporter.export(group: group, to: url)
            } catch {
                operationError = error.localizedDescription
                return
            }

            let previousStatus = group.status
            group.markExported()
            do {
                try context.save()
            } catch {
                group.status = previousStatus
                operationError = "报销包已生成，但记录状态未能保存：\(error.localizedDescription)"
            }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    private var feedbackAnimation: Animation? {
        reduceMotion ? nil : .snappy(duration: 0.25, extraBounce: 0)
    }

    private var processingTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .scale(scale: 0.97).combined(with: .opacity)
    }

    // MARK: - 列表列宽度记忆

    fileprivate static let listWidthKey = "IM.listColumnWidth"

    /// 读取上次保存的列表列宽；夹在 [500, 1100] 内，防旧值/异常值越界。
    private static func restoreListWidth() -> CGFloat {
        let saved = UserDefaults.standard.double(forKey: listWidthKey)
        guard saved > 0 else { return 560 }
        return CGFloat(min(max(saved, 500), 1100))
    }
}

/// 列表列宽度探针：挂在发票库/主体视图上，把当前列宽写入
/// UserDefaults 供下次启动还原（拖动分隔条时逐帧写入，量级可忽略）。
private struct ColumnWidthProbe: View {
    var body: some View {
        GeometryReader { geo in
            Color.clear
                .onChange(of: geo.size.width) { _, width in
                    guard width > 0 else { return }
                    UserDefaults.standard.set(
                        width, forKey: InvoiceWorkspaceView.listWidthKey
                    )
                }
        }
    }
}

private struct WorkspaceDetailPlaceholder: View {
    let title: String
    let description: String
    let systemImage: String
    let tint: Color

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    tint.opacity(0.055),
                    Color.purple.opacity(0.025),
                    Color.clear
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.1))
                        .frame(width: 92, height: 92)
                    Circle()
                        .stroke(tint.opacity(0.18), lineWidth: 1)
                        .frame(width: 112, height: 112)
                    Image(systemName: systemImage)
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(tint)
                }
                .accessibilityHidden(true)

                VStack(spacing: 6) {
                    Text(title)
                        .font(.title2.weight(.semibold))
                    Text(description)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(30)
            .background(.ultraThinMaterial,
                        in: RoundedRectangle(cornerRadius: 22,
                                             style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(Color.primary.opacity(0.07), lineWidth: 1)
            }
            .shadow(color: tint.opacity(0.08), radius: 6, y: 2)
        }
        .accessibilityElement(children: .combine)
    }
}

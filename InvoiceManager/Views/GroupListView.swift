import SwiftUI
import SwiftData

/// 左栏：工作区入口 + 报销主体（第一层工作对象）+ 导出记录存档（按状态分段）。
/// 主客易位：主体是日常心智的入口（“以某主体身份报销”）；导出记录在
/// 「导出报销包」成功那一刻自动生成，不再有任何先建容器再装票的入口。
struct GroupListView: View {
    let groups: [ReimburseGroup]
    @Binding var selection: SidebarSelection
    @Binding var searchText: String
    let isProcessing: Bool
    let onEdit: (ReimburseGroup) -> Void
    let onExportPackage: (ReimburseGroup) -> Void
    let onDelete: (ReimburseGroup) -> Void
    /// 侧栏「待建档」行直达：切发票库 + 选中「待建档」档（由工作区执行）。
    var onOpenPendingQueue: () -> Void = {}
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query private var invoices: [Invoice]
    @Query(sort: \ReimburseEntity.createdAt) private var entities: [ReimburseEntity]
    @State private var saveError: String?
    @State private var pendingReimburseGroup: ReimburseGroup?
    @State private var showEntityManager = false
    @State private var editingEntityDraft: EntityDraft?
    @State private var editingEntityTarget: ReimburseEntity?
    @State private var pendingDeleteEntity: ReimburseEntity?

    // MARK: - 派生归属统计

    private var entityIndex: [String: ReimburseEntitySnapshot] {
        EntityTitleMatcher.index(entities.map(\.snapshot))
    }

    /// 主体 → 覆盖发票数。
    private var coverageCounts: [UUID: Int] {
        let index = entityIndex
        var counts: [UUID: Int] = [:]
        for invoice in invoices {
            if let entity = EntityTitleMatcher.resolve(invoice.titleSnapshot, in: index) {
                counts[entity.id, default: 0] += 1
            }
        }
        return counts
    }

    /// 主体 → 未报销（未进任何批次）张数；侧栏排序与徽章用。
    private var unreimbursedCounts: [UUID: Int] {
        let index = entityIndex
        var counts: [UUID: Int] = [:]
        for invoice in invoices where invoice.group == nil {
            if let entity = EntityTitleMatcher.resolve(invoice.titleSnapshot, in: index) {
                counts[entity.id, default: 0] += 1
            }
        }
        return counts
    }

    /// 未归入任何主体的发票数（待建档）。
    private var unmatchedCount: Int {
        let index = entityIndex
        return invoices.lazy.filter {
            EntityTitleMatcher.resolve($0.titleSnapshot, in: index) == nil
        }.count
    }

    /// 主体排序：未报张数降序（工作对象优先），其次建档时间。
    private var orderedEntities: [ReimburseEntity] {
        entities.sorted { a, b in
            let ua = unreimbursedCounts[a.id] ?? 0
            let ub = unreimbursedCounts[b.id] ?? 0
            if ua != ub { return ua > ub }
            return a.createdAt < b.createdAt
        }
    }

    private var filtered: [ReimburseGroup] {
        guard !searchText.isEmpty else { return groups }
        return groups.filter {
            $0.title.localizedCaseInsensitiveContains(searchText)
            || $0.reason.localizedCaseInsensitiveContains(searchText)
        }
    }

    /// 按状态分组：未导出 / 已导出 / 已报销 三段（未处理的排前面）。
    private func groups(of status: ReimburseStatus) -> [ReimburseGroup] {
        filtered.filter { $0.status == status }
    }

    /// 记录的主体标签：组内票全部同主体 → 名称；混合 → 多主体；空记录 → 不显示。
    private func entityLabel(for group: ReimburseGroup) -> String? {
        let names = Set(group.invoices.compactMap {
            EntityTitleMatcher.resolve($0.titleSnapshot, in: entityIndex)?.name
        })
        switch names.count {
        case 0: return nil
        case 1: return names.first
        default: return "多主体"
        }
    }

    private var selectedGroup: ReimburseGroup? {
        guard case .group(let id) = selection else { return nil }
        return groups.first { $0.id == id }
    }

    var body: some View {
        List(selection: $selection) {
            Section("常用") {
                SidebarDestinationRow(
                    title: "发票库",
                    subtitle: unassignedCount == 0
                        ? "没有待处理的发票"
                        : "\(unassignedCount) 张未报销",
                    icon: "tray.full.fill",
                    tint: unassignedCount == 0 ? .blue : .orange,
                    count: invoices.count,
                    shortcut: "⌘1"
                )
                .tag(SidebarSelection.library)

                SidebarDestinationRow(
                    title: "统计",
                    subtitle: "钱花在了哪",
                    icon: "chart.pie.fill",
                    tint: .purple,
                    shortcut: "⌘2"
                )
                    .tag(SidebarSelection.dashboard)

                SidebarDestinationRow(
                    title: "淘宝对账",
                    subtitle: "查发票开齐了没",
                    icon: "cart.fill",
                    tint: .green,
                    shortcut: "⌘3"
                )
                    .tag(SidebarSelection.taobao)
            }

            // 报销主体：第一层工作对象。
            Section("报销主体") {
                if orderedEntities.isEmpty {
                    Text("建好主体后，同税号的发票自动归入")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .selectionDisabled()
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(Array(orderedEntities.enumerated()), id: \.element.id) { index, entity in
                        EntitySidebarRow(
                            entity: entity,
                            invoiceCount: coverageCounts[entity.id] ?? 0,
                            unreimbursedCount: unreimbursedCounts[entity.id] ?? 0,
                            shortcut: index < 6 ? "⌘\(index + 4)" : nil
                        )
                        .tag(SidebarSelection.entity(entity.id))
                        .contextMenu {
                            Button {
                                editingEntityTarget = entity
                                editingEntityDraft = entity.draft
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }
                            Divider()
                            Button(role: .destructive) {
                                pendingDeleteEntity = entity
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }

                if unmatchedCount > 0 {
                    Button(action: onOpenPendingQueue) {
                        SidebarDestinationRow(
                            title: "待建档",
                            subtitle: "点开直达待处理列表",
                            icon: "questionmark.folder.fill",
                            tint: .warningText,
                            count: unmatchedCount
                        )
                    }
                    .buttonStyle(.plain)
                    .selectionDisabled()
                    .listRowBackground(Color.clear)
                }
            }

            // 导出记录：一次报销的存档（「导出报销包」成功时自动生成）。
            ForEach(ReimburseStatus.allCases) { status in
                let list = groups(of: status)
                if !list.isEmpty {
                    Section {
                        ForEach(list) { group in
                            GroupRow(group: group, entityLabel: entityLabel(for: group))
                                .tag(SidebarSelection.group(group.id))
                                .contextMenu { contextMenu(for: group) }
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Image(systemName: status.systemImage)
                                .foregroundStyle(status.color)
                            Text(status.displayName)
                            Spacer()
                            Text("\(list.count)")
                                .monospacedDigit()
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $searchText, placement: .sidebar, prompt: "搜索发票和记录")
        .navigationTitle("发票管理")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if let selectedGroup {
                    Button {
                        onEdit(selectedGroup)
                    } label: {
                        Label("编辑记录", systemImage: "pencil")
                    }
                    .disabled(selectedGroup.status == .reimbursed
                              || isProcessing)
                }
                Button {
                    showEntityManager = true
                } label: {
                    Label("报销主体…", systemImage: "building.2")
                }
            }
        }
        .sheet(isPresented: $showEntityManager) {
            EntityManagementView()
        }
        .sheet(item: $editingEntityDraft) { draft in
            EntityEditSheet(draft: draft) { name, taxCode in
                saveEntity(draft: draft, name: name, taxCode: taxCode)
            }
        }
        .alert("删除报销主体？",
               isPresented: Binding(
                get: { pendingDeleteEntity != nil },
                set: { if !$0 { pendingDeleteEntity = nil } }),
               presenting: pendingDeleteEntity) { entity in
            Button("删除", role: .destructive) {
                pendingDeleteEntity = nil
                deleteEntity(entity)
            }
            Button("取消", role: .cancel) { pendingDeleteEntity = nil }
        } message: { entity in
            let count = coverageCounts[entity.id] ?? 0
            return Text(count > 0
                ? "将删除“\(entity.name)”。其下 \(count) 张发票的购方抬头将回到「待建档」，发票本身不受影响。"
                : "将删除“\(entity.name)”。当前没有发票归属到该主体。")
        }
        .alert(saveError?.alertTitle(fallback: "保存失败") ?? "保存失败",
               isPresented: Binding(
                get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("好", role: .cancel) { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
        .alert("完成报销？",
               isPresented: Binding(
                get: { pendingReimburseGroup != nil },
                set: { if !$0 { pendingReimburseGroup = nil } }),
               presenting: pendingReimburseGroup) { group in
            Button("完成报销") {
                pendingReimburseGroup = nil
                setStatus(group, .reimbursed)
            }
            Button("取消", role: .cancel) { pendingReimburseGroup = nil }
        } message: { _ in
            Text("完成后记录会锁定，不能再修改，也无法撤销。")
        }
    }

    /// 右键菜单：导出报销包 + 按当前状态智能显示状态切换项 + 删除。
    @ViewBuilder
    private func contextMenu(for group: ReimburseGroup) -> some View {
        Button("编辑") { onEdit(group) }
            .disabled(group.status == .reimbursed || isProcessing)
        Button("导出") { onExportPackage(group) }
            .disabled(group.invoices.isEmpty || isProcessing)
        if group.status == .exported {
            Divider()
            Button("完成报销") { pendingReimburseGroup = group }
                .disabled(isProcessing)
        }
        Divider()
        Button("删除", role: .destructive) { onDelete(group) }
            .disabled(group.status == .reimbursed || isProcessing)
    }

    /// 设置分组状态并持久化。
    private func setStatus(_ group: ReimburseGroup, _ status: ReimburseStatus) {
        guard !isProcessing else { return }
        let previous = group.status
        group.status = status
        do {
            try context.save()
        } catch {
            group.status = previous
            saveError = error.localizedDescription
        }
    }

    // MARK: - 主体编辑/删除（与 EntityManagementView 同一保存纪律）

    private func saveEntity(draft: EntityDraft, name: String, taxCode: String) -> Bool {
        let normalized = EntityTitleMatcher.normalize(taxCode)
        if let normalized,
           entities.contains(where: {
               $0.id != editingEntityTarget?.id
                   && EntityTitleMatcher.normalize($0.taxCode) == normalized
           }) {
            saveError = "该税号已建档为其他主体。"
            return false
        }
        if entities.contains(where: {
            $0.id != editingEntityTarget?.id
                && EntityTitleMatcher.trimmedName($0.name) == EntityTitleMatcher.trimmedName(name)
        }) {
            saveError = "已存在同名主体「\(name)」。"
            return false
        }
        if let target = editingEntityTarget {
            let previous = (target.name, target.taxCode)
            target.name = name
            target.taxCode = normalized
            do {
                try context.save()
                return true
            } catch {
                target.name = previous.0
                target.taxCode = previous.1
                saveError = error.localizedDescription
                return false
            }
        } else {
            let entity = ReimburseEntity(name: name, taxCode: normalized)
            context.insert(entity)
            do {
                try context.save()
                return true
            } catch {
                context.delete(entity)
                saveError = error.localizedDescription
                return false
            }
        }
    }

    private func deleteEntity(_ entity: ReimburseEntity) {
        context.delete(entity)
        do {
            try context.save()
            // 删除后若正停在该主体视图，退回发票库。
            if case .entity(let id) = selection, id == entity.id {
                selection = .library
            }
        } catch {
            context.rollback()
            saveError = error.localizedDescription
        }
    }

    private var unassignedCount: Int {
        invoices.lazy.filter { $0.group == nil }.count
    }
}

private struct GroupRow: View {
    let group: ReimburseGroup
    /// 组内票派生的主体标签（同主体 → 名称；混合 → 多主体；nil 不显示）。
    var entityLabel: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(group.status.color.opacity(0.13))
                Image(systemName: group.status == .reimbursed
                      ? "checkmark.folder.fill" : "folder.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(group.status.color)
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(group.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("¥\(group.totalAmount, specifier: "%.2f")")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .contentTransition(.numericText(value: group.totalAmount))
                }
                HStack(spacing: 5) {
                    Text(group.status.displayName)
                        .foregroundStyle(group.status.color)
                    Text("·")
                    Label("\(group.invoices.count) 张", systemImage: "doc.text")
                    if let entityLabel {
                        Text("·")
                        Label(entityLabel, systemImage: "building.2.fill")
                            .foregroundStyle(entityLabel == "多主体"
                                             ? Color.orange
                                             : Color.accentColor)
                    }
                    if !group.reason.isEmpty {
                        Text("·")
                        Text(group.reason).lineLimit(1)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 5)
        .background(
            Color.primary.opacity(isHovered ? 0.045 : 0),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12),
                   value: isHovered)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(group.title)，\(group.status.displayName)，"
            + "\(group.invoices.count) 张发票，"
            + "\(String(format: "%.2f", group.totalAmount)) 元"
        )
    }
}

/// 侧栏主体行：首字图标 + 名称 + 未报徽章。
private struct EntitySidebarRow: View {
    let entity: ReimburseEntity
    let invoiceCount: Int
    let unreimbursedCount: Int
    /// 快捷键提示（⌘4…⌘9，仅前 6 个主体映射）；nil 不显示。
    var shortcut: String? = nil

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.13))
                Text(String(entity.name.prefix(1)))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(entity.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    Text(unreimbursedCount > 0
                     ? "\(invoiceCount) 张 · 税号 \(entity.taxCode ?? "无")"
                     : "\(invoiceCount) 张 · 都报完了")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    // 税号是结构化编码：中部截断保住头尾（默认截尾会丢校验位）。
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if let shortcut {
                Text(shortcut)
                    .font(.caption2.weight(.medium).monospaced())
                    .foregroundStyle(.tertiary)
            }
            if unreimbursedCount > 0 {
                Text("\(unreimbursedCount)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.accentColor))
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(entity.name)，\(invoiceCount) 张发票，\(unreimbursedCount) 张待报销"
        )
    }
}

private struct SidebarDestinationRow: View {
    let title: String
    let subtitle: String
    let icon: String
    let tint: Color
    var count: Int? = nil
    /// 快捷键提示（如 ⌘1）；nil 不显示。
    var shortcut: String? = nil

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(0.13))
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let shortcut {
                Text(shortcut)
                    .font(.caption2.weight(.medium).monospaced())
                    .foregroundStyle(.tertiary)
            }
            if let count {
                Text("\(count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.075), in: Capsule())
            }
        }
        .padding(.vertical, 2)
    }
}

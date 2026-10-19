import SwiftUI
import SwiftData

/// 主体建档的表单草稿（快速建档 / 手动新建共用）。
struct EntityDraft: Identifiable {
    let id = UUID()
    var name: String
    var taxCode: String

    /// 从未建档抬头预填：名称/税号取自票面。
    init(name: String = "", taxCode: String = "") {
        self.name = name
        self.taxCode = taxCode
    }
}

/// 报销主体管理页：查看、新建、编辑、删除「购方抬头」清单。
/// 派生归属下建档即刻生效；删除主体无级联，其发票自然回到「待建档」。
struct EntityManagementView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \ReimburseEntity.createdAt) private var entities: [ReimburseEntity]
    @Query(sort: \Invoice.createdAt, order: .reverse) private var allInvoices: [Invoice]

    @State private var editingDraft: EntityDraft?
    @State private var editingTarget: ReimburseEntity?
    @State private var pendingDelete: ReimburseEntity?
    @State private var operationError: String?

    /// 主体 → 覆盖发票数（派生匹配实时计算，不存储）。
    private var coverageCounts: [UUID: Int] {
        let index = EntityTitleMatcher.index(entities.map(\.snapshot))
        var counts: [UUID: Int] = [:]
        for invoice in allInvoices {
            if let entity = EntityTitleMatcher.resolve(invoice.titleSnapshot, in: index) {
                counts[entity.id, default: 0] += 1
            }
        }
        return counts
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            List {
                if entities.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "building.2.crop.rectangle")
                            .font(.system(size: 36, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("还没有报销主体")
                            .font(.headline)
                        Text("建好主体后，同税号的发票自动归入；\n未知抬头会出现在「待建档」里。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(entities) { entity in
                            Button {
                                editingTarget = entity
                                editingDraft = entity.draft
                            } label: {
                                row(entity)
                            }
                            .buttonStyle(.plain)
                        }
                        .onDelete { offsets in
                            if let first = offsets.first {
                                pendingDelete = entities[first]
                            }
                        }
                    } header: {
                        Label("已建档 \(entities.count) 个", systemImage: "checkmark.seal")
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .safeAreaInset(edge: .bottom) {
                Button {
                    editingTarget = nil
                    editingDraft = EntityDraft()
                } label: {
                    Label("新建主体", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
        }
        .frame(width: 480, height: 480)
        .sheet(item: $editingDraft) { draft in
            EntityEditSheet(draft: draft) { name, taxCode in
                saveEntity(draft: draft, name: name, taxCode: taxCode)
            }
        }
        .alert("删除报销主体？",
               isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }),
               presenting: pendingDelete) { entity in
            Button("删除", role: .destructive) {
                pendingDelete = nil
                delete(entity)
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: { entity in
            let count = coverageCounts[entity.id] ?? 0
            return Text(count > 0
                ? "将删除“\(entity.name)”。其下 \(count) 张发票的购方抬头将回到「待建档」，发票本身不受影响。"
                : "将删除“\(entity.name)”。当前没有发票归属到该主体。")
        }
        .alert(operationError?.alertTitle(fallback: "操作失败") ?? "操作失败",
               isPresented: Binding(
                get: { operationError != nil },
                set: { if !$0 { operationError = nil } })) {
            Button("好", role: .cancel) { operationError = nil }
        } message: {
            Text(operationError ?? "")
        }
    }

    private func row(_ entity: ReimburseEntity) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.11))
                Text(String(entity.name.prefix(1)))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 3) {
                Text(entity.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(entity.taxCode ?? "没填税号，不自动归类")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            let count = coverageCounts[entity.id] ?? 0
            Text(count > 0 ? "\(count) 张发票" : "暂无发票")
                .font(.caption)
                .foregroundStyle(count > 0 ? .secondary : .tertiary)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private var header: some View {
        SheetHeader(
            title: "报销主体",
            subtitle: "同税号的发票自动归入",
            systemImage: "building.2.fill"
        ) {
            Button("完成") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    // MARK: - 数据操作（insert → save → 失败回滚，沿用现有纪律）

    private func saveEntity(draft: EntityDraft, name: String, taxCode: String) -> Bool {
        let normalized = EntityTitleMatcher.normalize(taxCode)
        // 税号查重（UI 层拦截；matcher 的 index 对同码取后者，靠这里保证不重复）。
        if let normalized,
           entities.contains(where: {
               $0.id != editingTarget?.id
                   && EntityTitleMatcher.normalize($0.taxCode) == normalized
           }) {
            operationError = "该税号已建档为其他主体，请直接使用已有主体或修改税号。"
            return false
        }
        // 同名查重：同名双条目会让「名称兜底匹配」的归属指向不可预期。
        if entities.contains(where: {
            $0.id != editingTarget?.id
                && EntityTitleMatcher.trimmedName($0.name) == EntityTitleMatcher.trimmedName(name)
        }) {
            operationError = "已存在同名主体「\(name)」，请直接使用已有主体（可在其中补填税号）。"
            return false
        }

        if let target = editingTarget {
            let previous = (target.name, target.taxCode)
            target.name = name
            target.taxCode = normalized
            do {
                try context.save()
                return true
            } catch {
                target.name = previous.0
                target.taxCode = previous.1
                operationError = error.localizedDescription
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
                operationError = error.localizedDescription
                return false
            }
        }
    }

    private func delete(_ entity: ReimburseEntity) {
        context.delete(entity)
        do {
            try context.save()
        } catch {
            context.rollback()
            operationError = error.localizedDescription
        }
    }
}

/// 新建 / 编辑主体的表单弹窗。快速建档（预填票面信息）复用同一表单。
struct EntityEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let draft: EntityDraft
    private let onSave: (String, String) -> Bool

    @State private var name: String
    @State private var taxCode: String
    @FocusState private var focusedField: Field?

    private enum Field { case name }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isValid: Bool { !trimmedName.isEmpty }

    init(draft: EntityDraft, onSave: @escaping (String, String) -> Bool) {
        self.draft = draft
        self.onSave = onSave
        _name = State(initialValue: draft.name)
        _taxCode = State(initialValue: draft.taxCode)
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                title: draft.name.isEmpty ? "新建主体" : "以此抬头建档",
                subtitle: "建档后，同抬头的票马上归入",
                systemImage: "building.2.badge.plus"
            )

            Form {
                Section {
                    FormFieldRow(title: "名称") {
                        TextField("", text: $name,
                                  prompt: Text("如：示例科技（上海）有限公司"))
                            .focused($focusedField, equals: .name)
                    }
                    FormFieldRow(title: "税号") {
                        TextField("", text: $taxCode,
                                  prompt: Text("个人抬头可留空"))
                    }
                } footer: {
                    Text("税号一致的发票自动归入；个人票留空")
                }
            }
            .formStyle(.grouped)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()
            HStack {
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("建档") {
                    if onSave(
                        trimmedName,
                        taxCode.trimmingCharacters(in: .whitespacesAndNewlines)
                    ) {
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
            }
            .padding(16)
        }
        .frame(width: 440, height: 360)
        .onAppear { focusedField = .name }
    }
}

// MARK: - 模型便捷快照

extension ReimburseEntity {
    /// 派生匹配用的纯值快照。
    var snapshot: ReimburseEntitySnapshot {
        ReimburseEntitySnapshot(id: id, name: name, taxCode: taxCode)
    }

    /// 编辑表单草稿。
    var draft: EntityDraft {
        EntityDraft(name: name, taxCode: taxCode ?? "")
    }
}

extension Invoice {
    /// 派生匹配用的购方抬头快照。
    var titleSnapshot: EntityTitleSnapshot {
        EntityTitleSnapshot(taxCode: buyerCode, buyerName: buyerName)
    }
}

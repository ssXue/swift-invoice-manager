import SwiftUI
import SwiftData
import AppKit
import UniformTypeIdentifiers

/// 「导出报销包」按钮：圈选发票 → 轻表单 → 就绪校验 → 保存面板 → 导出。
/// 导出成功那一刻才生成导出记录（ReimburseGroup，"已导出"态）并归入发票；
/// 保存面板取消或导出失败则回滚，不产生任何数据库变更。
/// 主体视图与发票库共用（后者覆盖混合抬头/个人票场景，告警照拦）。
struct DirectExportButton: View {
    /// 待导出的发票（调用方已圈选）。
    let invoices: [Invoice]
    /// 表单标题预填（主体视图传「主体名-YYYY年M月报销」，发票库可留空）。
    var defaultTitle: String = ""
    @Binding var processingMessage: String?
    /// 导出成功后回调（true=已成功导出，调用方清空选择）。
    var onComplete: (Bool) -> Void = { _ in }

    @Environment(\.modelContext) private var context
    @Query(sort: \ReimburseEntity.createdAt) private var entities: [ReimburseEntity]
    @State private var showForm = false
    @State private var warningText: String?
    @State private var pendingExport: (() -> Void)?
    @State private var operationError: String?

    var body: some View {
        Button {
            showForm = true
        } label: {
            Label("导出", systemImage: "paperplane.fill")
        }
        .buttonStyle(.borderedProminent)
        .disabled(invoices.isEmpty || processingMessage != nil)
        .help("打包 Excel 和 PDF，自动生成记录")
        .sheet(isPresented: $showForm) {
            DirectExportForm(defaultTitle: defaultTitle) { title, reason in
                startExport(title: title, reason: reason)
            }
        }
        .alert("导出检查",
               isPresented: Binding(
                get: { warningText != nil },
                set: { if !$0 { warningText = nil; pendingExport = nil } })) {
            Button("仍要导出") {
                let action = pendingExport
                warningText = nil
                pendingExport = nil
                action?()
            }
            Button("取消", role: .cancel) {
                warningText = nil
                pendingExport = nil
            }
        } message: {
            Text("发现以下问题，确认仍要导出吗？\n\n\(warningText ?? "")")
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

    // MARK: - 导出流程

    /// 返回 true 关闭表单：后续软警告/失败由按钮层的 alert 呈现。
    @discardableResult
    private func startExport(title: String, reason: String) -> Bool {
        let report = ExportValidator.validate(invoices: invoices,
                                              entities: entities.map(\.snapshot))
        if report.hasBlockingIssues {
            operationError = "以下问题必须先处理，无法继续导出：\n\n"
                + ExportValidator.Report(issues: report.blockingIssues).message
            return true
        }
        let proceed = { runPanelExport(title: title, reason: reason) }
        if report.hasIssues {
            warningText = report.message
            pendingExport = proceed
        } else {
            proceed()
        }
        return true
    }

    /// 建组（未保存）→ 保存面板 → 确认后导出并落库；取消/失败回滚。
    private func runPanelExport(title: String, reason: String) {
        guard processingMessage == nil else { return }
        do {
            try context.save()   // 先保存现场，保证 rollback 只撤本次变更
        } catch {
            operationError = "导出前无法保存当前修改：\(error.localizedDescription)"
            return
        }

        // 记录先在内存中成形（不 save）：文件名建议与金额都依赖它。
        let group = ReimburseGroup(title: title, reason: reason, date: .now)
        context.insert(group)
        guard Invoice.reassign(invoices, to: group) else {
            context.rollback()
            operationError = "所选发票无法归入报销记录。"
            return
        }

        let panel = NSSavePanel()
        panel.title = "导出报销包"
        panel.nameFieldStringValue = ReimbursementPackageExporter.suggestedFilename(group)
        panel.allowedContentTypes = [UTType(importedAs: "public.zip-archive")]
        panel.canCreateDirectories = true
        presentSavePanel(panel) { url in
            guard let url else {
                context.rollback()   // 取消保存：不产生任何库变更
                return
            }

            do {
                try context.save()
                try ReimbursementPackageExporter.export(group: group, to: url)
                group.markExported()
                try context.save()
                onComplete(true)
                // Finder 定位自带同步嵌套事件循环：若在表单 sheet 拆除动画期间执行
                // （onComplete 清空选择会连带拆 sheet），macOS 27 的 UpdateCycle
                // 框架会重入崩溃（pc=0）。推迟到 sheet 关闭动画（约 0.35s）结束后再触发。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            } catch {
                context.rollback()
                operationError = "导出失败：\(error.localizedDescription)\n所选发票已退回，未生成记录。"
            }
        }
    }
}

/// 导出前的轻表单：标题（预填可改）+ 事由（选填）。
private struct DirectExportForm: View {
    let defaultTitle: String
    let onSave: (String, String) -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var reason: String
    @FocusState private var focusedField: Field?

    private enum Field { case title }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isValid: Bool { !trimmedTitle.isEmpty }

    init(defaultTitle: String, onSave: @escaping (String, String) -> Bool) {
        self.defaultTitle = defaultTitle
        self.onSave = onSave
        _title = State(initialValue: defaultTitle)
        _reason = State(initialValue: "")
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                title: "导出报销包",
                subtitle: "成功后自动生成一条记录",
                systemImage: "paperplane.fill"
            )

            Form {
                Section {
                    FormFieldRow(title: "名称") {
                        TextField("", text: $title,
                                  prompt: Text("如：示例公司-2026年10月报销"))
                            .focused($focusedField, equals: .title)
                    }
                    FormFieldRow(title: "报销事由（选填）") {
                        TextField("", text: $reason, axis: .vertical)
                            .lineLimit(1...3)
                    }
                } footer: {
                    Text("下一步选保存位置；成功后自动生成记录")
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
                Button("导出…") {
                    if onSave(
                        trimmedTitle,
                        reason.trimmingCharacters(in: .whitespacesAndNewlines)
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
        .frame(width: 440, height: 330)
        .onAppear { focusedField = .title }
    }
}

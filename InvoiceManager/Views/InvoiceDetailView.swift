import SwiftUI
import SwiftData
import AppKit
import UniformTypeIdentifiers

/// 右栏：PDF 原文独享整列（识别结果收进右侧 OSD 浮层，
/// 右缘悬浮按钮或 ⌘\ 开关）。
struct InvoiceDetailView: View {
    @Bindable var invoice: Invoice
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showOriginalPicker = false
    @State private var fileMessage: String?
    @State private var fileRevision = UUID()
    /// OSD 面板收起时的横向位移（宽 300 + 距边 10）。
    private static let inspectorTravel: CGFloat = 310

    /// 识别结果 OSD 的横向位移：0 = 展开，inspectorTravel = 收起（滑出右缘）。
    /// 默认收起；右缘悬浮按钮或 ⌘\ 开关（横扫手势多版均被否：
    /// 滚轮事件稀疏无手势边界、拖动阈值触发手感差，2026-10-04 已整体回退）。
    @State private var inspectorOffset = InvoiceDetailView.inspectorTravel

    private var isInspectorOpen: Bool {
        inspectorOffset < Self.inspectorTravel / 2
    }

    private var originalURL: URL {
        InvoiceFileStore.url(forStoredName: invoice.storedFileName)
    }

    private var hasOriginal: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: originalURL.path,
                                              isDirectory: &isDirectory)
            && !isDirectory.boolValue
    }

    var body: some View {
        VStack(spacing: 0) {
            detailHeader

            // PDF 独享整列：缩放始终按整列宽计算，OSD 叠层不压缩字号。
            pdfSection
        }
        .navigationTitle(invoice.invoiceNumber ?? invoice.originalFileName)
        .fileImporter(isPresented: $showOriginalPicker,
                      allowedContentTypes: [.pdf],
                      allowsMultipleSelection: false) {
            restoreOriginal($0)
        }
        .alert(fileMessage?.alertTitle(fallback: "PDF 原件") ?? "PDF 原件", isPresented: Binding(
            get: { fileMessage != nil },
            set: { if !$0 { fileMessage = nil } })) {
            Button("好", role: .cancel) { fileMessage = nil }
        } message: {
            Text(fileMessage ?? "")
        }
    }

    private var detailHeader: some View {
        ZStack(alignment: .bottomTrailing) {
            LinearGradient.brand
            Image(systemName: "doc.text.fill")
                .font(.system(size: 94, weight: .bold))
                .foregroundStyle(.white.opacity(0.065))
                .rotationEffect(.degrees(-12))
                .offset(x: 18, y: 28)

            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.14))
                    Image(systemName: invoice.group?.status == .reimbursed
                          ? "lock.doc.fill" : "doc.text.fill")
                        .font(.system(size: 22, weight: .semibold))
                }
                .frame(width: 48, height: 48)

                VStack(alignment: .leading, spacing: 5) {
                    Text(nonempty(invoice.sellerName)
                         ?? nonempty(invoice.itemName)
                         ?? invoice.originalFileName)
                        .font(.headline)
                        .lineLimit(1)
                    HStack(spacing: 7) {
                        statusChip
                        if let number = nonempty(invoice.invoiceNumber) {
                            Text("No.\(number)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.white.opacity(0.74))
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 8)
                if let amount = invoice.amount {
                    Text("¥\(amount, specifier: "%.2f")")
                        .font(.title2.weight(.bold).monospacedDigit())
                        .contentTransition(.numericText(value: amount))
                } else {
                    Text("缺金额")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.warningText)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
        }
        .frame(height: 108)
        .clipped()
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.white.opacity(0.16))
                .frame(height: 1)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.22),
                   value: invoice.group?.statusValue)
    }

    private var statusChip: some View {
        Label(
            invoice.group?.title ?? "未报销",
            systemImage: invoice.group?.status.systemImage ?? "tray.fill"
        )
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white.opacity(0.92))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.12), in: Capsule())
        .overlay {
            Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1)
        }
    }

    private var pdfSection: some View {
        VStack(spacing: 0) {
            pdfHeader

            ZStack(alignment: .trailing) {
                if hasOriginal {
                    PDFPreviewView(url: originalURL)
                        .id(fileRevision)
                        .transition(.opacity)
                } else {
                    missingOriginalState
                }

                // 面板常驻层级、以横向位移进出：悬浮按钮与开关共用弹簧动画。
                inspectorPanel
                    .offset(x: inspectorOffset)
                    .accessibilityHidden(!isInspectorOpen)

                // 悬浮呼出按钮：贴着 OSD 左缘随面板滑动——收起时停在
                // PDF 区右缘（上下居中），展开时停在面板左侧，兼作开关。
                inspectorHandle
            }
            .clipped()
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
    }

    private var pdfHeader: some View {
        HStack(spacing: 8) {
            Label("PDF 原文", systemImage: "doc.richtext.fill")
                .font(.callout.weight(.semibold))
            Spacer()
            Text(invoice.originalFileName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .textSelection(.enabled)
            if hasOriginal {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([originalURL])
                } label: {
                    Image(systemName: "arrow.up.right.square")
                }
                .buttonStyle(.borderless)
                .help("在 Finder 中显示 PDF 原件")
                .accessibilityLabel("在 Finder 中显示 PDF 原件")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.bar)
    }

    /// OSD 呼出的悬浮把手：竖胶囊、上下居中，⌘\ 同效。
    /// trailing = inspectorTravel + 8 时正好贴在面板左缘，
    /// 与面板共用 inspectorOffset，滑动时如抽屉把手般跟随。
    private var inspectorHandle: some View {
        Button {
            setInspector(open: !isInspectorOpen)
        } label: {
            Image(systemName: isInspectorOpen ? "chevron.right" : "chevron.left")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 44)
                .background(.regularMaterial, in: Capsule())
                .overlay {
                    Capsule()
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("\\", modifiers: .command)
        .help(isInspectorOpen ? "隐藏识别结果（⌘\\）" : "显示识别结果（⌘\\）")
        .accessibilityLabel(isInspectorOpen ? "隐藏识别结果" : "显示识别结果")
        .padding(.trailing, Self.inspectorTravel + 8)
        .offset(x: inspectorOffset)
    }

    /// 原件缺失占位：识别结果仍可看/可修（OSD 不受影响）。
    private var missingOriginalState: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.red.opacity(0.1))
                    .frame(width: 68, height: 68)
                Image(systemName: "doc.badge.ellipsis")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(.red)
            }
            Text("PDF 原件缺失")
                .font(.headline)
            Text("识别结果还在，可找回 PDF。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("找回 PDF") { showOriginalPicker = true }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .transition(reduceMotion
            ? .opacity
            : .scale(scale: 0.98).combined(with: .opacity))
    }

    /// 识别结果 OSD：叠在 PDF 右侧、上下居中悬浮（不顶满整列高度，
    /// 封顶 540，窗口更矮时随可用高度收缩）；不压缩 PDFView 宽度。
    /// 紧凑竖排字段 + 底部文件信息；已报销时字段只读。
    private var inspectorPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label("识别结果", systemImage: "text.viewfinder")
                    .font(.callout.weight(.semibold))
                Spacer()
                Button {
                    setInspector(open: false)
                } label: {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(.borderless)
                .help("收起识别结果（⌘\\）")
                .accessibilityLabel("收起识别结果")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(.bar)

            if invoice.group?.status == .reimbursed {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                    Text("已报销，不能修改")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.04))
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Group {
                        fieldRow("发票号") {
                            optionalField("发票号", text: $invoice.invoiceNumber)
                        }
                        fieldRow("开票日期") {
                            optionalDate("开票日期", date: $invoice.invoiceDate)
                        }
                        fieldRow("金额") {
                            optionalAmount("金额", value: $invoice.amount)
                        }
                        fieldRow("购买方") {
                            optionalField("购买方", text: $invoice.buyerName)
                        }
                        fieldRow("销售方") {
                            optionalField("销售方", text: $invoice.sellerName)
                        }
                        fieldRow("税号") {
                            optionalField("税号", text: $invoice.buyerCode)
                        }
                        fieldRow("商品分类") {
                            optionalField("商品分类", text: $invoice.itemName)
                        }
                    }
                    .disabled(invoice.group?.status == .reimbursed)

                    Divider()

                    VStack(alignment: .leading, spacing: 4) {
                        Text("文件名")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(invoice.originalFileName)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .lineLimit(2)
                        if !hasOriginal {
                            Label("PDF 原件缺失", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption2)
                                .foregroundStyle(.red)
                            Button("找回 PDF") { showOriginalPicker = true }
                                .controlSize(.small)
                                .help("选择这张发票的原始 PDF，保留现有识别与手工修正")
                        }
                    }
                }
                .padding(12)
            }
        }
        .frame(width: 300)
        .frame(maxHeight: 540)
        .background(.regularMaterial,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.09), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.14), radius: 18, y: 6)
        .padding(.vertical, 10)
        .padding(.trailing, 10)
    }

    /// OSD 内的紧凑字段行：小标签在上，控件在下（300pt 宽下比横排可读）。
    @ViewBuilder
    private func fieldRow<Content: View>(_ title: String,
                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            content()
        }
    }

    private var inspectorAnimation: Animation? {
        reduceMotion ? nil : .snappy(duration: 0.28, extraBounce: 0)
    }

    /// OSD 展开/收起的唯一入口：⌘\、悬浮把手与面板内收起按钮共用，
    /// 弹簧动画保证开关进出顺滑。
    private func setInspector(open: Bool) {
        withAnimation(inspectorAnimation) {
            inspectorOffset = open ? 0 : Self.inspectorTravel
        }
    }

    private func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    /// 可空字符串字段：手动桥接 Binding<String?> → Binding<String>，
    /// 兼容 macOS 14（TextField 的 Optional binding 是更高版本特性）。
    @ViewBuilder
    private func optionalField(_ title: String, text: Binding<String?>) -> some View {
        let bridge = Binding<String>(
            get: { text.wrappedValue ?? "" },
            set: {
                text.wrappedValue = $0.isEmpty ? nil : $0
                markModified()
            }
        )
        TextField(title, text: bridge, prompt: Text("未识别"))
    }

    /// 可空日期：缺失时明确显示“未识别”，避免把今天误认为识别结果。
    @ViewBuilder
    private func optionalDate(_ title: String, date: Binding<Date?>) -> some View {
        if date.wrappedValue != nil {
            HStack {
                DatePicker(title, selection: Binding(
                    get: { date.wrappedValue ?? .now },
                    set: {
                        date.wrappedValue = $0
                        markModified()
                    }
                ), displayedComponents: .date)
                .labelsHidden()
                Button {
                    date.wrappedValue = nil
                    markModified()
                } label: {
                    Image(systemName: "xmark.circle")
                }
                .buttonStyle(.borderless)
                .help("清空日期")
                .accessibilityLabel("清空\(title)")
            }
        } else {
            HStack {
                Text("未识别").foregroundStyle(.secondary)
                Button("填写") {
                    date.wrappedValue = .now
                    markModified()
                }
            }
        }
    }

    /// 可空金额：缺失时明确显示“未识别”，填写后仍由导出检查校验 0 值。
    @ViewBuilder
    private func optionalAmount(_ title: String, value: Binding<Double?>) -> some View {
        if value.wrappedValue != nil {
            HStack {
                TextField(title, value: Binding(
                    get: { value.wrappedValue ?? 0 },
                    set: {
                        value.wrappedValue = $0
                        markModified()
                    }
                ), format: .number)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(title)
                Button {
                    value.wrappedValue = nil
                    markModified()
                } label: {
                    Image(systemName: "xmark.circle")
                }
                .buttonStyle(.borderless)
                .help("清空金额")
                .accessibilityLabel("清空\(title)")
            }
        } else {
            HStack {
                Text("未识别").foregroundStyle(.secondary)
                Button("填写") {
                    value.wrappedValue = 0
                    markModified()
                }
            }
        }
    }

    /// 修改已导出分组中的发票后，旧报销包即失效，需要重新导出。
    private func markModified() {
        if invoice.group?.status == .exported {
            invoice.group?.status = .pending
        }
    }

    private func restoreOriginal(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let source = urls.first else {
            if case .failure(let error) = result {
                fileMessage = error.localizedDescription
            }
            return
        }

        do {
            try context.save()
            let didAccess = source.startAccessingSecurityScopedResource()
            defer { if didAccess { source.stopAccessingSecurityScopedResource() } }
            guard let parsed = FapiaoParser.parse(pdf: source) else {
                throw NSError(
                    domain: "InvoiceOriginalRepair",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "所选文件不是可读取的发票 PDF"]
                )
            }
            if let expected = normalizedInvoiceNumber(invoice.invoiceNumber),
               normalizedInvoiceNumber(parsed.invoiceNumber) != expected {
                throw NSError(
                    domain: "InvoiceOriginalRepair",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey:
                        "所选 PDF 的发票号与当前记录不一致"]
                )
            }
            try InvoiceFileStore.restoreMissingOriginal(
                from: source,
                storedName: invoice.storedFileName
            )
        } catch {
            fileMessage = "未能恢复 PDF 原件：\(error.localizedDescription)"
            return
        }

        if invoice.group?.status == .exported {
            invoice.group?.status = .pending
            do {
                try context.save()
            } catch {
                context.rollback()
                fileRevision = UUID()
                fileMessage = "PDF 原件已恢复，但记录状态未能更新：\(error.localizedDescription)"
                return
            }
        }
        fileRevision = UUID()
        fileMessage = "PDF 原件已恢复。"
    }

    private func normalizedInvoiceNumber(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value.filter { !$0.isWhitespace }
        return normalized.isEmpty ? nil : normalized
    }
}

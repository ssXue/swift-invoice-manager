import SwiftUI
import AppKit

/// 监控文件夹设置（发票库工具栏入口）。
/// 配置持久化在 UserDefaults（WatchFolderConfig）；「立即同步」交回调用方执行
/// （需要先关掉本弹窗，好让 processingMessage 浮层可见）。
struct WatchFolderSettingsView: View {
    /// 点击「立即同步」后的动作（由 InvoiceListView 提供）。
    let onSyncNow: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var folderPath: String = WatchFolderConfig.folderURL?.path ?? ""
    @State private var isRecursive: Bool = WatchFolderConfig.isRecursive
    @State private var lastSummary: WatchFolderSyncService.Summary? = WatchFolderConfig.lastSummary

    private static let summaryTimeFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    HStack {
                        Image(systemName: folderPath.isEmpty
                              ? "folder.badge.questionmark" : "folder.fill")
                            .foregroundStyle(folderPath.isEmpty
                                             ? Color.secondary : Color.blue)
                        VStack(alignment: .leading, spacing: 2) {
                            if folderPath.isEmpty {
                                Text("还没设置").foregroundStyle(.secondary)
                            } else {
                                Text(folderPath)
                                    .font(.callout.monospaced())
                                    .lineLimit(2)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                            }
                        }
                        Spacer(minLength: 8)
                        Button("选择文件夹…") { chooseFolder() }
                        if !folderPath.isEmpty {
                            Button("清除", role: .destructive) { clearFolder() }
                        }
                    }

                    Toggle("包含子文件夹", isOn: $isRecursive)
                        .onChange(of: isRecursive) { _, value in
                            WatchFolderConfig.isRecursive = value
                        }
                } header: {
                    Label("自动导入", systemImage: "folder.badge.gearshape")
                } footer: {
                    Text("启动时自动同步；重复 PDF 自动跳过")
                }

                Section {
                    if let s = lastSummary {
                        Text(Self.summaryTimeFmt.string(from: s.date))
                            .font(.callout)
                        Text(s.detailText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("尚未同步过")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Label("上次同步", systemImage: "clock.arrow.circlepath")
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Text("完成")
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 460, height: 320)
        .onAppear {
            // 打开时刷新（可能上次弹窗开着时完成过一次同步）
            lastSummary = WatchFolderConfig.lastSummary
        }
    }

    // MARK: - 操作

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "选一个放发票的文件夹"
        panel.message = "扔进去的 PDF 发票会自动进发票库"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        // sheet 式呈现：不冻结事件循环（与保存面板同一口径）。
        let apply: (URL?) -> Void = { url in
            guard let url else { return }
            WatchFolderConfig.folderURL = url
            folderPath = url.path
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window) { response in
                apply(response == .OK ? panel.url : nil)
            }
        } else if panel.runModal() == .OK, let url = panel.url {
            apply(url)
        }
    }

    private func clearFolder() {
        WatchFolderConfig.folderURL = nil
        folderPath = ""
    }
}

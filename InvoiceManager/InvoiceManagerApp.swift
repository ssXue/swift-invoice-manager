import SwiftUI
import SwiftData

/// 菜单栏命令 → 视图 的广播（导入这类需要「先切页再触发」的动作用两段通知串起来）。
extension Notification.Name {
    /// 菜单栏「文件 › 导入发票…」发出；工作区收到后切到发票库。
    static let importInvoices = Notification.Name("AppCommand.importInvoices")
    /// 工作区已切到发票库后转发；发票库列表收到后弹导入面板。
    static let openImporter = Notification.Name("AppCommand.openImporter")
    #if DEBUG
    /// DEBUG 演示：把导入过程面板完整走一遍（不碰真实数据）。
    /// userInfo["hasFailure"] 区分成功/含失败两种完成态。
    static let demoImportPanel = Notification.Name("AppCommand.demoImportPanel")
    #endif
}

/// 窗口选中项的聚焦通道：菜单栏「前往」命令经 FocusedValue 驱动侧栏，
/// 不需要把状态上提到 App。
private struct SidebarSelectionKey: FocusedValueKey {
    typealias Value = Binding<SidebarSelection>
}

extension FocusedValues {
    var sidebarSelection: Binding<SidebarSelection>? {
        get { self[SidebarSelectionKey.self] }
        set { self[SidebarSelectionKey.self] = newValue }
    }
}

@main
struct InvoiceManagerApp: App {
    /// SwiftData 容器。用 `try!` 是有意的：若 store 损坏/迁移失败，
    /// 宁可启动时立即暴露错误，也不要像默认 container 那样静默新建空库覆盖数据。
    /// 参见 `InvoiceSchema` 关于 8-7 数据丢失事故的说明。
    let container: ModelContainer

    init() {
        // `InvoiceManager mcp`：作为 stdio 桥接进程运行，不打开库、不起界面。
        if CommandLine.arguments.dropFirst().contains("mcp") {
            MCPBridge.run()
        }
        do {
            container = try InvoiceStore.bootstrap()
        } catch {
            // 启动失败时先抢救一份现场快照，再终止 —— 避免用户反复双击造成二次破坏。
            InvoiceStore.snapshotBrokenStore()
            fatalError("数据库初始化失败，已自动备份。请检查后重试。\n\(error.localizedDescription)")
        }
        // MCP 入口：供智能体经桥接进程读写发票库（监听失败只记日志，不影响界面）。
        MCPServer.shared.start(container: container)
    }

    @FocusedValue(\.sidebarSelection) private var sidebarSelection

    var body: some Scene {
        Window("发票管理", id: "main") {
            ContentView()
        }
        .modelContainer(container)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("导入发票…") {
                    NotificationCenter.default.post(name: .importInvoices,
                                                    object: nil)
                }
                .keyboardShortcut("i", modifiers: .command)
            }
            CommandMenu("前往") {
                Button("发票库") { sidebarSelection?.wrappedValue = .library }
                    .keyboardShortcut("1", modifiers: .command)
                Button("统计") { sidebarSelection?.wrappedValue = .dashboard }
                    .keyboardShortcut("2", modifiers: .command)
                Button("淘宝对账") { sidebarSelection?.wrappedValue = .taobao }
                    .keyboardShortcut("3", modifiers: .command)
            }
            #if DEBUG
            CommandMenu("帮助") {
                Button("演示同步面板（成功）") {
                    NotificationCenter.default.post(name: .demoImportPanel, object: nil,
                                                    userInfo: ["hasFailure": false])
                }
                Button("演示同步面板（含失败）") {
                    NotificationCenter.default.post(name: .demoImportPanel, object: nil,
                                                    userInfo: ["hasFailure": true])
                }
            }
            #endif
        }
        Settings {
            // ⌘, 设置页：与发票库工具栏的「自动导入…」同一表单。
            WatchFolderSettingsView(onSyncNow: {})
        }
    }
}

/// 持久化存储的配置入口：版本化 schema、独立 store 路径、启动备份。
///
/// 修复 8-7 数据丢失事故的三项措施集中在此：
/// 1. 独立 store 文件名（`invoices.store`），不再用全局 `default.store`
///    —— 避免与 iCloud Mail 等系统进程争用同一 sqlite 文件。
/// 2. 版本化 schema + 显式迁移计划 —— 迁移失败会抛错，而非静默清库。
/// 3. 启动即备份 —— 迁移/损坏前的最后一道兜底。
enum InvoiceStore {
    /// app 专属数据目录（与 PDF 原件同根，便于整体备份）。
    static var dataDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                               in: .userDomainMask).first!
        let dir = support.appendingPathComponent("InvoiceManager", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 主 store 文件。
    static var storeURL: URL {
        dataDirectory.appendingPathComponent("invoices.store")
    }

    /// 创建并返回配置好的 container。
    ///
    /// 版本化策略（处理 8-7 事故遗留）：
    /// - 新路径下的 store 一律走版本化 schema + 迁移计划，改字段时安全迁移；
    /// - 但本 app 此前用无版本默认 container 建过库，那种库的 metadata 没有版本标识，
    ///   staged migration 会拒绝（"Cannot use staged migration with an unknown model version"）。
    ///   对这种情况，先回退到 lightweight 加载（自动加列），加载成功后由 SwiftData
    ///   在后续保存中把 store 升级为可识别状态。
    @MainActor
    static func bootstrap() throws -> ModelContainer {
        if FileManager.default.fileExists(atPath: storeURL.path) {
            backup(tag: "pre-migrate")
        }

        let config = ModelConfiguration(url: storeURL, allowsSave: true)

        // 1) 优先尝试版本化迁移（适用：已是版本化的库，或全新库）。
        //    失败原因记入系统日志：本机库若为 8-7 之前的无版本库，
        //    staged migration 会拒绝，此时靠 2) 的 fallback 兜底。
        //    数据口径修正（如清「未导出」记录）不放进 MigrationPlan——
        //    custom stage 要求前后 schema 不同，纯数据修正会抛接不住的
        //    ObjC 异常——统一由启动清理（InvoiceWorkspaceView.task）幂等补齐。
        do {
            return try ModelContainer(
                for: ReimburseGroup.self, Invoice.self, ReimburseEntity.self,
                migrationPlan: InvoiceMigrationPlan.self,
                configurations: config
            )
        } catch {
            NSLog("[InvoiceStore] staged migration 不可用，回退 lightweight：\(error)")
        }

        // 2) 回退：旧的无版本库。staged migration 不认它，改用普通 container
        //    走 lightweight migration（SwiftData 自动加列/改列）。
        //    这里若再失败，说明 store 真的损坏 —— 让错误抛出，触发崩溃+快照，
        //    而不是静默新建空库（这正是 8-7 事故的清库机制）。
        return try ModelContainer(
            for: ReimburseGroup.self, Invoice.self, ReimburseEntity.self,
            configurations: config
        )
    }

    /// 把 store 及其 WAL/SHM 复制到 `backups/` 子目录，文件名带时间戳与 tag。
    /// 保留最近若干份，避免无限膨胀。
    @discardableResult
    static func backup(tag: String) -> URL? {
        let fm = FileManager.default
        let backupsDir = dataDirectory.appendingPathComponent("backups", isDirectory: true)
        try? fm.createDirectory(at: backupsDir, withIntermediateDirectories: true)

        let stamp = Self.timestamp()
        let exts = ["", "-wal", "-shm"]
        var mainBackup: URL?
        for ext in exts {
            let srcPath = storeURL.path + ext
            guard fm.fileExists(atPath: srcPath) else { continue }
            let dst = backupsDir.appendingPathComponent("invoices-\(stamp)-\(tag).store\(ext)")
            try? fm.copyItem(atPath: srcPath, toPath: dst.path)
            if ext.isEmpty { mainBackup = dst }
        }
        pruneBackups(keep: 10)
        return mainBackup
    }

    /// 启动失败时把 store 抢救到桌面，命名醒目，提示用户。
    static func snapshotBrokenStore() {
        let fm = FileManager.default
        let desktop = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop")
            .appendingPathComponent("InvoiceManager-损坏快照-\(timestamp())", isDirectory: true)
        try? fm.createDirectory(at: desktop, withIntermediateDirectories: true)
        for ext in ["", "-wal", "-shm"] {
            let src = storeURL.path + ext
            guard fm.fileExists(atPath: src) else { continue }
            let dst = desktop.appendingPathComponent("invoices.store\(ext)")
            try? fm.copyItem(atPath: src, toPath: dst.path)
        }
    }

    /// 仅保留最近 `keep` 份备份（按文件名时间戳排序）。
    private static func pruneBackups(keep: Int) {
        let fm = FileManager.default
        let backupsDir = dataDirectory.appendingPathComponent("backups", isDirectory: true)
        guard let names = try? fm.contentsOfDirectory(atPath: backupsDir.path) else { return }
        // 只看主 store 备份（无 -wal/-shm 后缀），按名降序=时间倒序
        let mains = names.filter { $0.hasSuffix(".store") && !$0.contains("-wal") && !$0.contains("-shm") }
            .sorted(by: >)
        guard mains.count > keep else { return }
        let staleStamps = Set(mains.dropFirst(keep).map { stampTag(in: $0) })
        for name in names {
            if let tag = stampTag(in: name), staleStamps.contains(tag) {
                try? fm.removeItem(atPath: backupsDir.appendingPathComponent(name).path)
            }
        }
    }

    private static func stampTag(in filename: String) -> String? {
        // invoices-YYYY-MM-dd_HH-mm-ss-<tag>.store[-wal|-shm]
        guard let range = filename.range(of: "invoices-") else { return nil }
        let rest = String(filename[range.upperBound...])
        let suffixes = [".store-wal", ".store-shm", ".store"]
        var core = rest
        for s in suffixes where core.hasSuffix(s) {
            core = String(core.dropLast(s.count))
            break
        }
        return core
    }

    private static func timestamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: Date())
    }
}

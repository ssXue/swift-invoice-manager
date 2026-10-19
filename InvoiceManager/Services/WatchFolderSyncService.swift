import Foundation
import SwiftData
import CryptoKit

// MARK: - 配置

/// 监控文件夹的配置与上次同步记录：全部存 UserDefaults，不动 SwiftData schema。
enum WatchFolderConfig {
    private static let pathKey = "watchFolderPath"
    private static let recursiveKey = "watchRecursive"
    private static let lastSummaryKey = "watchLastSyncSummary"

    /// 监控的文件夹；nil = 未配置。
    static var folderURL: URL? {
        get {
            UserDefaults.standard.string(forKey: pathKey)
                .flatMap { URL(fileURLWithPath: $0) }
        }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue.path, forKey: pathKey)
            } else {
                UserDefaults.standard.removeObject(forKey: pathKey)
            }
        }
    }

    /// 是否递归子文件夹，默认开。
    static var isRecursive: Bool {
        get {
            UserDefaults.standard.object(forKey: recursiveKey) == nil
                ? true
                : UserDefaults.standard.bool(forKey: recursiveKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: recursiveKey) }
    }

    /// 上次同步结果（设置页展示用）。
    static var lastSummary: WatchFolderSyncService.Summary? {
        get {
            guard let data = UserDefaults.standard.data(forKey: lastSummaryKey) else {
                return nil
            }
            return try? JSONDecoder().decode(WatchFolderSyncService.Summary.self,
                                             from: data)
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults.standard.set(data, forKey: lastSummaryKey)
        }
    }
}

// MARK: - 同步服务

/// 监控文件夹自动入库。
///
/// 口径（与使用方确认的方案）：
/// - 触发：App 启动时静默同步一次 + 发票库工具栏手动「同步监控文件夹」，
///   **不做实时监控**（目录事件不递归、半写文件需防抖，复杂度换不来对等体验——
///   这是任务型工具，打开即最新的体验由启动同步覆盖）；
/// - 「已入库」两层判定：
///   ① 内容相同（文件大小 + SHA256 与库内原件一致）→ 跳过——兜住改名重复、
///     重新下载同一文件、以及解析不出发票号的扫描件（它们无法靠号码去重）；
///   ② 发票号已在库 → ImportService 现有重复拦截；
/// - 入库只进「未报销」，不自动导出；不删除、不移动源文件；
/// - 线程口径与 ImportService 一致：遍历/哈希/OCR 在后台，写 @Model 在主线程。
enum WatchFolderSyncService {

    /// 一次同步的结果摘要。
    struct Summary: Codable, Equatable {
        var date: Date
        var scanned: Int        // 文件夹里扫到的 PDF 数
        var added: Int          // 新入库
        var skippedContent: Int // 内容相同跳过
        var duplicated: Int     // 发票号重复跳过（ImportService 拦截）
        var failed: Int         // 读取/拷贝/解析失败
        var note: String        // 附注（异常说明）

        var detailText: String {
            var parts = ["扫描 \(scanned) 个 PDF"]
            if added > 0 { parts.append("新增 \(added) 张") }
            if skippedContent > 0 { parts.append("内容已在库 \(skippedContent) 个") }
            if duplicated > 0 { parts.append("发票号重复 \(duplicated) 张") }
            if failed > 0 { parts.append("失败 \(failed) 张") }
            if !note.isEmpty { parts.append(note) }
            return parts.joined(separator: "，")
        }
    }

    enum SyncError: Error, LocalizedError {
        case busy
        case notConfigured
        case folderMissing(String)

        var errorDescription: String? {
            switch self {
            case .busy: return "正在同步中，请稍候。"
            case .notConfigured: return "尚未配置监控文件夹。"
            case .folderMissing(let p): return "监控文件夹不存在或已被移动：\(p)\n请在设置里重新选择。"
            }
        }
    }

    /// 防重入：同步进行中忽略新触发。仅主线程读写（所有触发点都在主线程）。
    private static var syncing = false

    /// 同步过程阶段，供导入过程面板展示进度。
    /// 主线程回调。
    enum Phase {
        case scanning                                    // 枚举 + 内容去重中（无数量概念）
        case importing(done: Int, total: Int, current: String)  // 逐文件导入中
    }

    /// 同步入口。**假定在主线程调用**；completion 也在主线程回调。
    /// 返回 nil 的情况（未配置 / 正忙 / 文件夹失效）通过 .failure 传达。
    /// onPhase：阶段推进回调（主线程），供导入过程面板显示进度。
    static func sync(context: ModelContext,
                     onPhase: ((Phase) -> Void)? = nil,
                     completion: ((Result<Summary, Error>) -> Void)? = nil) {
        guard !syncing else {
            completion?(.failure(SyncError.busy))
            return
        }
        guard let folder = WatchFolderConfig.folderURL else {
            completion?(.failure(SyncError.notConfigured))
            return
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir),
              isDir.boolValue else {
            completion?(.failure(SyncError.folderMissing(folder.path)))
            return
        }
        syncing = true
        onPhase?(.scanning)

        DispatchQueue.global(qos: .userInitiated).async {
            // —— 后台：遍历 + 内容去重，不碰任何 @Model ——
            let foundPDFs = enumeratePDFs(in: folder,
                                          recursive: WatchFolderConfig.isRecursive)
            let (candidates, skippedContent) = contentFilter(foundPDFs)

            // —— 主线程：交给 ImportService（其内部再切后台 OCR、回主线程写库）——
            DispatchQueue.main.async {
                guard !candidates.isEmpty else {
                    finish(scanned: foundPDFs.count, added: 0,
                           skippedContent: skippedContent,
                           result: nil, context: context, completion: completion)
                    return
                }
                ImportService.importPDFs(candidates, into: nil, context: context,
                                         onProgress: { done, total, current in
                    onPhase?(.importing(done: done, total: total, current: current))
                }) { res in
                    finish(scanned: foundPDFs.count, added: res.succeeded,
                           skippedContent: skippedContent, result: res,
                           context: context, completion: completion)
                }
            }
        }
    }

    // MARK: - 收尾（主线程）

    /// 汇总结果、持久化、落库；保存失败时回滚并清理已拷贝原件（与
    /// InvoiceListView.performImport 的恢复口径一致，不留孤儿 PDF）。
    private static func finish(scanned: Int,
                               added: Int,
                               skippedContent: Int,
                               result: ImportService.ImportResult?,
                               context: ModelContext,
                               completion: ((Result<Summary, Error>) -> Void)?) {
        var summary = Summary(
            date: .now, scanned: scanned, added: added,
            skippedContent: skippedContent,
            duplicated: result?.duplicated ?? 0,
            failed: result?.failed ?? 0,
            note: ""
        )
        do {
            try context.save()
        } catch {
            context.rollback()
            var cleanupFailures = 0
            for storedName in result?.storedFileNames ?? [] {
                do {
                    try InvoiceFileStore.remove(storedName: storedName)
                } catch {
                    cleanupFailures += 1
                }
            }
            summary.added = 0
            summary.failed += result?.succeeded ?? 0
            summary.note = cleanupFailures == 0
                ? "数据保存失败，已撤销本次入库：\(error.localizedDescription)"
                : "数据已撤销，但有 \(cleanupFailures) 份 PDF 仍留在应用存储中：\(error.localizedDescription)"
        }
        if !summary.note.isEmpty, let first = result?.failureDetails.first {
            summary.note += "；首条失败原因：\(first.reason)"
        } else if summary.failed > 0, let first = result?.failureDetails.first {
            summary.note = "首条失败：\(first.fileName) — \(first.reason)"
        }
        WatchFolderConfig.lastSummary = summary
        syncing = false
        completion?(.success(summary))
    }

    // MARK: - 遍历与内容去重（后台）

    /// 枚举文件夹内的 PDF（按文件名排序，保证结果稳定）。
    private static func enumeratePDFs(in folder: URL, recursive: Bool) -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []
        if recursive {
            guard let enumerator = fm.enumerator(
                at: folder,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { return [] }
            for case let url as URL in enumerator {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
                if values?.isDirectory == true { continue }
                if url.pathExtension.lowercased() == "pdf" { result.append(url) }
            }
        } else {
            let contents = (try? fm.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil)) ?? []
            result = contents.filter { $0.pathExtension.lowercased() == "pdf" }
        }
        return result.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// 内容去重：与库内原件按「大小 → SHA256」两级比对。
    /// 返回待导入候选与内容重复计数。大小不匹配直接判新（省哈希）；
    /// 同一批候选之间也按内容互斥（防止两份同内容的扫描件都入库）。
    private static func contentFilter(_ scanned: [URL]) -> (candidates: [URL], skipped: Int) {
        let fm = FileManager.default
        let storedDir = InvoiceFileStore.invoicesDirectory

        // 库内原件按大小分组（大小是廉价指纹）
        var storedBySize: [Int: [URL]] = [:]
        let storedNames = (try? fm.contentsOfDirectory(atPath: storedDir.path)) ?? []
        for name in storedNames where name.lowercased().hasSuffix(".pdf") {
            let url = storedDir.appendingPathComponent(name)
            let size = fileSize(of: url) ?? -1
            storedBySize[size, default: []].append(url)
        }

        var candidates: [URL] = []
        var skipped = 0
        var seenHashes = Set<String>()
        for url in scanned {
            let size = fileSize(of: url) ?? -1

            // 大小都不匹配 → 库内必无同内容；只需防同批重复
            guard let peers = storedBySize[size], !peers.isEmpty else {
                if let h = sha256(of: url), !seenHashes.insert(h).inserted {
                    skipped += 1
                    continue
                }
                candidates.append(url)
                continue
            }

            // 大小撞上库内文件 → 哈希精确比对
            guard let h = sha256(of: url) else {
                candidates.append(url)   // 读不出来内容的交给导入流程去报错
                continue
            }
            guard seenHashes.insert(h).inserted else {
                skipped += 1
                continue
            }
            let isDuplicate = peers.contains { sha256(of: $0) == h }
            if isDuplicate {
                skipped += 1
            } else {
                candidates.append(url)
            }
        }
        return (candidates, skipped)
    }

    private static func fileSize(of url: URL) -> Int? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
    }

    private static func sha256(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

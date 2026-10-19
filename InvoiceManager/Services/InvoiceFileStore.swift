import Foundation

/// PDF 原件存储：导入时复制到 Application Support/InvoiceManager/invoices/，
/// DB 只存文件名。删除发票时同步删除文件。
enum InvoiceFileStore {
    /// 存放 PDF 的目录（自动创建）。
    static var invoicesDirectory: URL {
        let fm = FileManager.default
        let support = try! fm.url(for: .applicationSupportDirectory,
                                  in: .userDomainMask,
                                  appropriateFor: nil,
                                  create: true)
        let dir = support.appendingPathComponent("InvoiceManager/invoices", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// 把外部 PDF 复制进容器，返回容器内文件名（uuid + 原扩展名）。
    /// 对应 routes.py 中 stored_name = f"{uuid}_{file.filename}"。
    @discardableResult
    static func importPDF(from sourceURL: URL) throws -> String {
        let ext = sourceURL.pathExtension.isEmpty ? "pdf" : sourceURL.pathExtension
        let storedName = "\(UUID().uuidString).\(ext)"
        let dest = invoicesDirectory.appendingPathComponent(storedName)
        // 若同一来源已拷贝过（理论上不会，uuid 防冲突），覆盖。
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: sourceURL, to: dest)
        return storedName
    }

    /// 取 PDF 在容器内的完整 URL。
    static func url(forStoredName name: String) -> URL {
        invoicesDirectory.appendingPathComponent(name)
    }

    /// 删除容器内 PDF。文件不存在视为成功。
    static func remove(storedName: String) throws {
        let url = url(forStoredName: storedName)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    /// 把 PDF 移到系统废纸篓。
    /// 文件不存在视为无需处理。
    static func moveToTrash(storedName: String) throws {
        let original = url(forStoredName: storedName)
        let fm = FileManager.default
        guard fm.fileExists(atPath: original.path) else { return }

        try fm.trashItem(at: original, resultingItemURL: nil)
    }

    /// 用户重新选择原 PDF 后，原子恢复到数据库记录所指向的存储位置。
    /// 已存在的原件不覆盖，避免误替换。
    static func restoreMissingOriginal(from sourceURL: URL, storedName: String) throws {
        let fm = FileManager.default
        let destination = url(forStoredName: storedName)
        guard !fm.fileExists(atPath: destination.path) else { return }

        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            throw NSError(
                domain: "InvoiceFileStore",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "所选 PDF 文件无法读取"]
            )
        }

        let temporary = invoicesDirectory
            .appendingPathComponent(".restore-\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: temporary) }
        try fm.copyItem(at: sourceURL, to: temporary)
        try fm.moveItem(at: temporary, to: destination)
    }
}

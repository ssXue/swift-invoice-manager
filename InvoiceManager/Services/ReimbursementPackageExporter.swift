import Foundation

/// 报销包导出：把一个报销分组的 Excel 详单 + 全部 PDF 原件打成一个 zip。
enum ReimbursementPackageExporter {

    /// 导出指定分组为 zip 包到 url（覆盖）。
    /// zip 内是一个以分组命名的文件夹，含“发票详单.xlsx”和所有 PDF。
    static func export(group: ReimburseGroup, to url: URL) throws {
        let fm = FileManager.default
        let invoices = group.invoices.sorted { $0.createdAt < $1.createdAt }

        // 原件缺失时立即失败，不能生成看似成功但内容不完整的报销包。
        for invoice in invoices {
            let src = InvoiceFileStore.url(forStoredName: invoice.storedFileName)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: src.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else {
                throw NSError(
                    domain: "PackageExporter",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey:
                        "PDF 原件缺失：\(invoice.originalFileName)"]
                )
            }
        }

        // 1. 临时工作目录：构建待打包的文件夹结构。
        let workdir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("pkg_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workdir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workdir) }

        // 在目标目录生成全新的临时 zip，校验通过后再原子替换目标。
        let temporaryZip = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp.zip")
        defer { try? fm.removeItem(at: temporaryZip) }

        // zip 内的根文件夹名（去掉/防重名），用分组标题。
        let folderName = safeName(group.title)
        let pkgRoot = workdir.appendingPathComponent(folderName, isDirectory: true)
            .standardizedFileURL
        guard pkgRoot.deletingLastPathComponent().standardizedFileURL
                == workdir.standardizedFileURL else {
            throw NSError(
                domain: "PackageExporter",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "分组名称无法安全用于报销包目录"]
            )
        }
        try fm.createDirectory(at: pkgRoot, withIntermediateDirectories: true)

        // 2. 生成 Excel 详单放进文件夹。
        let xlsxURL = pkgRoot.appendingPathComponent("发票详单.xlsx")
        try XlsxWriter.write(columns: InvoiceExporter.columns,
                             rows: InvoiceExporter.rows(of: group),
                             to: xlsxURL)

        // 3. 复制全部 PDF 原件。用易读的原文件名；重名自动追加序号。
        var usedNames = Set<String>()
        for inv in invoices {
            let base = safeName(filenameWithoutExt(inv.originalFileName))
            let unique = uniqueName(base, ext: "pdf", in: &usedNames)
            let src = InvoiceFileStore.url(forStoredName: inv.storedFileName)
            let dest = pkgRoot.appendingPathComponent(unique)
            try fm.copyItem(at: src, to: dest)
        }

        // 4. 把 pkgRoot 打包成 zip（保留内部文件夹结构）。
        try zipDirectory(workdir, pkgRoot: pkgRoot, to: temporaryZip)
        let packedCount = try packedPDFCount(in: temporaryZip)
        guard packedCount == invoices.count else {
            throw NSError(
                domain: "PackageExporter",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey:
                    "报销包校验失败：应包含 \(invoices.count) 份 PDF，实际为 \(packedCount) 份"]
            )
        }

        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: temporaryZip)
        } else {
            try fm.moveItem(at: temporaryZip, to: url)
        }
    }

    /// 建议的默认 zip 文件名。
    static func suggestedFilename(_ group: ReimburseGroup) -> String {
        let d = Self.fileDateFmt.string(from: Date())
        let safe = safeName(group.title)
        let amount = String(format: "%.2f", group.totalAmount)
        return "\(safe)_报销包_\(amount)元_\(d).zip"
    }

    // MARK: - 内部

    /// 在 workdir 下打包：让 zip 内保留 pkgRoot 这一层文件夹。
    /// PDF 平铺在 pkgRoot 下（无子目录），故直接递归打包该文件夹即可。
    private static func zipDirectory(_ workdir: URL, pkgRoot: URL, to url: URL) throws {
        let folderName = pkgRoot.lastPathComponent
        let process = Process()
        process.currentDirectoryURL = workdir
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        // -q 安静；-X 不存扩展属性；-r 递归；目标是 folderName/ 整个文件夹。
        process.arguments = ["-q", "-X", "-r", url.path, folderName]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "PackageExporter", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "zip 打包失败 (exit \(process.terminationStatus))"])
        }
    }

    /// 读取 zip 目录，核对实际打包进去的 PDF 数量。
    private static func packedPDFCount(in url: URL) throws -> Int {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-Z1", url.path]
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "PackageExporter", code: 4,
                          userInfo: [NSLocalizedDescriptionKey:
                            "报销包校验失败 (exit \(process.terminationStatus))"])
        }
        let entries = String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
        return entries.filter { $0.lowercased().hasSuffix(".pdf") }.count
    }

    private static func safeName(_ s: String) -> String {
        let cleaned = s.replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "未命名" : cleaned
    }

    private static func filenameWithoutExt(_ name: String) -> String {
        (name as NSString).deletingPathExtension
    }

    /// 生成不重名的文件名（base.ext / base-2.ext …）。
    private static func uniqueName(_ base: String, ext: String, in used: inout Set<String>) -> String {
        var candidate = "\(base).\(ext)"
        var i = 2
        while used.contains(candidate) {
            candidate = "\(base)-\(i).\(ext)"
            i += 1
        }
        used.insert(candidate)
        return candidate
    }

    private static let fileDateFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyyMMdd"
        return f
    }()
}

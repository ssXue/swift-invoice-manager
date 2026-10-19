import Foundation

/// 最小 xlsx 生成器（零第三方依赖）。
///
/// .xlsx 本质是一个 zip 包，内含若干 OOXML 文件。本生成器只支持
/// “单工作表 + 纯文本单元格 + 表头”，足以输出发票详单。
/// zip 容器通过调用系统 /usr/bin/zip 打包（macOS 自带）。
struct XlsxWriter {

    /// 一行数据：单元格均为字符串。
    struct Row {
        let cells: [String]
    }

    /// 生成 xlsx 到指定 URL（覆盖）。columns 为表头，rows 为数据行。
    static func write(columns: [String], rows: [Row], to url: URL) throws {
        // 显式创建临时工作目录（含父级），避免某些环境下 temporaryDirectory 父级不存在。
        let workdir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("xlsx_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workdir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workdir) }

        // 构建 zip 所需的最小文件集合。
        try writeContentTypes(workdir)
        try writeRels(workdir)
        try writeWorkbook(workdir)
        try writeWorkbookRels(workdir)
        try writeStyles(workdir)
        try writeSheet(workdir, columns: columns, rows: rows)

        // 打包成 xlsx（store，不压缩即可，zip 默认会压缩）。
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        try zipDirectory(workdir, to: url)
    }

    // MARK: - sheet 内容

    /// 写字符串到文件，自动创建父目录（String.write 不会自建目录）。
    private static func writeFile(_ dir: URL, relative: String, content: String) throws {
        let url = dir.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func writeSheet(_ dir: URL, columns: [String], rows: [Row]) throws {
        var s = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        s += "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
        // 列宽：表头加宽一点
        s += "<cols>"
        for _ in columns {
            s += "<col min=\"1\" max=\"\(max(columns.count,1))\" width=\"18\" customWidth=\"1\"/>"
        }
        s += "</cols>"
        s += "<sheetData>"
        // 表头行（样式 1 = 加粗）
        s += "<row r=\"1\">"
        for (i, c) in columns.enumerated() {
            s += cell(r: 1, c: i + 1, v: escape(c), style: 1)
        }
        s += "</row>"
        // 数据行
        for (ri, row) in rows.enumerated() {
            let rowNum = ri + 2
            s += "<row r=\"\(rowNum)\">"
            for (ci, v) in row.cells.enumerated() {
                s += cell(r: rowNum, c: ci + 1, v: escape(v), style: 0)
            }
            s += "</row>"
        }
        s += "</sheetData></worksheet>"
        // 注意：sheet 必须在 xl/worksheets/ 下，与 [Content_Types].xml 的
        // Override PartName 及 workbook rels 的 Target 路径一致。
        try writeFile(dir, relative: "xl/worksheets/sheet1.xml", content: s)
    }

    /// c 元素。纯文本统一用 inlineStr，避免类型推断与日期格式化的麻烦。
    private static func cell(r: Int, c: Int, v: String, style: Int) -> String {
        let ref = columnLetter(c) + String(r)
        return "<c r=\"\(ref)\" s=\"\(style)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(v)</t></is></c>"
    }

    /// 1→A, 27→AA
    private static func columnLetter(_ n: Int) -> String {
        var n = n, out = ""
        while n > 0 {
            n -= 1
            out = String(UnicodeScalar(65 + n % 26)!) + out
            n /= 26
        }
        return out
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - 其余 OOXML 部件（固定模板）

    private static func writeContentTypes(_ dir: URL) throws {
        let s = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
        <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
        <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
        </Types>
        """
        try writeFile(dir, relative: "[Content_Types].xml", content: s)
    }

    private static func writeRels(_ dir: URL) throws {
        let s = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
        </Relationships>
        """
        try writeFile(dir, relative: "_rels/.rels", content: s)
    }

    private static func writeWorkbook(_ dir: URL) throws {
        // 注意：<sheet> 元素上声明 xmlns:r 并带 state，与 openpyxl/Excel 生成的
        // 一致；部分读取器对 r:id 命名空间解析较严格，这样最兼容。
        let s = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <sheets><sheet xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" name="发票详单" sheetId="1" state="visible" r:id="rId1"/></sheets>
        </workbook>
        """
        try writeFile(dir, relative: "xl/workbook.xml", content: s)
    }

    private static func writeWorkbookRels(_ dir: URL) throws {
        // worksheet 的 Target 用绝对路径 /xl/worksheets/sheet1.xml，
        // 与 Excel/openpyxl 一致；部分读取器对相对路径拼接较严格。
        let s = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="/xl/worksheets/sheet1.xml"/>
        <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        </Relationships>
        """
        try writeFile(dir, relative: "xl/_rels/workbook.xml.rels", content: s)
    }

    /// 样式：s=1 加粗（表头），s=0 默认。
    private static func writeStyles(_ dir: URL) throws {
        let s = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <fonts count="2"><font/><font><b/></font></fonts>
        <fills count="1"><fill><patternFill patternType="none"/></fill></fills>
        <borders count="1"><border/></borders>
        <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
        <cellXfs count="2">
        <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
        <xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/>
        </cellXfs>
        </styleSheet>
        """
        try writeFile(dir, relative: "xl/styles.xml", content: s)
    }

    // MARK: - zip

    /// 调用系统 zip 把 workdir 中的文件打包到 url。
    /// 只打包具体文件列表，避免把空目录条目打进包里（那会让部分读取器困惑）。
    private static func zipDirectory(_ workdir: URL, to url: URL) throws {
        let files = ["[Content_Types].xml",
                     "_rels/.rels",
                     "xl/workbook.xml",
                     "xl/_rels/workbook.xml.rels",
                     "xl/styles.xml",
                     "xl/worksheets/sheet1.xml"]
        let process = Process()
        process.currentDirectoryURL = workdir
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        // -q 安静；-X 不存扩展属性；最后是目标文件 + 具体文件列表。
        process.arguments = ["-q", "-X", url.path] + files
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "XlsxWriter", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "zip 打包失败 (exit \(process.terminationStatus))"])
        }
    }
}

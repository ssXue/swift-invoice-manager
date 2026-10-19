import Foundation

// MARK: - 模型

/// 淘宝订单（从淘宝导出的订单 Excel 解析而来）。
/// 一个订单可占多个 Excel 行：首行带订单号与订单级字段，续行只有商品明细。
struct TaobaoOrder: Codable, Equatable, Identifiable {
    /// 订单号（淘宝导出为长数字串，统一按字符串处理）。
    let orderID: String
    /// 订单提交时间。
    let date: Date?
    /// 订单状态原文（如“交易成功”）。
    var status: String
    /// 店铺名称。
    var shopName: String
    /// 商品明细（每个 Excel 行一项）。
    var items: [TaobaoOrderItem]
    /// 实付金额（订单级，仅首行有；已含运费）。
    var paidAmount: Double?
    /// 运费（订单级）。
    var freight: Double

    var id: String { orderID }
}

/// 订单内单个商品行。
struct TaobaoOrderItem: Codable, Equatable, Hashable {
    /// 商品名称。
    var name: String
    /// 型号/款式。
    var model: String
    /// 数量。
    var quantity: Int
    /// 该行商品单价（元）。
    var amount: Double?
}

// MARK: - 解析错误

/// 订单表解析失败的具体原因。
enum TaobaoXlsxError: Error, LocalizedError {
    /// 解压失败：多半不是有效的 .xlsx（xlsx 本质是 zip）。
    case unzipFailed(Int32)
    /// zip 结构里缺少必需部件（workbook / worksheet）。
    case missingParts
    /// worksheet XML 无法解析。
    case parseFailed(String)
    /// 前 10 行里找不到表头（需同时含“订单号”与“实付金额”）。
    case headerNotFound
    /// 表头缺少必需列。
    case missingColumns([String])
    /// 表里没有订单数据。
    case noOrders

    var errorDescription: String? {
        switch self {
        case .unzipFailed(let code):
            return "无法解压文件（exit \(code)），可能不是有效的 .xlsx 订单表"
        case .missingParts:
            return "文件结构不完整：缺少工作表（不是标准的 Excel 文件？）"
        case .parseFailed(let reason):
            return "工作表解析失败：\(reason)"
        case .headerNotFound:
            return "未找到表头行（需要包含“订单号”“实付金额”等列名）"
        case .missingColumns(let cols):
            return "缺少必需列：\(cols.joined(separator: "、"))"
        case .noOrders:
            return "表中没有订单数据"
        }
    }
}

// MARK: - 解析器

/// 淘宝订单表解析器：.xlsx → [TaobaoOrder]。
///
/// 读取路径与 `XlsxWriter` 的写入路径对称：调系统 `/usr/bin/unzip` 解到临时目录，
/// 再用 Foundation `XMLParser` 解析 sharedStrings 与第一个 worksheet。
/// 零第三方依赖，单元格类型兼容 t="s"（淘宝导出全是这种，连数字都是共享字符串）、
/// t="inlineStr"、t="str" 与裸数字。
enum TaobaoXlsxReader {

    /// 解析指定 .xlsx。失败抛 TaobaoXlsxError。
    static func readOrders(url: URL) throws -> [TaobaoOrder] {
        let fm = FileManager.default
        let workdir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("tbx_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workdir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workdir) }

        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        try unzip(url, to: workdir)

        let sheetURL = workdir.appendingPathComponent(firstSheetPath(in: workdir))
        guard fm.fileExists(atPath: sheetURL.path) else {
            throw TaobaoXlsxError.missingParts
        }

        let shared = loadSharedStrings(
            at: workdir.appendingPathComponent("xl/sharedStrings.xml"))
        let grid = try parseSheet(at: sheetURL, sharedStrings: shared)

        return try orders(fromGrid: grid)
    }

    // MARK: 金额 / 日期 / 数字解析（导出格式见测试样本）

    /// “￥518.00” / “1,234.50” / “518” → Double。空串或非法返回 nil。
    static func parseAmount(_ raw: String?) -> Double? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
            return nil
        }
        for junk in ["￥", "¥", ",", "，", " ", "元"] {
            s = s.replacingOccurrences(of: junk, with: "")
        }
        return Double(s)
    }

    /// “2026-09-29 09:39:54” 等常见导出格式 → Date（东八区）。
    static func parseDate(_ raw: String?) -> Date? {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
            return nil
        }
        for fmt in ["yyyy-MM-dd HH:mm:ss", "yyyy/MM/dd HH:mm:ss",
                    "yyyy-MM-dd", "yyyy/MM/dd"] {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone(identifier: "Asia/Shanghai")
            df.dateFormat = fmt
            if let d = df.date(from: s) { return d }
        }
        return nil
    }

    /// “2” / “2.0” → Int；非法返回 0。
    static func parseQuantity(_ raw: String?) -> Int {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
            return 0
        }
        return Int(Double(s) ?? 0)
    }

    // MARK: - 网格 → 订单

    private static func orders(fromGrid grid: [[String]]) throws -> [TaobaoOrder] {
        // 表头：前 10 行里找同时含“订单号”与“实付金额”的行，容忍导出前的说明行。
        guard let headerIdx = grid.prefix(10).firstIndex(where: {
            $0.contains("订单号") && $0.contains("实付金额")
        }) else {
            throw TaobaoXlsxError.headerNotFound
        }

        func col(_ name: String) -> Int? {
            grid[headerIdx].firstIndex(of: name)
        }
        let required = ["订单号", "店铺名称", "实付金额"]
        let missing = required.filter { col($0) == nil }
        if !missing.isEmpty { throw TaobaoXlsxError.missingColumns(missing) }

        let cOrder = col("订单号")!
        let cShop = col("店铺名称")!
        let cPaid = col("实付金额")!
        let cDate = col("订单提交时间")
        let cStatus = col("订单状态")
        let cItem = col("商品名称")
        let cModel = col("型号款式")
        let cQty = col("商品数量")
        let cAmount = col("商品金额")
        let cFreight = col("运费")

        var result: [TaobaoOrder] = []
        for row in grid[(headerIdx + 1)...] {
            func cell(_ i: Int?) -> String {
                guard let i, row.indices.contains(i) else { return "" }
                return row[i]
            }
            let itemName = cell(cItem).trimmingCharacters(in: .whitespacesAndNewlines)
            let orderID = cell(cOrder).trimmingCharacters(in: .whitespacesAndNewlines)

            // 续行（无订单号）：商品明细归并到上一笔订单。
            if orderID.isEmpty {
                if !itemName.isEmpty, !result.isEmpty {
                    result[result.count - 1].items.append(
                        TaobaoOrderItem(name: itemName,
                                        model: cell(cModel),
                                        quantity: parseQuantity(cell(cQty)),
                                        amount: parseAmount(cell(cAmount))))
                }
                continue
            }

            var order = TaobaoOrder(
                orderID: orderID,
                date: parseDate(cell(cDate)),
                status: cell(cStatus),
                shopName: cell(cShop),
                items: [],
                paidAmount: parseAmount(cell(cPaid)),
                freight: parseAmount(cell(cFreight)) ?? 0
            )
            if !itemName.isEmpty {
                order.items.append(
                    TaobaoOrderItem(name: itemName,
                                    model: cell(cModel),
                                    quantity: parseQuantity(cell(cQty)),
                                    amount: parseAmount(cell(cAmount))))
            }
            result.append(order)
        }

        guard !result.isEmpty else { throw TaobaoXlsxError.noOrders }
        return result
    }

    // MARK: - zip

    private static func unzip(_ url: URL, to dir: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-o", "-q", url.path, "-d", dir.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw TaobaoXlsxError.unzipFailed(process.terminationStatus)
        }
    }

    /// 从 workbook.xml + rels 定位第一个工作表在 zip 内的路径。
    /// 解析不了就退回约定俗成的 xl/worksheets/sheet1.xml。
    private static func firstSheetPath(in workdir: URL) -> String {
        let fallback = "xl/worksheets/sheet1.xml"
        guard let workbook = try? String(contentsOf: workdir.appendingPathComponent("xl/workbook.xml"),
                                         encoding: .utf8),
              let rels = try? String(contentsOf: workdir.appendingPathComponent("xl/_rels/workbook.xml.rels"),
                                     encoding: .utf8) else {
            return fallback
        }
        // 第一个 <sheet …> 的 r:id
        guard let sheetTag = workbook.range(of: "<sheet\\b[^>]*>", options: .regularExpression)
                .map({ String(workbook[$0]) }),
              let idRange = sheetTag.range(of: "r:id=\"([^\"]+)\"", options: .regularExpression) else {
            return fallback
        }
        let rid = String(sheetTag[idRange]).replacingOccurrences(of: "r:id=\"", with: "")
            .replacingOccurrences(of: "\"", with: "")
        // rels 里找同 Id 的 Target
        guard let relTag = rels.range(of: "<Relationship\\b[^>]*Id=\"\(rid)\"[^>]*/>",
                                      options: .regularExpression)
                .map({ String(rels[$0]) }),
              let targetRange = relTag.range(of: "Target=\"([^\"]+)\"", options: .regularExpression) else {
            return fallback
        }
        var target = String(relTag[targetRange]).replacingOccurrences(of: "Target=\"", with: "")
            .replacingOccurrences(of: "\"", with: "")
        if target.hasPrefix("/") {
            target = String(target.dropFirst())          // 绝对路径：去掉开头的 /
        } else if !target.hasPrefix("xl/") {
            target = "xl/" + target                       // 相对路径：基于 xl/ 解析
        }
        return target
    }

    // MARK: - XML 部件解析

    private static func loadSharedStrings(at url: URL) -> [String] {
        guard FileManager.default.fileExists(atPath: url.path),
              let parser = XMLParser(contentsOf: url) else { return [] }
        let delegate = SharedStringsParser()
        parser.delegate = delegate
        guard parser.parse() else { return [] }
        return delegate.strings
    }

    private static func parseSheet(at url: URL, sharedStrings: [String]) throws -> [[String]] {
        guard let parser = XMLParser(contentsOf: url) else {
            throw TaobaoXlsxError.missingParts
        }
        let delegate = SheetGridParser(shared: sharedStrings)
        parser.delegate = delegate
        guard parser.parse() else {
            throw TaobaoXlsxError.parseFailed(
                parser.parserError?.localizedDescription ?? "未知错误")
        }
        // 行号转数组（列间空洞补空串），行按出现顺序（即行号顺序）。
        return delegate.rows.map { row -> [String] in
            guard !row.cells.isEmpty else { return [] }
            let maxCol = row.cells.keys.max() ?? 0
            return (1...maxCol).map { row.cells[$0] ?? "" }
        }
    }
}

// MARK: - XMLParser 委托

/// sharedStrings.xml → [String]。<si> 内所有 <t> 文本拼接（兼容富文本分段）。
private final class SharedStringsParser: NSObject, XMLParserDelegate {
    private(set) var strings: [String] = []
    private var current = ""
    private var inSI = false
    private var inT = false

    func parser(_ parser: XMLParser, didStartElement name: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        switch name {
        case "si": current = ""; inSI = true
        case "t": if inSI { inT = true }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inT { current += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        switch name {
        case "t": inT = false
        case "si":
            strings.append(current)
            inSI = false
        default: break
        }
    }
}

/// worksheet.xml → [[列号: 单元格文本]]。兼容 t="s"/"inlineStr"/"str"/数字。
private final class SheetGridParser: NSObject, XMLParserDelegate {
    private let shared: [String]
    private(set) var rows: [(number: Int, cells: [Int: String])] = []

    private var rowNumber = 0
    private var cells: [Int: String] = [:]
    private var cellCol = 0
    private var cellType: String?
    private var cellText = ""
    private var capturing = false

    init(shared: [String]) { self.shared = shared }

    func parser(_ parser: XMLParser, didStartElement name: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        switch name {
        case "row":
            cells = [:]
            rowNumber = Int(attributeDict["r"] ?? "") ?? (rows.count + 1)
        case "c":
            cellCol = Self.columnIndex(attributeDict["r"] ?? "")
            cellType = attributeDict["t"]
            cellText = ""
        case "v":
            capturing = true
        case "t":
            // inlineStr 的文本在 <c t="inlineStr"><is><t>… 里
            if cellType == "inlineStr" { capturing = true }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if capturing { cellText += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        switch name {
        case "v", "t":
            capturing = false
        case "c":
            cells[cellCol] = resolvedCellText
        case "row":
            if !cells.isEmpty { rows.append((rowNumber, cells)) }
        default: break
        }
    }

    private var resolvedCellText: String {
        guard !cellText.isEmpty else { return "" }
        if cellType == "s", let idx = Int(cellText), idx >= 0, idx < shared.count {
            return shared[idx]
        }
        return cellText
    }

    /// "BC23" → 列号（1 起）。
    private static func columnIndex(_ ref: String) -> Int {
        var col = 0
        for ch in ref {
            guard let scalar = ch.asciiValue, scalar >= 65, scalar <= 90 else { break }
            col = col * 26 + Int(scalar - 64)
        }
        return max(col, 1)
    }
}

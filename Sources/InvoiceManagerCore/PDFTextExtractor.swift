import Foundation
import PDFKit

/// 用 PDFKit 读取 PDF 文本层，等效于现有 Python 的 pdfplumber 文本提取。
/// 电子发票自带文本层，无需 OCR。
enum PDFTextExtractor {
    /// 提取整个 PDF 的纯文本（拼接所有页），附带几何定位器（见 TemplateMatcher.Locator）：
    /// 文本流里的顺序不可靠时，靠它量每段文字的横向位置。
    static func text(from url: URL) -> (text: String, locate: TemplateMatcher.Locator)? {
        guard let document = PDFDocument(url: url) else { return nil }
        var starts: [Int] = []
        var pieces: [String] = []
        // 各页在拼接文本里的起点（UTF-16 计数，与 NSRange 同口径；+1 是页间换行）。
        var cursor = 0
        for i in 0..<document.pageCount {
            starts.append(cursor)
            guard let s = document.page(at: i)?.string else { continue }
            pieces.append(s)
            cursor += s.utf16.count + 1
        }
        let text = pieces.joined(separator: "\n")
        guard !text.isEmpty else { return nil }
        return (text, { range in
            // 换成页内范围再量：PDFPage.selection(for:) 只认本页字符串的下标。
            guard let index = starts.lastIndex(where: { $0 <= range.location }),
                  let page = document.page(at: index),
                  let selection = page.selection(
                      for: NSRange(location: range.location - starts[index], length: range.length))
            else { return nil }
            let box = page.bounds(for: .mediaBox)
            guard box.width > 0 else { return nil }
            return Double((selection.bounds(for: page).minX - box.minX) / box.width)
        })
    }
}

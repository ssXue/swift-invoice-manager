import Foundation
import PDFKit

/// 用 PDFKit 读取 PDF 文本层，等效于现有 Python 的 pdfplumber 文本提取。
/// 电子发票自带文本层，无需 OCR。
enum PDFTextExtractor {
    /// 提取整个 PDF 的纯文本（拼接所有页）。
    static func text(from url: URL) -> String? {
        guard let document = PDFDocument(url: url) else { return nil }
        var pieces: [String] = []
        for i in 0..<document.pageCount {
            if let page = document.page(at: i), let s = page.string {
                pieces.append(s)
            }
        }
        let joined = pieces.joined(separator: "\n")
        return joined.isEmpty ? nil : joined
    }
}

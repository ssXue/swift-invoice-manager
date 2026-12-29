import Foundation

/// 发票解析对外入口：PDF 路径 → 提取文本层 → 模板匹配 → 结构化结果。
/// 对应 app/ocr/processor.py 的 process_invoice_pdf。
enum FapiaoParser {
    /// 解析逻辑版本号：改模板/提取规则时 +1。
    /// 启动时的自动补全（InvoiceWorkspaceView.autoFillEmptyFieldsIfNeeded）
    /// 靠它判断是否要对未报销发票再跑一遍。
    /// v2：个人票不再把销方写成购方；法定全称不再在「集团 / 分公司」处截断；
    /// 「中国铁路」不再把增值税发票送进客票模板。
    /// v3：容忍 OFD 转 PDF 票的字间距空格、康熙部首变体字、「¥」后空格。
    /// v4：购销方名和税号按页面左右栏定序，文本流乱序时不再互换。
    static let parserVersion = 4

    /// 解析指定 PDF。失败（无法打开或无文本层）返回 nil。
    static func parse(pdf url: URL) -> ParsedInvoice? {
        guard let extracted = PDFTextExtractor.text(from: url) else { return nil }
        let parsed = TemplateMatcher.match(text: extracted.text, locate: extracted.locate)
        // 文本层提取成功但一个字段都没识别出来，视为未识别（仍返回，UI 可提示）。
        return parsed
    }
}

import SwiftUI
import PDFKit

/// 用 PDFKit 预览发票原文。NSViewRepresentable 包装 PDFView。
/// 按宽度缩放（autoScales + continuous）：优先可读性，宁可滚动——
/// 整页适配（singlePage）试过被否：全但小，看不清。
/// 横扫呼出 OSD 的多版方案（SwiftUI 手势 / scrollWheel 覆写 /
/// 本地监听器双通道 / NSPanGestureRecognizer 拖动）均被否，
/// 2026-10-04 整体回退；OSD 呼出 = 悬浮按钮 + ⌘\，见 InvoiceDetailView。
struct PDFPreviewView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.document = PDFDocument(url: url)
        return pdfView
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if nsView.document?.documentURL != url {
            nsView.document = PDFDocument(url: url)
        }
    }
}

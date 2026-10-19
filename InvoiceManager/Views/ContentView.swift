import SwiftUI
import SwiftData

/// 应用根视图。三栏 NavigationSplitView 全部在 InvoiceWorkspaceView 内，
/// 数据看板与分组共享同一个左栏，无需额外导航层。
struct ContentView: View {
    var body: some View {
        InvoiceWorkspaceView()
            .frame(minWidth: 1040, minHeight: 640)
    }
}

import SwiftUI
import SwiftData

/// 数据看板：与发票库共用“主视觉 + 中性数据卡”的视觉语言。
/// 数据来自 SwiftData，聚合逻辑见 InvoiceAnalytics。
struct DashboardView: View {
    @Query private var invoices: [Invoice]
    @Query private var groups: [ReimburseGroup]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                DashboardHero(
                    invoiceCount: invoices.count,
                    projectCount: groups.count,
                    totalAmount: totalAmount,
                    monthAmount: invoicesAmount(inMonth: .now),
                    pendingCount: groups.filter { $0.status == .pending }.count,
                    exportedCount: groups.filter { $0.status == .exported }.count,
                    reimbursedCount: groups.filter { $0.status == .reimbursed }.count
                )

                sectionTitle("概览", subtitle: "数据自动更新")
                summaryCards

                sectionTitle("支出结构", subtitle: "鼠标悬停看明细")
                chartsGrid
            }
            .padding(20)
        }
        .background {
            LinearGradient(
                colors: [
                    Color.accentColor.opacity(0.045),
                    Color.purple.opacity(0.025),
                    Color.clear
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .navigationTitle("统计")
    }

    // MARK: - 汇总卡片

    private var summaryCards: some View {
        let thisMonth = invoicesAmount(inMonth: .now)
        let stats: [(String, String, String, Double, Color)] = [
            ("doc.text.fill", "发票数", "\(invoices.count) 张",
             Double(invoices.count), .blue),
            ("yensign.circle.fill", "累计金额", "¥\(String(format: "%.2f", totalAmount))",
             totalAmount, .purple),
            ("folder.fill", "导出次数", "\(groups.count) 个",
             Double(groups.count), .cyan),
            ("calendar", "本月金额", "¥\(String(format: "%.2f", thisMonth))",
             thisMonth, .orange),
        ]
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                ForEach(stats, id: \.1) { item in
                    SummaryCard(
                        icon: item.0,
                        title: item.1,
                        value: item.2,
                        animationValue: item.3,
                        tint: item.4
                    )
                }
            }

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 12),
                    GridItem(.flexible(), spacing: 12)
                ],
                spacing: 12
            ) {
                ForEach(stats, id: \.1) { item in
                    SummaryCard(
                        icon: item.0,
                        title: item.1,
                        value: item.2,
                        animationValue: item.3,
                        tint: item.4
                    )
                }
            }
        }
    }

    private var chartsGrid: some View {
        let analytics = invoices.map {
            AnalyticsInvoice(amount: $0.amount,
                             sellerName: $0.sellerName,
                             itemName: $0.itemName,
                             invoiceDate: $0.invoiceDate,
                             groupTitle: $0.group?.title)
        }
        let charts: [PieChartView] = [
            PieChartView(title: "按卖家",
                         icon: "building.2.fill",
                         tint: .blue,
                         slices: toUIData(InvoiceAnalytics.bySeller(analytics)),
                         centerText: "卖家分布"),
            PieChartView(title: "按商品",
                         icon: "shippingbox.fill",
                         tint: .orange,
                         slices: toUIData(InvoiceAnalytics.byItem(analytics)),
                         centerText: "商品分布"),
            PieChartView(title: "按月份",
                         icon: "calendar",
                         tint: .purple,
                         slices: toUIData(InvoiceAnalytics.byMonth(analytics)),
                         centerText: "月度分布"),
            PieChartView(title: "按记录",
                         icon: "folder.fill",
                         tint: .cyan,
                         slices: toUIData(InvoiceAnalytics.byGroup(analytics)),
                         centerText: "记录分布"),
        ]
        return LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 16),
                GridItem(.flexible(), spacing: 16)
            ],
            spacing: 16
        ) {
            ForEach(charts.indices, id: \.self) { i in
                charts[i].frame(minHeight: 238, alignment: .top)
            }
        }
    }

    // MARK: - 工具

    private var totalAmount: Double {
        invoices.compactMap(\.amount).filter { $0 > 0 }.reduce(0, +)
    }

    private func sectionTitle(_ title: String, subtitle: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.title3.weight(.semibold))
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    /// 某月份发票金额合计。
    private func invoicesAmount(inMonth date: Date) -> Double {
        let cal = Calendar(identifier: .gregorian)
        let target = cal.dateComponents([.year, .month], from: date)
        return invoices.compactMap { inv -> Double? in
            guard let d = inv.invoiceDate,
                  let amount = inv.amount, amount > 0 else { return nil }
            let comps = cal.dateComponents([.year, .month], from: d)
            return comps.year == target.year && comps.month == target.month ? amount : nil
        }.reduce(0, +)
    }

    /// Core 的 ChartSlice → UI 的 ChartSliceData。
    private func toUIData(_ slices: [ChartSlice]) -> [ChartSliceData] {
        slices.map { ChartSliceData(label: $0.label, value: $0.value, fraction: $0.fraction) }
    }
}

private struct SummaryCard: View {
    let icon: String
    let title: String
    let value: String
    let animationValue: Double
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(0.13))
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: animationValue))
                    .animation(reduceMotion ? nil : .smooth(duration: 0.24),
                               value: animationValue)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(
                    isHovered ? 0.92 : 0.74
                ))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(isHovered ? 0.1 : 0.055), lineWidth: 1)
        }
        // 悬停只做背景提亮；阴影固定，不做网页式的「上浮」效果。
        .shadow(color: tint.opacity(0.04), radius: 6, y: 2)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14),
                   value: isHovered)
    }
}

private struct DashboardHero: View {
    let invoiceCount: Int
    let projectCount: Int
    let totalAmount: Double
    let monthAmount: Double
    let pendingCount: Int
    let exportedCount: Int
    let reimbursedCount: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var reimbursedRatio: Double {
        guard projectCount > 0 else { return 0 }
        return Double(reimbursedCount) / Double(projectCount)
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LinearGradient.brand)

            GeometryReader { proxy in
                Circle()
                    .fill(Color.cyan.opacity(0.28))
                    .frame(width: 250, height: 250)
                    .blur(radius: 42)
                    .offset(x: proxy.size.width - 140, y: -130)
                Circle()
                    .fill(Color.purple.opacity(0.3))
                    .frame(width: 180, height: 180)
                    .blur(radius: 38)
                    .offset(x: proxy.size.width * 0.44, y: 95)
                Image(systemName: "chart.pie.fill")
                    .font(.system(size: 138, weight: .bold))
                    .foregroundStyle(.white.opacity(0.055))
                    .rotationEffect(.degrees(-10))
                    .position(x: max(0, proxy.size.width - 90),
                              y: proxy.size.height / 2)
            }
            .allowsHitTesting(false)

            ViewThatFits(in: .horizontal) {
                regularContent
                compactContent
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.2), lineWidth: 1)
        }
        .shadow(color: Color.blue.opacity(0.18), radius: 6, y: 2)
        .animation(reduceMotion ? nil : .smooth(duration: 0.35),
                   value: reimbursedRatio)
        .accessibilityElement(children: .contain)
    }

    private var regularContent: some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                Label("本月支出", systemImage: "sparkles")
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.9))
                Text("¥\(monthAmount, specifier: "%.2f")")
                    .font(.heroAmount)
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .contentTransition(.numericText(value: monthAmount))
                Text("本月支出 · 累计 ¥\(totalAmount, specifier: "%.2f")")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.78))
                statusChips
            }
            Spacer(minLength: 16)
            VStack(spacing: 5) {
                Gauge(value: reimbursedRatio) {
                    EmptyView()
                } currentValueLabel: {
                    Text("\(Int((reimbursedRatio * 100).rounded()))%")
                        .font(.caption2.weight(.bold).monospacedDigit())
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(.white)
                .foregroundStyle(.white)
                .frame(width: 66, height: 66)
                .accessibilityLabel("已报销率")
                Text("已报销率")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.72))
            }
        }
        .padding(18)
        .frame(minWidth: 520, minHeight: 158, alignment: .leading)
    }

    private var compactContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("本月支出", systemImage: "sparkles")
                    .font(.headline)
                Spacer()
                Text("\(invoiceCount) 张")
                    .font(.caption.weight(.semibold).monospacedDigit())
            }
            Text("¥\(monthAmount, specifier: "%.2f")")
                .font(.heroAmount)
                .monospacedDigit()
                .contentTransition(.numericText(value: monthAmount))
            Text("本月支出 · 累计 ¥\(totalAmount, specifier: "%.2f")")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.78))
            HStack(spacing: 7) {
                statusChip(icon: "doc.text.fill", text: "\(invoiceCount) 张")
                statusChip(icon: "folder.fill", text: "\(projectCount) 份记录")
                statusChip(icon: "circle", text: "\(pendingCount) 未导出")
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(minHeight: 154, alignment: .leading)
    }

    private var statusChips: some View {
        HStack(spacing: 7) {
            statusChip(icon: "doc.text.fill", text: "\(invoiceCount) 张发票")
            statusChip(icon: "folder.fill", text: "\(projectCount) 份记录")
            statusChip(icon: "circle", text: "\(pendingCount) 未导出")
            if exportedCount > 0 {
                statusChip(icon: "circle.fill", text: "\(exportedCount) 已导出")
            }
            if reimbursedCount > 0 {
                statusChip(icon: "checkmark.circle.fill",
                           text: "\(reimbursedCount) 已报销")
            }
        }
    }

    private func statusChip(icon: String, text: String) -> some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.11), in: Capsule())
            .overlay {
                Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1)
            }
    }
}

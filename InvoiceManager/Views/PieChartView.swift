import SwiftUI

/// 原生自绘饼图。左侧 Canvas 画扇形，右侧图例列表。
/// 鼠标悬停某扇区时高亮（外扩 + 描边）。
struct PieChartView: View {
    let title: String
    let icon: String
    let tint: Color
    let slices: [ChartSliceData]
    let centerText: String

    @State private var hoveredIndex: Int? = nil
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 调色板（环形渐变感）。
    private static let palette: [Color] = [
        Color(red: 0.35, green: 0.55, blue: 0.95),
        Color(red: 0.98, green: 0.62, blue: 0.42),
        Color(red: 0.40, green: 0.80, blue: 0.55),
        Color(red: 0.90, green: 0.56, blue: 0.78),
        Color(red: 0.95, green: 0.78, blue: 0.36),
        Color(red: 0.55, green: 0.70, blue: 0.85),
        Color(red: 0.80, green: 0.80, blue: 0.85),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(tint.opacity(0.13))
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(tint)
                }
                .frame(width: 32, height: 32)
                Text(title).font(.headline)
                Spacer()
                Text("\(slices.count) 类")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.055), in: Capsule())
            }
            if slices.isEmpty {
                emptyState
            } else {
                HStack(alignment: .top, spacing: 16) {
                    canvas
                    legend
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(
                    isHovered ? 0.9 : 0.74
                ))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(isHovered ? 0.1 : 0.055), lineWidth: 1)
        }
        .shadow(color: tint.opacity(isHovered ? 0.09 : 0.035),
                radius: isHovered ? 14 : 7, y: 5)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14),
                   value: isHovered)
    }

    // MARK: - 画布

    private var canvas: some View {
        ZStack {
            Canvas { ctx, size in
                let total = slices.reduce(0) { $0 + $1.value }
                guard total > 0 else { return }
                let dim = min(size.width, size.height) - 16
                let rect = CGRect(x: (size.width - dim) / 2,
                                  y: (size.height - dim) / 2,
                                  width: dim, height: dim)
                var start = Angle.degrees(-90)
                for (i, slice) in slices.enumerated() {
                    let frac = slice.value / total
                    let end = start + Angle.degrees(frac * 360)
                    let isHovered = hoveredIndex == i
                    var path = Path()
                    let center = CGPoint(x: rect.midX, y: rect.midY)
                    let r = dim / 2
                    path.move(to: center)
                    path.addArc(center: center, radius: r,
                                startAngle: start, endAngle: end, clockwise: false)
                    path.closeSubpath()
                    ctx.opacity = hoveredIndex == nil || isHovered ? 1 : 0.5
                    ctx.fill(path, with: .color(color(for: i)))
                    if isHovered {
                        ctx.stroke(path, with: .color(.white.opacity(0.9)),
                                   lineWidth: 2)
                    }
                    start = end
                }
            }
            .frame(width: 150, height: 150)
            Circle()
                .fill(Color(nsColor: .controlBackgroundColor))
                .frame(width: 74, height: 74)
                .overlay {
                    Circle().stroke(Color.primary.opacity(0.06), lineWidth: 1)
                }
            VStack(spacing: 2) {
                Text(centerText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("\(slices.count)")
                    .font(.headline.monospacedDigit())
            }
            .allowsHitTesting(false)
        }
        // 鼠标位置 → 命中扇区索引。
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                withAnimation(hoverAnimation) {
                    hoveredIndex = hitTest(location)
                }
            case .ended:
                withAnimation(hoverAnimation) {
                    hoveredIndex = nil
                }
            }
        }
    }

    // MARK: - 图例

    private var legend: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(slices.enumerated()), id: \.element.id) { i, slice in
                HStack(spacing: 8) {
                    Circle().fill(color(for: i)).frame(width: 9, height: 9)
                    Text(slice.label).font(.caption).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(slice.value, specifier: "%.2f")")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    Text("\(slice.fraction * 100, specifier: "%.0f")%")
                        .font(.caption2).foregroundStyle(.tertiary)
                        .frame(width: 36, alignment: .trailing).monospacedDigit()
                }
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(hoveredIndex == i ? Color.accentColor.opacity(0.1) : .clear,
                            in: RoundedRectangle(cornerRadius: 5))
                .onHover { hovering in
                    withAnimation(hoverAnimation) {
                        hoveredIndex = hovering ? i : nil
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var emptyState: some View {
        HStack {
            Spacer()
            VStack(spacing: 4) {
                Image(systemName: "chart.pie").font(.title2).foregroundStyle(.tertiary)
                Text("暂无数据").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 24)
            Spacer()
        }
    }

    // MARK: - 工具

    private func color(for index: Int) -> Color {
        Self.palette[index % Self.palette.count]
    }

    private var hoverAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.12)
    }

    /// 把鼠标位置换算成扇区索引（基于角度）。
    private func hitTest(_ location: CGPoint) -> Int? {
        let size: CGFloat = 150
        let center = CGPoint(x: size / 2, y: size / 2)
        let dx = location.x - center.x
        let dy = location.y - center.y
        let r = (dx * dx + dy * dy).squareRoot()
        let radius = size / 2
        guard r >= 37, r <= radius + 6 else { return nil }
        var angle = atan2(dy, dx) * 180 / .pi   // -180~180，0 在右
        angle += 90                               // 转成 0 在上
        if angle < 0 { angle += 360 }
        let total = slices.reduce(0) { $0 + $1.value }
        guard total > 0 else { return nil }
        var acc = 0.0
        for (i, slice) in slices.enumerated() {
            acc += slice.value / total * 360
            if angle <= acc { return i }
        }
        return slices.count - 1
    }
}

/// 用于 UI 层的扇区数据（独立于 Core 的 ChartSlice，避免 Core 依赖 SwiftUI 的 Identifiable UUID 重建）。
/// 实际就是把 Core 的 ChartSlice 转成结构稳定的 UI 值类型。
struct ChartSliceData: Identifiable {
    let label: String
    let value: Double
    let fraction: Double

    var id: String { label }
}

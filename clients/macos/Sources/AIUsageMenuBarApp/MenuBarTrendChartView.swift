import AIUsageMenuBarCore
import SwiftUI

/// 按 Agent 堆叠的趋势柱状图，顶部和半高处显示虚线，悬停联动图例。
/// 性能第二步：hoveredBar 下沉到本视图自己持有（SwiftUI 官方建议：状态放在消费它的最小
/// 子视图），鼠标移动不再写 Popover 顶层 @State 触发整棵树重求值。hoverLocation 只服务过
/// 已删除的柱上小浮层，随之一起删除。
struct MenuBarTrendChartView: View {
    let bars: [MenuTrendBar]
    let legendTotals: [MenuTrendSegment]
    let ceilingFraction: Double
    let ceilingText: String
    let midpointText: String
    @State private var hoveredBar: MenuTrendBar?

    private let chartHeight: CGFloat = 92
    private let barSpacing: CGFloat = 4
    private let axisHeight: CGFloat = 12
    private let axisGap: CGFloat = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .top) {
                    Canvas { ctx, size in
                        for y in [0.5, size.height / 2 + 0.5] {
                            var path = Path()
                            path.move(to: CGPoint(x: 4, y: y))
                            path.addLine(to: CGPoint(x: size.width, y: y))
                            ctx.stroke(path, with: .color(Color.primary.opacity(y < 1 ? 0.16 : 0.12)),
                                       style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        }
                    }
                    .frame(height: chartHeight)

                    Text(ceilingText)
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .offset(y: -9)

                    HStack(spacing: barSpacing) {
                        ForEach(Array(bars.enumerated()), id: \.element.id) { index, bar in
                            VStack(spacing: axisGap) {
                                stackedBar(bar)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: chartHeight, alignment: .bottom)
                                    .opacity(dimmed(bar) ? 0.4 : 1)
                                axisLabel(bar, at: index)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }

                    if !midpointText.isEmpty {
                        Text(midpointText)
                            .font(.system(size: 9.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 2)
                            .background(.background, in: RoundedRectangle(cornerRadius: 2))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .offset(y: chartHeight / 2 - 12)
                    }

                    Color.clear
                        .frame(height: chartHeight)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let loc):
                                let nearest = MenuTrendSelection.nearestBar(
                                    in: bars, xLocation: Double(loc.x), width: Double(geo.size.width), spacing: Double(barSpacing)
                                )
                                if hoveredBar?.id != nearest?.id { hoveredBar = nearest }
                            case .ended:
                                hoveredBar = nil
                            }
                        }
                }
            }
            .frame(height: chartHeight + axisGap + axisHeight)

            if let hoveredBar, !hoveredBar.isFuture {
                legendRow
            } else {
                HStack(spacing: 14) {
                    ForEach(MenuTrendProvider.allCases.filter { $0 != .unknown }, id: \.rawValue) { provider in
                        HStack(spacing: 5) {
                            Circle().fill(providerColor(provider)).frame(width: 6, height: 6)
                            Text(provider.displayName)
                        }
                    }
                }
                .font(.system(size: 10)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 16)
            }
        }
        .onChange(of: bars) { _, _ in hoveredBar = nil }
    }

    private func dimmed(_ bar: MenuTrendBar) -> Bool {
        guard let hoveredBar else { return false }
        return hoveredBar.id != bar.id
    }

    private func axisLabel(_ bar: MenuTrendBar, at index: Int) -> some View {
        let alignment: Alignment = index == 0 ? .leading : index == bars.count - 1 ? .trailing : .center
        return Color.clear.frame(height: axisHeight)
            .overlay(alignment: alignment) {
                if !bar.label.isEmpty {
                    Text(bar.label)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
    }

    static func scaledBarHeight(ratio: Double, ceilingFraction: Double, chartHeight: CGFloat) -> CGFloat {
        chartHeight * CGFloat(ratio * ceilingFraction)
    }

    @ViewBuilder
    private func stackedBar(_ bar: MenuTrendBar) -> some View {
        if bar.isFuture {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.primary.opacity(0.12))
                .frame(height: 1)
        } else if bar.totalTokens == 0 || bar.segments.isEmpty {
            RoundedRectangle(cornerRadius: 3)
                .fill(Color.primary.opacity(0.10))
                .frame(height: 1)
        } else {
            let height = Self.scaledBarHeight(ratio: bar.ratio, ceilingFraction: ceilingFraction, chartHeight: chartHeight)
            VStack(spacing: 0) {
                // segments 自底向上排列，VStack 自顶向下绘制，反转后 Claude 在底。
                ForEach(bar.segments.reversed()) { segment in
                    Rectangle().fill(providerColor(segment.provider))
                        .frame(height: height * CGFloat(segment.fraction))
                }
            }
            .frame(height: height, alignment: .bottom)
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        }
    }

    private var legendRow: some View {
        // #177 真机反馈：「Claude」「Antigravity」之前会在图例里被折成两行——名称/数值一律
        // lineLimit(1) 禁止折行，空间不足时靠 ViewThatFits 整体降级到更小字号，不允许单词断行。
        ViewThatFits(in: .horizontal) {
            legendContent(nameSize: 11, valueSize: 11)
            legendContent(nameSize: 10, valueSize: 10)
            legendContent(nameSize: 9, valueSize: 9)
        }
        .frame(minHeight: 16)
    }

    private func legendContent(nameSize: CGFloat, valueSize: CGFloat) -> some View {
        HStack(spacing: 12) {
            Text(hoveredBar.map { $0.isFuture ? "工具" : $0.tooltipTitle } ?? "工具")
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
            let activeSegments = (hoveredBar.flatMap { $0.isFuture ? nil : $0.segments }) ?? legendTotals
            // 图例只展示三个固定 Agent；unknown 段仍参与堆叠配色，但不占图例位。
            ForEach(MenuTrendProvider.allCases.filter { $0 != .unknown }, id: \.rawValue) { provider in
                HStack(spacing: 5) {
                    Circle().fill(providerColor(provider)).frame(width: 7, height: 7)
                    Text(provider.displayName)
                        .font(.system(size: nameSize))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Text(valueText(for: provider, in: activeSegments))
                        .font(.system(size: valueSize))
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    private func valueText(for provider: MenuTrendProvider, in segments: [MenuTrendSegment]) -> String {
        guard let segment = segments.first(where: { $0.provider == provider }), segment.tokens > 0 else {
            return "—"
        }
        return TokenFormat.compact(segment.tokens)
    }

    private func providerColor(_ provider: MenuTrendProvider) -> Color {
        let c = provider.color
        return Color(red: c.red, green: c.green, blue: c.blue, opacity: c.opacity)
    }
}

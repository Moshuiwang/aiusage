import AIUsageMenuBarCore
import SwiftUI

/// #177：用量区——标题弹出按钮（期间菜单）+ 总量 + 按 Agent 堆叠的趋势柱状图。
struct MenuBarUsageSectionView: View {
    @ObservedObject var model: MenuBarAppModel
    @Binding var periodMenuOpen: Bool
    var onPlanValue: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme

    @State private var menuMode: String = "week"
    // #177 Opus 审查：periodMenuRows 会读盘（内存/磁盘缓存），不能放在 body 里当计算属性用——
    // 改成只在 selection 变化时算一次的缓存，菜单列表只在打开菜单时才计算。
    // 性能第二步：hoveredBar/hoverLocation 已下沉到 MenuBarTrendChartView 自己持有，
    // 本视图不再持有也不再传递这两个 Binding。
    @State private var cachedCurrentRow: PeriodMenuRow?
    @State private var cachedMenuRows: [PeriodMenuRow] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    menuMode = model.selectedPeriodID
                    cachedMenuRows = model.periodMenuRows(for: menuMode)
                    periodMenuOpen = true
                } label: {
                    HStack(spacing: 6) {
                        // #186：期间菜单顶部按钮的标题来自 cachedCurrentRow（PeriodMenuBuilder
                        // 缓存行）而不是 model.state.periodLabel——periodTitleSuffix 必须拼在
                        // 实际渲染的标题后面，否则本机时区标注只会出现在状态栏 tooltip 里，
                        // 弹层按钮上完全看不到。
                        Text((cachedCurrentRow?.title ?? model.state.periodLabel) + model.state.periodTitleSuffix)
                            .font(.system(size: 14, weight: .semibold))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 10)
                    .padding(.vertical, 5)
                }
                .buttonStyle(.hoverHighlight(Capsule()))
                .focusable(false)
                .background(
                    Capsule()
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(periodMenuOpen ? 0.95 : 0.55))
                        .overlay(Capsule().stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
                )
                .popover(isPresented: $periodMenuOpen, arrowEdge: .bottom) {
                    periodMenuPopoverContent
                }
                Text(cachedCurrentRow?.subtitle ?? model.state.dateRangeText)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                Spacer(minLength: 0)
                if let onPlanValue {
                    Button(action: onPlanValue) {
                        HStack(spacing: 4) {
                            Text("套餐价值").font(.system(size: 11, weight: .semibold))
                            Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                        }
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .foregroundStyle(selectedRowTextColor)
                        .background(selectedRowBackgroundColor, in: Capsule())
                    }
                    .buttonStyle(.hoverHighlight(Capsule()))
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                let value = model.summary.period.apiValue
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    metric("Token 用量", model.state.heroTotalText, alignment: .leading)
                        .help(model.state.tokenBreakdownText)
                    metric("API 估值", value?.total.dollars ?? "—", alignment: .trailing)
                        .help(value.map { $0.total.helpText + "\n参考价核对日期 " + $0.reviewed } ?? "暂无估值")
                }
                .padding(.vertical, 4)
                if let reason = model.usageIncompleteText {
                    Text(reason)
                        .font(.system(size: 11))
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                }
            }

            MenuBarTrendChartView(
                bars: model.state.trendBars,
                legendTotals: model.state.trendLegendTotals,
                ceilingFraction: model.state.trendCeilingFraction,
                ceilingText: model.state.trendRefCeilingText,
                midpointText: model.state.trendMidpointText
            )
            if let providers = model.summary.period.apiValue?.total.providers, !providers.isEmpty {
                Divider()
                HStack {
                    Text("订阅厂商")
                    Spacer()
                    Text("Token")
                    Text("美元").frame(width: 68, alignment: .trailing)
                }
                .font(.caption).foregroundStyle(.secondary)
                ProviderValueList(providers: providers)
            }
        }
        .padding(12)
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 0.5)
        )
        .onAppear { refreshCurrentRowCache() }
        .onChange(of: model.selectedPeriodID) { _, _ in refreshCurrentRowCache() }
        .onChange(of: model.selectedOffset) { _, _ in refreshCurrentRowCache() }
        // 跨天后同一 selection 的标题/日期会变，随 summary 更新重算。
        .onChange(of: model.state.dateRangeText) { _, _ in refreshCurrentRowCache() }
    }

    private func metric(_ title: String, _ amount: String, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            Text(amount)
                .font(.system(size: 31, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.62)
        }
        .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .trailing)
    }

    private func refreshCurrentRowCache() {
        cachedCurrentRow = model.periodMenuRows(for: model.selectedPeriodID).first { $0.isSelected }
    }

    // MARK: – Period menu popover (原生 .popover：独立窗口，点外部/Esc 自动关闭，不被兄弟视图截断)

    private var periodMenuPopoverContent: some View {
        periodMenuListContent
    }

    private var periodMenuListContent: some View {
        VStack(spacing: 4) {
            segmentedModePicker
            // 产品负责人 2026-10-06：去掉「选择其他日期…」入口，只保留分段与近几期列表。
            ForEach(cachedMenuRows) { row in
                periodMenuRow(row)
            }
        }
        .padding(8)
        .frame(width: 300)
    }

    // #177 第四轮真机反馈：改用原生 Picker(.segmented)——系统级命中与手感，不必自绘按钮再补
    // contentShape/hover。切分段只换列表（cachedMenuRows），不切当前所选期间，语义不变。
    private var segmentedModePicker: some View {
        Picker("", selection: Binding(
            get: { menuMode },
            set: { newValue in
                menuMode = newValue
                cachedMenuRows = model.periodMenuRows(for: menuMode)
            }
        )) {
            ForEach(MenuPeriodSelection.periodIDs, id: \.self) { id in
                Text(segmentLabel(id)).tag(id)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.bottom, 4)
    }

    private func segmentLabel(_ id: String) -> String {
        switch id {
        case "today": return "日"
        case "week": return "周"
        case "month": return "月"
        default: return id
        }
    }

    // #177 Opus 审查：#0A5CC2 字面量在深色/增强对比度下对比度不足，深色改用系统语义色
    // （Color.accentColor，随外观自动可读）；浅色仍保留设计稿的固定蓝。
    private var selectedRowTextColor: Color {
        colorScheme == .dark ? Color.accentColor : Color(red: 0.039, green: 0.361, blue: 0.761)
    }

    private var selectedRowBackgroundColor: Color {
        colorScheme == .dark
            ? Color.accentColor.opacity(0.24)
            : Color(red: 0.039, green: 0.518, blue: 1.0).opacity(0.12)
    }

    private var selectedRowSubtitleColor: Color {
        colorScheme == .dark ? Color.accentColor.opacity(0.85) : Color(red: 0.227, green: 0.471, blue: 0.788)
    }

    private func periodMenuRow(_ row: PeriodMenuRow) -> some View {
        Button {
            model.refresh(periodID: row.selection.periodID, offset: row.selection.offset)
            periodMenuOpen = false
        } label: {
            HStack(spacing: 8) {
                ZStack {
                    if row.isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                    }
                }
                .frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).font(.system(size: 13, weight: .medium))
                    Text(row.subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(row.isSelected ? selectedRowSubtitleColor : Color(nsColor: .secondaryLabelColor))
                }
                Spacer(minLength: 6)
                MenuBarMiniStackedBar(segments: row.segments)
                    .frame(width: 64, height: 6)
                Text(row.totalText)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .frame(width: 50, alignment: .trailing)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(row.isSelected ? selectedRowBackgroundColor : Color.clear)
            )
            .foregroundStyle(row.isSelected ? selectedRowTextColor : Color.primary)
        }
        .buttonStyle(.hoverHighlight(RoundedRectangle(cornerRadius: 10, style: .continuous)))
        .focusable(false)
    }

    private var cardBackground: some ShapeStyle {
        Color(nsColor: .windowBackgroundColor).opacity(0.55)
    }
}

/// #177：期间菜单每行的迷你堆叠条，按 Agent 分段（复用 trendLegendTotals/segments 同款配色）。
struct MenuBarMiniStackedBar: View {
    let segments: [MenuTrendSegment]

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                if segments.isEmpty {
                    Rectangle().fill(Color.primary.opacity(0.08))
                } else {
                    ForEach(segments) { segment in
                        Rectangle()
                            .fill(color(segment.provider))
                            .frame(width: geo.size.width * CGFloat(segment.fraction))
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.primary.opacity(0.08)))
    }

    private func color(_ provider: MenuTrendProvider) -> Color {
        let c = provider.color
        return Color(red: c.red, green: c.green, blue: c.blue, opacity: c.opacity)
    }
}

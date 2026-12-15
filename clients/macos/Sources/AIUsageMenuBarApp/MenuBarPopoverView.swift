import AIUsageMenuBarCore
import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @ObservedObject var model: MenuBarAppModel
    var onQuit: (() -> Void)?
    var onMore: (() -> Void)?
    @State private var periodMenuOpen = false
    @State private var showPlanValue = false
    /// 最近一次数据就绪时的整窗高度；切到无缓存周期、加载期间用它托住面板，不塌成空状态。
    @State private var settledHeight: CGFloat = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(
        model: MenuBarAppModel,
        onQuit: (() -> Void)? = nil,
        onMore: (() -> Void)? = nil
    ) {
        self.model = model
        self.onQuit = onQuit
        self.onMore = onMore
    }

    private var maxPopoverHeight: CGFloat {
        MenuBarPopoverLayout.maxPopoverHeight(screenHeight: model.popoverScreenHeight ?? NSScreen.main?.visibleFrame.height)
    }

    // 性能第二步：改用 NSHostingController.sizingOptions = [.preferredContentSize]（由
    // StatusBarController 设置）让 Popover 跟随 SwiftUI 内容的理想尺寸，不再手工测量/回报高度。
    // 外层 `.frame(maxHeight: maxPopoverHeight)` 在向 SwiftUI 询问「理想尺寸」（height 提议为
    // nil）时会先报告内容自身的自然高度——整窗比 maxPopoverHeight 矮就直接贴合，不留空白；只有
    // 超过上限才会被夹到 maxPopoverHeight，ScrollView 拿扣除标题栏后的剩余高度并允许滚动。
    // 实测过 ViewThatFits(先裸内容、超限才落回 ScrollView) 在真实内容（多 Server 卡片）逼近
    // maxContentHeight 边界时不会被外层 frame(maxHeight:) 夹住（量出 935pt，上限 875pt）——
    // 换成单一 ScrollView + frame(maxHeight:) 后同样场景稳定夹在上限内，见测试。
    // #259：上限加在整个 VStack（标题栏 + 内容）上，ScrollView 拿剩余高度；只夹滚动区时
    // 标题栏会把弹窗总高推出屏幕。
    var body: some View {
        PopoverPageLayout(activeIndex: showPlanValue ? 1 : 0) {
            homePage
                .opacity(showPlanValue ? 0 : 1)
                .allowsHitTesting(!showPlanValue)
                .accessibilityHidden(showPlanValue)
            if showPlanValue {
                PlanValueView(
                    settingsRoot: model.planSettingsRoot,
                    cached: { model.cachedPlanValue },
                    fetch: { try await model.fetchPlanValue() },
                    onBack: { showPlanValue = false }
                )
                .frame(width: MenuBarPopoverLayout.width)
                .frame(maxHeight: maxPopoverHeight)
            }
        }
    }

    private var homePage: some View {
        VStack(spacing: 0) {
            header
            if !model.hasConfig {
                setupState
            } else {
                ScrollView {
                    mainContent
                        .frame(width: MenuBarPopoverLayout.width)
                }
            }
        }
        .frame(width: MenuBarPopoverLayout.width)
        // 产品负责人 2026-10-06 真机反馈：切到无缓存周期时面板先塌成「正在读取…」、约 1 秒后
        // 数据到达再撑开，表现为上下错位。加载期间保持切换前的高度，数据到达后一次调整到位。
        .frame(minHeight: isLoadingNewPeriod ? min(settledHeight, maxPopoverHeight) : nil, alignment: .top)
        .frame(maxHeight: maxPopoverHeight)
        .background(GeometryReader { geometry in
            Color.clear
                .onAppear { recordSettledHeight(geometry.size.height) }
                .onChange(of: geometry.size.height) { _, height in recordSettledHeight(height) }
        })
    }

    private var isLoadingNewPeriod: Bool {
        model.isLoading && !model.hasLoadedUsableSummary
    }

    private func recordSettledHeight(_ height: CGFloat) {
        guard !showPlanValue, !isLoadingNewPeriod else { return }
        settledHeight = height
    }

    // MARK: – Header

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("AI Usage")
                    .font(.system(size: 15, weight: .semibold))
                Text("\(model.state.headerUpdatedText) · \(model.state.deviceCountText)")
                    .font(.system(size: 11))
                    .foregroundStyle(secondaryTextColor)
            }
            Spacer(minLength: 4)
            glassCircleButton(systemName: "arrow.clockwise", help: "立即同步", accessibilityLabel: "立即同步", isBusy: model.isLoading) {
                model.syncNow()
            }
            glassCircleButton(systemName: "ellipsis", help: "更多", accessibilityLabel: "更多") {
                onMore?()
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    private func glassCircleButton(
        systemName: String,
        help: String,
        accessibilityLabel: String,
        isBusy: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            // #205：旋转只在同步中挂载，由 TimelineView 按时间直接算角度，不走 SwiftUI 动画事务；
            // 同步结束该分支整体移除。禁止再用 .animation(repeatForever) 挂在常驻视图上——
            // 它会把同一视图上后续的属性变化（如 disabled 变暗）卷进无限重复动画，空闲时持续闪烁。
            Group {
                if isBusy {
                    TimelineView(.animation) { context in
                        let t = context.date.timeIntervalSinceReferenceDate
                        Image(systemName: systemName)
                            .rotationEffect(.degrees(t.truncatingRemainder(dividingBy: 0.9) / 0.9 * 360))
                    }
                } else {
                    Image(systemName: systemName)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .frame(width: 28, height: 28)
        }
        .buttonStyle(.hoverHighlight(Circle()))
        .focusable(false)
        // 同步中防重复点击；不用 .disabled，避免按钮变暗（#205）。
        .allowsHitTesting(!isBusy)
        .background(
            Circle()
                .fill(Color(nsColor: .controlBackgroundColor).opacity(reduceTransparency ? 1 : 0.5))
                .overlay(Circle().stroke(Color.primary.opacity(0.12), lineWidth: 1))
        )
        .help(help)
        .accessibilityLabel(accessibilityLabel)
    }

    // MARK: – Setup state

    private var setupState: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("需要配置服务地址和访问 token", systemImage: "lock.shield")
                .font(.headline)
            Text("配置文件位置")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(model.paths.configURL.path)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(3)
            Text("安装脚本可以写入这个配置；运行时不会读取 Documents。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    // MARK: – Main content

    private var mainContent: some View {
        VStack(spacing: 10) {
            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let coverage = model.state.providerUsageCoverageText {
                Label(coverage, systemImage: "info.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let accountCoverage = model.state.accountUsageCoverageText {
                Label(accountCoverage, systemImage: "person.crop.circle.badge.questionmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !model.state.quotaRings.isEmpty {
                MenuBarQuotaSectionView(rings: model.state.quotaRings)
            }

            if model.hasLoadedUsableSummary {
                MenuBarUsageSectionView(model: model, periodMenuOpen: $periodMenuOpen) {
                    periodMenuOpen = false
                    showPlanValue = true
                }
            } else {
                Text(model.isLoading ? "正在读取所选日期…" : "所选日期暂无可用数据")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            }

            if !model.state.serverCards.isEmpty {
                MenuBarServerListView(cards: model.state.serverCards, values: model.summary.period.apiValue?.devices ?? [:])
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 12)
    }

    // MARK: – Helpers

    private var secondaryTextColor: Color {
        Color(nsColor: .secondaryLabelColor)
    }
}

// Only the visible page sizes the popover. Keeping the home view mounted preserves its scroll position.
private struct PopoverPageLayout: Layout {
    var activeIndex: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[activeIndex].sizeThatFits(proposal)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[activeIndex].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

// MARK: – Server & Machine Icons

struct ServerIcon: View {
    let platform: String?
    let title: String
    let size: CGFloat

    init(platform: String?, title: String, size: CGFloat = 24) {
        self.platform = platform
        self.title = title
        self.size = size
    }

    /// #177：中性灰图标，只按平台/机型区分形状，不再用彩色区分 Server。
    var symbolName: String {
        let p = (platform ?? "").lowercased()
        let t = title.lowercased().replacingOccurrences(of: "-", with: " ")

        if t.contains("mac mini") || t.contains("macmini") {
            return "macmini"
        } else if p == "darwin" || p == "macos" || t.contains("mac") {
            return "laptopcomputer"
        } else if t.contains("aws") || t.contains("cloud") || t.contains("ec2") || t.contains("gcp") || t.contains("azure") {
            return "cloud.fill"
        } else if p.contains("win") || t.contains("win") {
            return "pc"
        } else {
            return "server.rack"
        }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.08))
            Image(systemName: symbolName)
                .font(.system(size: size * 0.54, weight: .medium))
                .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

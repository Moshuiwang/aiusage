import AIUsageMenuBarCore
import SwiftUI

/// #177：Server 卡片列表——中性配色，展开显示按订阅厂商折叠的模型明细。
/// #177 第四轮真机反馈：展开状态改成集合（允许多张同时展开），并持久化到 UserDefaults
/// （见 `ServerExpansionState`）——下次打开面板保持上次的展开状态；首次（无存量）默认全部收起。
/// #177 第四轮 Opus 审查：`ServerExpansionState` 的 API 面上没有「按当前 cards 集合清理」的
/// 入口，切换所选期间（cards 随之变化）不会影响已展开的 id，避免上一轮「切期再切回展开状态被
/// 冲掉」的 bug。
struct MenuBarServerListView: View {
    let cards: [MenuServerCard]
    let values: [String: ValueGroup]
    @StateObject private var expansion: ServerExpansionState

    init(cards: [MenuServerCard], values: [String: ValueGroup] = [:], defaults: UserDefaults = .standard) {
        self.cards = cards
        self.values = values
        _expansion = StateObject(wrappedValue: ServerExpansionState(defaults: defaults))
    }

    var body: some View {
        VStack(spacing: 8) {
            ForEach(cards) { card in
                MenuBarServerCardView(
                    card: card, value: values[card.id],
                    isExpanded: expansion.isExpanded(card.id),
                    onToggle: { expansion.toggle(card.id) }
                )
            }
        }
    }
}

private struct MenuBarServerCardView: View {
    let card: MenuServerCard
    let value: ValueGroup?
    let isExpanded: Bool
    let onToggle: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                header.padding(12).contentShape(Rectangle())
            }
            .buttonStyle(.hoverHighlight(RoundedRectangle(cornerRadius: 16, style: .continuous)))
            .focusable(false)
            if isExpanded {
                expandedContent
                    .padding(.horizontal, 12).padding(.bottom, 12)
                    .transition(.opacity.animation(.easeOut(duration: 0.15)))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 0.5)
        )
    }

    private var header: some View {
        HStack(spacing: 7) {
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                // 只让箭头旋转这一个纯视觉属性动画——不影响布局，尊重「减少动态效果」。
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isExpanded)
            ServerIcon(platform: card.platform, title: card.title, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(card.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(2)
                        .help(card.title)
                    if !card.isOnline {
                        Text("离线")
                            .font(.system(size: 10))
                            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                            .fixedSize()
                    }
                }
                Text(card.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Text(card.valueText)
                Text(value?.dollars ?? "—")
                    .frame(minWidth: 68, alignment: .trailing)
                    .help(value?.helpText ?? "暂无估值")
            }
            .font(.system(size: 13, weight: .semibold).monospacedDigit())
            .fixedSize()

        }
    }

    @ViewBuilder private var expandedContent: some View {
        if let providers = value?.providers, !providers.isEmpty {
            ProviderValueList(providers: providers).padding(.leading, 12)
        } else if card.models.isEmpty {
            Text("暂无模型明细").font(.caption).foregroundStyle(.secondary)
        } else {
            ForEach(card.models) { model in
                HStack {
                    Text(model.modelLabel)
                    Spacer()
                    Text(model.valueText)
                    Text("—").foregroundStyle(.secondary)
                }.font(.caption)
            }
        }
    }
}

struct ProviderValueList: View {
    let providers: [ValueGroup]
    @State private var expanded = Set<String>()

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(providers, id: \.name) { provider in
                let name = provider.name ?? "未知厂商"
                Button {
                    if !expanded.insert(name).inserted { expanded.remove(name) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expanded.contains(name) ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary).frame(width: 10)
                        Circle().fill(color(name)).frame(width: 7, height: 7)
                        Text(name).fontWeight(.medium)
                        Spacer(minLength: 2)
                        numbers(provider)
                    }
                    .padding(.vertical, 4).contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false)
                if expanded.contains(name) {
                    ForEach(provider.models ?? [], id: \.name) { model in
                        HStack(spacing: 6) {
                            Text(label(model.name)).lineLimit(2)
                            Spacer(minLength: 2)
                            numbers(model)
                        }
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .padding(.leading, 29).padding(.vertical, 2)
                    }
                }
            }
        }
        .font(.system(size: 12))
    }

    private func numbers(_ row: ValueGroup) -> some View {
        HStack(spacing: 6) {
            Text(TokenFormat.compact(row.tokens))
            Text(row.dollars).frame(minWidth: 68, alignment: .trailing)
        }.monospacedDigit().fixedSize().help(row.helpText)
    }

    private func color(_ name: String) -> Color {
        let provider: MenuTrendProvider = switch name {
        case "Google": .antigravity
        case "Anthropic": .claude
        case "OpenAI": .codex
        default: .unknown
        }
        let c = provider.color
        return Color(red: c.red, green: c.green, blue: c.blue, opacity: c.opacity)
    }

    private func label(_ name: String?) -> String {
        guard let name, name != "unknown" else { return "模型未知" }
        return name.replacingOccurrences(of: "claude-opus-", with: "Claude Opus ")
            .replacingOccurrences(of: "claude-sonnet-", with: "Claude Sonnet ")
            .replacingOccurrences(of: "claude-haiku-", with: "Claude Haiku ")
            .replacingOccurrences(of: "claude-", with: "Claude ")
            .replacingOccurrences(of: "gpt-", with: "GPT-")
            .replacingOccurrences(of: "gemini-", with: "Gemini ")
    }
}

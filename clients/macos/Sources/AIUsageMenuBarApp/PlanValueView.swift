import AIUsageMenuBarCore
import AppKit
import SwiftUI

struct PlanValueView: View {
    let settingsRoot: URL
    var cached: @MainActor () -> PlanValueResponse? = { nil }
    let fetch: @MainActor () async throws -> PlanValueResponse
    let onBack: () -> Void

    @State private var response: PlanValueResponse?
    @State private var settings = PlanSettings()
    @State private var loadFailed = false
    @State private var loadAttempt = 0
    @State private var period = Period.current
    @State private var historyOffset = 2
    @State private var editor: Editor?
    @FocusState private var editingField: Bool

    private enum Period: String, CaseIterable, Identifiable {
        case current = "本账期"
        case previous = "上个账期"
        case history = "历史"

        var id: Self { self }
    }

    private struct Editor {
        enum Field {
            case fee, billingDay
        }

        let row: PlanValueRow
        let field: Field
        var text: String
        var error: String?
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let response {
                let now = Date()
                let months = period == .history
                    ? response.historyMonths(settings: settings, now: now).filter { $0 >= 2 }
                    : []
                let selection = months.contains(historyOffset) ? historyOffset : months.first
                let offset: Int? = switch period {
                case .current: 0
                case .previous: 1
                case .history: selection
                }
                let rows = offset.map { response.rows(monthsAgo: $0, settings: settings, now: now) } ?? []

                if loadFailed {
                    Button("刷新失败，当前为上次数据 · 重试") { loadAttempt += 1 }
                        .font(.caption).buttonStyle(.plain).foregroundStyle(.orange)
                }
                periodPicker
                if period == .history, let selection {
                    historyPicker(months: months, selection: selection)
                }
                if rows.isEmpty {
                    status(period == .history ? "暂无更早的账期" : "暂无套餐数据")
                } else {
                    ScrollViewReader { scroll in
                        ScrollView {
                            VStack(spacing: 8) {
                                ForEach(rows) { row in card(row).id(row.id) }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                        }
                        .onChange(of: editor?.row.id) { _, id in
                            if let id { scroll.scrollTo(id, anchor: .bottom) }
                        }
                    }
                    .id(offset)
                    totals(rows)
                }
            } else if loadFailed {
                status("套餐价值加载失败") {
                    Button("重试") {
                        loadFailed = false
                        loadAttempt += 1
                    }
                }
            } else {
                status("正在读取套餐价值…")
            }
        }
        .task(id: loadAttempt) {
            settings = PlanSettings.load(root: settingsRoot)
            response = cached()
            loadFailed = false
            do {
                let value = try await fetch()
                try Task.checkCancellation()
                response = value
            } catch {
                guard !Task.isCancelled else { return }
                if PlanValueCache.denied(error) { response = nil }
                loadFailed = true
            }
        }
    }

    private var header: some View {
        ZStack {
            Text("套餐价值")
                .font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            HStack {
                Button(action: onBack) {
                    Label("返回", systemImage: "chevron.left")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.hoverHighlight(RoundedRectangle(cornerRadius: 5)))
                .accessibilityLabel("返回用量首页")
                Spacer()
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private var periodPicker: some View {
        Picker("套餐账期", selection: $period) {
            ForEach(Period.allCases) { Text($0.rawValue).tag($0) }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
        .onChange(of: period) { editor = nil }
    }

    private func historyPicker(months: [Int], selection: Int) -> some View {
        Picker("历史月份", selection: Binding(get: { selection }, set: { value in
            editor = nil
            historyOffset = value
        })) {
            ForEach(months, id: \.self) { offset in
                Text("前 \(offset) 个账期").tag(offset)
            }
        }
        .labelsHidden()
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    private func status(_ message: String, @ViewBuilder action: () -> some View = { EmptyView() }) -> some View {
        VStack(spacing: 8) {
            Text(message).foregroundStyle(.secondary)
            action()
        }
        .font(.callout)
        .frame(maxWidth: .infinity, minHeight: 104)
    }

    private func card(_ row: PlanValueRow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(row.title)
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                    .lineLimit(2)
                Spacer(minLength: 6)
                let feeLabel = Self.editsPeriodFee(row) ? "账期费用" : "月费"
                let feeText = row.fee.map { Self.currency($0) + (Self.editsPeriodFee(row) ? "" : " / 月") }
                editButton(feeText ?? "设置" + feeLabel, label: "编辑" + feeLabel) {
                    editor = Editor(row: row, field: .fee, text: row.fee.map { Self.feeInput($0) } ?? "")
                    editingField = true
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(row.usesCalendarMonth ? Self.date(row.start, format: "M月") + " · 自然月" : row.billingDay > 0 ? Self.dateRange(row.start, row.end) : "账期待设置")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 6)
                editButton(Self.renewalText(row), label: "编辑续费日期", color: Self.renewalColor(row)) {
                    editor = Editor(row: row, field: .billingDay, text: row.billingDay > 0 ? String(row.billingDay) : "")
                    editingField = true
                }
            }
            if editor?.row.id == row.id {
                editForm
            }
            Divider()
            HStack(alignment: .top, spacing: 12) {
                let estimate = Self.estimate(row)
                let estimateText = estimate.map(Self.currency)
                    ?? (row.billingDay == 0 && !row.usesCalendarMonth ? "—" : row.hasData ? "暂无价格" : "暂无用量")
                metric(row.isCurrent ? "当前用量 API 估值" : "账期用量 API 估值", estimateText, prominent: true)
                    .help(Self.estimateHelp(row))
                let usage = (row.billingDay > 0 || row.usesCalendarMonth) && row.hasData ? TokenFormat.compact(row.tokens) : "—"
                metric("已用 Token", usage, trailing: true, prominent: true)
            }
        }
        .padding(10)
        .background(.background.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
        }
    }

    private func editButton(
        _ text: String,
        label: String,
        color: Color = .accentColor,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(color)
                .fixedSize()
                .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label + "，" + text)
    }

    private var editForm: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(editor?.field == .fee
                    ? (editor.map { Self.editsPeriodFee($0.row) } == true ? "账期费用（美元）" : "月费（美元）")
                    : "每月续费日")
                    .font(.system(size: 11))
                TextField(editor?.field == .fee ? "美元" : "1–31", text: Binding(
                    get: { editor?.text ?? "" },
                    set: {
                        editor?.text = $0
                        editor?.error = nil
                    }
                ))
                .font(.system(size: 11))
                .textFieldStyle(.roundedBorder)
                .focused($editingField)
                .onSubmit(saveEdit)
                Button("取消") { editor = nil }
                Button("保存", action: saveEdit)
                    .tint(.accentColor)
            }
            .controlSize(.small)
            if let error = editor?.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private func saveEdit() {
        guard let editor else { return }
        let text = editor.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var updated = PlanSettings.load(root: settingsRoot)
        switch editor.field {
        case .fee:
            guard let fee = Double(text), fee.isFinite, fee >= 0 else {
                self.editor?.error = "请输入有效的美元金额"
                return
            }
            if Self.editsPeriodFee(editor.row) {
                updated.setPeriodFee(fee, rowID: editor.row.id)
            } else {
                updated.setFee(fee, id: editor.row.accountID, plan: editor.row.plan)
            }
        case .billingDay:
            guard let day = Int(text), (1...31).contains(day) else {
                self.editor?.error = "请输入 1 到 31 之间的日期"
                return
            }
            updated.setDay(day, id: editor.row.accountID)
        }
        do {
            try updated.save(root: settingsRoot)
            settings = updated
            self.editor = nil
        } catch {
            self.editor?.error = "保存失败，请重试"
        }
    }

    private func totals(_ rows: [PlanValueRow]) -> some View {
        let rows = rows.filter { $0.billingDay > 0 || $0.usesCalendarMonth }
        let fees = rows.compactMap(\.fee)
        let estimates = rows.compactMap(Self.estimate)
        let fee = fees.isEmpty ? nil : fees.reduce(0, +)
        let estimate = estimates.isEmpty ? nil : estimates.reduce(0, +)
        let usage = rows.filter(\.hasData).map(\.tokens)

        return VStack(spacing: 0) {
            Divider()
            HStack(alignment: .top, spacing: 10) {
                metric(fees.count < rows.count ? "已知费用" : rows.contains(where: Self.editsPeriodFee) ? "费用合计" : "月费合计",
                       fee.map(Self.currency) ?? "—")
                    .help(fees.count < rows.count ? "仅合计已设置的费用" : "所选账期的费用合计")
                metric("估值合计", estimate.map(Self.currency) ?? "—")
                    .help("仅合计已匹配套餐且有价格的用量")
                metric("Token 合计", usage.isEmpty ? "—" : TokenFormat.compact(usage.reduce(0, +)), trailing: true)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
    }

    private func metric(_ label: String, _ value: String, trailing: Bool = false, prominent: Bool = false) -> some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: prominent ? 18 : 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
        .accessibilityElement(children: .combine)
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private static func date(_ date: Date, format: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    private static func dateRange(_ start: Date, _ end: Date) -> String {
        let last = calendar.date(byAdding: .day, value: -1, to: end) ?? end
        return date(start, format: "M/d") + "–" + date(last, format: "M/d")
    }

    private static func renewalText(_ row: PlanValueRow) -> String {
        guard row.billingDay > 0 else { return "设置续费日" }
        guard row.isCurrent else { return "每月 \(row.billingDay) 日续费" }
        return date(row.end, format: "M月d日") + "续费 · " + (row.daysLeft <= 0 ? "今天" : "剩 \(row.daysLeft) 天")
    }

    private static func renewalColor(_ row: PlanValueRow) -> Color {
        guard row.isCurrent, row.billingDay > 0 else { return .accentColor }
        if row.daysLeft <= 1 { return .red }
        if row.daysLeft <= 3 { return .orange }
        return .accentColor
    }

    private static func estimate(_ row: PlanValueRow) -> Double? {
        guard row.billingDay > 0 || row.usesCalendarMonth, row.hasData, row.tokens == 0 || row.priced > 0 else { return nil }
        return Double(row.nano) / 1_000_000_000
    }

    private static func estimateHelp(_ row: PlanValueRow) -> String {
        var lines = ["按所选账期已采集并匹配到套餐的用量估算。"]
        if !row.hasFullCoverage { lines.append("部分时段缺少套餐记录。") }
        if row.priced < row.tokens { lines.append("未计价 " + TokenFormat.compact(row.tokens - row.priced) + " Token。") }
        return lines.joined(separator: "\n")
    }

    private static func editsPeriodFee(_ row: PlanValueRow) -> Bool {
        row.isShortPeriod || !row.isCurrent
    }

    private static func currency(_ amount: Double) -> String {
        let format = FloatingPointFormatStyle<Double>.Currency(code: "USD", locale: Locale(identifier: "en_US"))
        if amount > 0 && amount < 0.01 { return "<$0.01" }
        return amount.formatted(format.precision(.fractionLength(0...2)))
    }

    private static func feeInput(_ amount: Double) -> String {
        amount.formatted(.number.grouping(.never).precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US")))
    }
}

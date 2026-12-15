import Foundation

public struct PlanSettings: Codable, Sendable {
    private var days: [String: Int]
    private var fees: [String: [String: Double]]
    private var periodFees: [String: Double]?

    public init() {
        days = [:]
        fees = [:]
    }

    public static func load(root: URL) -> Self {
        let file = root.appendingPathComponent("plan-value.json")
        guard let data = try? Data(contentsOf: file),
              let settings = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return settings
    }

    public func save(root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: root.appendingPathComponent("plan-value.json"), options: .atomic)
    }

    public mutating func setDay(_ day: Int, id: String) {
        guard (1...31).contains(day) else { return }
        days[id] = day
    }

    public mutating func setFee(_ fee: Double, id: String, plan: String) {
        guard fee.isFinite, fee >= 0 else { return }
        fees[id, default: [:]][plan] = fee
    }

    public mutating func setPeriodFee(_ fee: Double, rowID: String) {
        guard fee.isFinite, fee >= 0 else { return }
        if periodFees == nil { periodFees = [:] }
        periodFees?[rowID] = fee
    }

    fileprivate func day(for account: PlanValueResponse.Account) -> Int {
        if let day = days[account.id], (1...31).contains(day) { return day }
        switch (account.provider, account.plan) {
        case ("claude", "max_20x"), ("claude", "max_5x"): return 2
        case ("codex", "plus"), ("codex", "prolite"), ("codex", "pro"): return 11
        case ("codex", "team"), ("codex", "business"): return 8
        default: return 0
        }
    }

    fileprivate func fee(for account: PlanValueResponse.Account) -> Double? {
        if let fee = fees[account.id]?[account.plan], fee.isFinite, fee >= 0 { return fee }
        switch (account.provider, account.plan) {
        case ("claude", "max_20x"), ("codex", "pro"): return 200
        case ("claude", "max_5x"), ("codex", "prolite"): return 100
        case ("codex", "plus"): return 20
        case ("codex", "team"), ("codex", "business"): return 25
        default: return nil
        }
    }

    fileprivate func periodFee(rowID: String) -> Double? {
        periodFees?[rowID]
    }
}

public struct PlanValueRow: Identifiable, Sendable {
    public let id: String
    public let accountID: String
    public let provider: String
    public let plan: String
    public let title: String
    public let fee: Double?
    public let nano: Int
    public let tokens: Int
    public let priced: Int
    public let start: Date
    public let end: Date
    public let billingDay: Int
    public let usesCalendarMonth: Bool
    public let daysLeft: Int
    public let isCurrent: Bool
    public let hasData: Bool
    public let hasFullCoverage: Bool
    public let isShortPeriod: Bool
}

public struct PlanValueResponse: Codable, Sendable {
    public struct Day: Codable, Sendable {
        public let day: String
        public let nano: Int
        public let tokens: Int
        public let priced: Int
    }

    public struct Account: Codable, Sendable {
        public let id: String
        public let provider: String
        public let plan: String
        public let firstDay: String
        public let lastDay: String
        public let firstSeenAt: String?
        public let lastSeenAt: String?
        public let days: [Day]

        fileprivate var isAntigravity: Bool { provider == "google" && plan == "antigravity" }

        fileprivate var title: String {
            switch (provider, plan) {
            case ("claude", "max_20x"): return "Claude Ultra"
            case ("claude", "max_5x"): return "Claude Max 5x"
            case ("codex", "pro"): return "ChatGPT Pro"
            case ("codex", "prolite"): return "ChatGPT Pro Lite"
            case ("codex", "team"), ("codex", "business"): return "ChatGPT Business"
            case ("google", "antigravity"): return "Antigravity"
            case ("codex", _): return "ChatGPT " + MenuBarViewModel.planDisplayName(plan)
            case ("claude", _): return "Claude " + MenuBarViewModel.planDisplayName(plan)
            default: return MenuBarViewModel.planDisplayName(plan)
            }
        }
    }

    public let accounts: [Account]

    public func rows(monthsAgo: Int, settings: PlanSettings, now: Date) -> [PlanValueRow] {
        guard monthsAgo >= 0 else { return [] }
        return preparedAccounts(now: now, settings: settings).flatMap { prepared in
            // The ending plan in an upgrade can share the same renewal window as its replacement.
            // Include that ending portion on the first history page.
            let offsets = monthsAgo == 1 && !prepared.isLatest ? [0, 1] : [monthsAgo]
            return offsets.compactMap { offset in
                prepared.row(offset: offset, settings: settings)
            }
        }.sorted { ($0.provider, $0.accountID, -$0.start.timeIntervalSince1970, $0.plan) <
                   ($1.provider, $1.accountID, -$1.start.timeIntervalSince1970, $1.plan) }
        .filter { monthsAgo != 0 || $0.isCurrent }
    }

    public func historyMonths(settings: PlanSettings, now: Date) -> [Int] {
        let offsets = preparedAccounts(now: now, settings: settings).flatMap { prepared in
            let context = prepared.context
            return prepared.days.keys.compactMap { day -> Int? in
                let periodDay = prepared.periodDay(for: day)
                guard let currentAnchor = context.anchor(for: context.today, billingDay: prepared.billingDay),
                      let dayAnchor = context.anchor(for: periodDay, billingDay: prepared.billingDay),
                      let offset = context.calendar.dateComponents([.month], from: dayAnchor, to: currentAnchor).month,
                      offset >= 0 else { return nil }
                return prepared.isLatest ? offset : max(1, offset)
            }
        }
        return Set(offsets).sorted()
    }

    private func preparedAccounts(now: Date, settings: PlanSettings) -> [PreparedAccount] {
        let utc = BillingCalendar(now: now)
        let beijing = BillingCalendar(now: now, dateOffset: 8 * 3600)
        let dated = accounts.compactMap { account -> ObservedAccount? in
            let context = account.isAntigravity ? beijing : utc
            guard let first = context.date(account.firstDay), let last = context.date(account.lastDay),
                  first <= last, first <= context.today else { return nil }
            return ObservedAccount(account: account, first: first, last: min(last, context.today), context: context)
        }
        return Dictionary(grouping: dated, by: { [$0.account.provider, $0.account.id] }).values.flatMap { group in
            let ordered = group.sorted { lhs, rhs in
                (lhs.account.lastSeenAt ?? lhs.account.lastDay,
                 lhs.account.firstSeenAt ?? lhs.account.firstDay, lhs.account.plan) <
                (rhs.account.lastSeenAt ?? rhs.account.lastDay,
                 rhs.account.firstSeenAt ?? rhs.account.firstDay, rhs.account.plan)
            }
            return ordered.enumerated().map { index, observation in
                let context = observation.context
                let graceDay = context.calendar.date(byAdding: .day, value: 1, to: observation.last) ?? observation.last
                let days = observation.account.days.reduce(into: [Date: Day]()) { result, day in
                    guard let date = context.date(day.day), date >= observation.first,
                          date <= min(graceDay, context.today), day.nano >= 0, day.tokens >= 0,
                          (0...day.tokens).contains(day.priced) else { return }
                    result[date] = day
                }
                return PreparedAccount(
                    observed: observation, days: days, billingDay: settings.day(for: observation.account),
                    previous: index > 0 ? ordered[index - 1] : nil,
                    following: index + 1 < ordered.count ? ordered[index + 1] : nil
                )
            }
        }
    }
}

private struct ObservedAccount {
    let account: PlanValueResponse.Account
    let first: Date
    let last: Date
    let context: BillingCalendar
}

private struct PreparedAccount {
    let observed: ObservedAccount
    let days: [Date: PlanValueResponse.Day]
    let billingDay: Int
    let previous: ObservedAccount?
    let following: ObservedAccount?
    var context: BillingCalendar { observed.context }
    var isLatest: Bool { following == nil }
    var usesCalendarMonth: Bool {
        billingDay == 0 && observed.account.isAntigravity
    }

    func periodDay(for day: Date) -> Date {
        // A renewal-day upgrade can leave a few confirmed hours on the ending
        // plan. Keep those hours in its ending bill instead of adding another bill.
        guard billingDay != 0, day == observed.last, following?.first == day,
              observed.first < day,
              let month = context.anchor(for: day, billingDay: billingDay),
              context.boundary(in: month, billingDay: billingDay) == day else { return day }
        return context.calendar.date(byAdding: .day, value: -1, to: day) ?? day
    }

    func row(offset: Int, settings: PlanSettings) -> PlanValueRow? {
        guard let anchor = context.anchor(for: context.today, billingDay: billingDay),
              let startMonth = context.calendar.date(byAdding: .month, value: -offset, to: anchor),
              let endMonth = context.calendar.date(byAdding: .month, value: 1, to: startMonth),
              let nominalStart = context.boundary(in: startMonth, billingDay: billingDay),
              let nominalEnd = context.boundary(in: endMonth, billingDay: billingDay),
              let observedEnd = context.calendar.date(
                byAdding: .day, value: 1, to: max(observed.last, days.keys.max() ?? observed.last)
              ) else { return nil }

        let isCurrent = isLatest && offset == 0
        let hasUpgrade = previous != nil
        let start = hasUpgrade ? max(nominalStart, observed.first) : nominalStart
        let renewalDay = periodDay(for: observed.last) < observed.last ? observed.last : nil
        if renewalDay == nominalStart { return nil }
        let end = if isLatest { nominalEnd }
                  else if renewalDay == nominalEnd { observedEnd }
                  else { min(nominalEnd, observedEnd) }
        guard start < end, observed.first < end, isCurrent || observedEnd > start else { return nil }
        if isCurrent, !observed.account.isAntigravity, observedEnd <= start,
           let age = context.calendar.dateComponents([.day], from: observed.last, to: context.today).day,
           age > 7 { return nil }

        let account = observed.account
        let usedDays = days.filter { $0.key >= start && $0.key < end }
        let totals = usedDays.values.reduce((nano: 0, tokens: 0, priced: 0)) { sum, day in
            (sum.nano + day.nano, sum.tokens + day.tokens, sum.priced + day.priced)
        }
        let id = [account.provider, account.id, account.plan,
                  context.formatter.string(from: start), context.formatter.string(from: end)].joined(separator: "/")
        let isShortPeriod = start != nominalStart || end < nominalEnd
        let coverageEnd = isCurrent ? context.today : min(nominalEnd, end)
        let firstSeen = account.firstSeenAt.flatMap(context.timestamp)
        let coversStart = firstSeen.map { $0 <= start } ?? (observed.first < start)
        let hasFullCoverage = (billingDay != 0 || usesCalendarMonth) && coversStart && observed.last >= coverageEnd
        let fee = settings.periodFee(rowID: id) ?? (isShortPeriod ? nil : settings.fee(for: account))
        return PlanValueRow(
            id: id, accountID: account.id, provider: account.provider, plan: account.plan, title: account.title,
            fee: fee,
            nano: totals.nano, tokens: totals.tokens, priced: totals.priced, start: start, end: end,
            billingDay: billingDay, usesCalendarMonth: usesCalendarMonth,
            daysLeft: isCurrent && !usesCalendarMonth
                ? (context.calendar.dateComponents([.day], from: context.today, to: end).day ?? 0) : 0,
            isCurrent: isCurrent, hasData: !usedDays.isEmpty,
            hasFullCoverage: hasFullCoverage,
            isShortPeriod: isShortPeriod
        )
    }
}

private struct BillingCalendar {
    let calendar: Calendar
    let formatter: DateFormatter
    let today: Date
    private let dateOffset: TimeInterval

    init(now: Date, dateOffset: TimeInterval = 0) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        self.calendar = calendar
        self.dateOffset = dateOffset
        // Keep dates at UTC midnight as date labels even for Beijing billing.
        self.today = calendar.startOfDay(for: now.addingTimeInterval(dateOffset))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        self.formatter = formatter
    }

    func date(_ day: String) -> Date? {
        guard let date = formatter.date(from: day), formatter.string(from: date) == day else { return nil }
        return date
    }

    func timestamp(_ value: String) -> Date? {
        let absolute = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value)) ??
            (try? Date.ISO8601FormatStyle().parse(value))
        return absolute?.addingTimeInterval(dateOffset)
    }

    // Use the first of the month as the arithmetic anchor so a short February
    // never changes the desired day for the next month.
    func anchor(for date: Date, billingDay: Int) -> Date? {
        guard let month = calendar.dateInterval(of: .month, for: date)?.start,
              let boundary = boundary(in: month, billingDay: billingDay) else { return nil }
        if date >= boundary { return month }
        return calendar.date(byAdding: .month, value: -1, to: month)
    }

    func boundary(in month: Date, billingDay: Int) -> Date? {
        guard let days = calendar.range(of: .day, in: .month, for: month) else { return nil }
        return calendar.date(byAdding: .day, value: min(max(1, billingDay), days.count) - 1, to: month)
    }
}

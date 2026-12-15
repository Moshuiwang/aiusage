import Foundation

/// #176：期间菜单里的一行（日/周/月的一个历史期）。
public struct PeriodMenuRow: Equatable, Sendable, Identifiable {
    public var id: String { selection.cacheKey }

    public let selection: MenuPeriodSelection
    public let title: String
    public let subtitle: String
    /// 缓存命中 = 该期 totalTokens 的紧凑文本；未命中 = "—"。
    public let totalText: String
    /// 按 Agent 汇总的迷你堆叠条分段；未命中时为空。
    public let segments: [MenuTrendSegment]
    public let isSelected: Bool

    public init(
        selection: MenuPeriodSelection,
        title: String,
        subtitle: String,
        totalText: String,
        segments: [MenuTrendSegment],
        isSelected: Bool
    ) {
        self.selection = selection
        self.title = title
        self.subtitle = subtitle
        self.totalText = totalText
        self.segments = segments
        self.isSelected = isSelected
    }
}

/// #176：期间菜单只读已有缓存，展开菜单本身不发任何网络请求。
public enum PeriodMenuBuilder {
    public static func rows(
        periodID: String,
        now: Date,
        timezone: String?,
        localTodayTimezone: String? = nil,
        selectedOffset: Int = 0,
        cached: (MenuPeriodSelection) -> MobileSummary?
    ) -> [PeriodMenuRow] {
        let count = periodID == "today" ? 7 : 6
        return (0..<count).map { index in
            let offset = -index
            let selection = MenuPeriodSelection(periodID: periodID, offset: offset)
            let rowTimezone = selection.isCurrentToday ? (localTodayTimezone ?? timezone) : timezone
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = rowTimezone.flatMap(TimeZone.init(identifier:)) ?? TimeZone(identifier: "Asia/Shanghai")!
            let today = calendar.startOfDay(for: now)
            let bounds = periodBounds(periodID: periodID, offset: offset, today: today, calendar: calendar)
            let title = titleText(periodID: periodID, offset: offset, bounds: bounds, calendar: calendar)
            let subtitle = subtitleText(periodID: periodID, offset: offset, bounds: bounds, calendar: calendar)
            let expectedStartDate = dayString(bounds.start, calendar: calendar)

            let cachedSummary = cached(selection)
            let valid = cachedSummary.flatMap { summary in
                isCacheValid(summary, periodID: periodID, expectedStartDate: expectedStartDate) ? summary : nil
            }

            return PeriodMenuRow(
                selection: selection,
                title: title,
                subtitle: subtitle,
                totalText: valid.map { TokenFormat.compact($0.period.totalTokens) } ?? "—",
                segments: valid.map { MenuBarViewModel.aggregatedSegments($0.trend.points) } ?? [],
                isSelected: offset == selectedOffset
            )
        }
    }

    public static func isClosedSnapshot(_ cached: CachedMenuSummary, selection: MenuPeriodSelection, now: Date) -> Bool {
        let summary = cached.summary
        guard selection.offset < 0, summary.usageIncompleteReason == nil,
              matches(summary, selection: selection, now: now) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = summary.timezone.flatMap(TimeZone.init(identifier:)) ?? TimeZone(identifier: "Asia/Shanghai")!
        let bounds = periodBounds(periodID: selection.periodID, offset: selection.offset,
                                  today: calendar.startOfDay(for: now), calendar: calendar)
        let reportedEnd = selection.periodID == "today" ? summary.period.date ?? summary.period.endDate : summary.period.endDate
        return reportedEnd == dayString(bounds.end, calendar: calendar)
            && calendar.startOfDay(for: cached.fetchedAt) > bounds.end
    }

    public static func matches(_ summary: MobileSummary, selection: MenuPeriodSelection, now: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = summary.timezone.flatMap(TimeZone.init(identifier:)) ?? TimeZone(identifier: "Asia/Shanghai")!
        let bounds = periodBounds(periodID: selection.periodID, offset: selection.offset, today: calendar.startOfDay(for: now), calendar: calendar)
        return isCacheValid(summary, periodID: selection.periodID, expectedStartDate: dayString(bounds.start, calendar: calendar))
    }

    /// 把一个日期换算成当前粒度的 offset（`SummaryCache` 按缓存的 start_date 反推所选期间时使用）。
    /// 换算结果不做范围裁剪——调用方经 `MenuPeriodSelection(periodID:offset:)` 构造时会按既有规则自动裁剪
    /// （today: -6...0，week/month: ...0），与期间菜单近几期的 offset 限制保持同一套规则。
    public static func offset(forDate date: Date, periodID: String, now: Date, timezone: String?) -> Int {
        let tz = timezone.flatMap(TimeZone.init(identifier:)) ?? TimeZone(identifier: "Asia/Shanghai")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: date)
        let raw: Int
        switch periodID {
        case "week":
            let thisMonday = mondayOf(today, calendar: calendar)
            let pickedMonday = mondayOf(day, calendar: calendar)
            let days = calendar.dateComponents([.day], from: pickedMonday, to: thisMonday).day ?? 0
            raw = -(days / 7)
        case "month":
            let thisComps = calendar.dateComponents([.year, .month], from: today)
            let dayComps = calendar.dateComponents([.year, .month], from: day)
            let months = ((thisComps.year ?? 0) - (dayComps.year ?? 0)) * 12
                + ((thisComps.month ?? 0) - (dayComps.month ?? 0))
            raw = -months
        default: // "today"
            let days = calendar.dateComponents([.day], from: day, to: today).day ?? 0
            raw = -days
        }
        // 未来日期（无论粒度）一律裁到 0（即「今天/本周/本月」），不能算出正的未来 offset。
        return min(0, raw)
    }

    private static func mondayOf(_ day: Date, calendar: Calendar) -> Date {
        let weekday = calendar.component(.weekday, from: day) // 1=周日...7=周六
        let daysSinceMonday = (weekday + 5) % 7
        return calendar.date(byAdding: .day, value: -daysSinceMonday, to: day) ?? day
    }

    private struct Bounds {
        let start: Date
        let end: Date
    }

    /// 与 cloudflare/native-worker/src/read-model/shared.ts `periodBounds` 的 offset 分支保持一致：
    /// 周从周一开始；offset==0 时 end 是「现在」而不是周日/月末，历史 offset 的 end 才是完整周期末尾。
    private static func periodBounds(periodID: String, offset: Int, today: Date, calendar: Calendar) -> Bounds {
        switch periodID {
        case "week":
            let weekday = calendar.component(.weekday, from: today) // 1=周日...7=周六
            let daysSinceMonday = (weekday + 5) % 7
            let monday = calendar.date(byAdding: .day, value: -daysSinceMonday, to: today) ?? today
            let start = calendar.date(byAdding: .day, value: offset * 7, to: monday) ?? monday
            let end = offset == 0 ? today : (calendar.date(byAdding: .day, value: 6, to: start) ?? start)
            return Bounds(start: start, end: end)
        case "month":
            let comps = calendar.dateComponents([.year, .month], from: today)
            let firstOfMonth = calendar.date(from: comps) ?? today
            let start = calendar.date(byAdding: .month, value: offset, to: firstOfMonth) ?? firstOfMonth
            let end: Date
            if offset == 0 {
                end = today
            } else {
                let nextMonth = calendar.date(byAdding: .month, value: 1, to: start) ?? start
                end = calendar.date(byAdding: .day, value: -1, to: nextMonth) ?? start
            }
            return Bounds(start: start, end: end)
        default: // "today"
            let day = calendar.date(byAdding: .day, value: offset, to: today) ?? today
            return Bounds(start: day, end: day)
        }
    }

    private static func titleText(periodID: String, offset: Int, bounds: Bounds, calendar: Calendar) -> String {
        switch periodID {
        case "week":
            switch offset {
            case 0: return "本周"
            case -1: return "上周"
            default: return rangeShortText(bounds.start, bounds.end, calendar: calendar)
            }
        case "month":
            switch offset {
            case 0: return "本月"
            case -1: return "上月"
            default: return monthText(bounds.start, calendar: calendar)
            }
        default: // "today"
            switch offset {
            case 0: return "今天"
            case -1: return "昨天"
            case -2: return "前天"
            default: return dateText(bounds.start, calendar: calendar)
            }
        }
    }

    /// #177 第三轮真机反馈：副标题不能和标题重复同一段文本。
    /// - today：offset 0/-1/-2（标题是「今天/昨天/前天」，不含日期）→ 副标题给「日期 + 星期」；
    ///   offset <= -3（标题本身已经是日期）→ 副标题只给星期，不重复日期数字。
    /// - week：offset 0/-1（标题是「本周/上周」）→ 副标题保持日期范围；
    ///   offset <= -2（标题本身已经是日期范围）→ 副标题改成「第N周」，不重复同一段范围文本。
    /// - month：标题（本月/上月/年月）与副标题（日期范围）格式本身不同，不存在重复，维持原样。
    private static func subtitleText(periodID: String, offset: Int, bounds: Bounds, calendar: Calendar) -> String {
        switch periodID {
        case "today":
            if offset >= -2 {
                return "\(dateText(bounds.start, calendar: calendar)) \(weekdayText(bounds.start, calendar: calendar))"
            }
            return weekdayText(bounds.start, calendar: calendar)
        case "week":
            if offset >= -1 {
                return rangeShortText(bounds.start, bounds.end, calendar: calendar)
            }
            return weekOfYearText(bounds.start, calendar: calendar)
        default: // "month"
            return rangeShortText(bounds.start, bounds.end, calendar: calendar)
        }
    }

    private static func dateText(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.month, .day], from: date)
        return "\(c.month ?? 0)月\(c.day ?? 0)日"
    }

    private static let weekdayNames = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

    private static func weekdayText(_ date: Date, calendar: Calendar) -> String {
        let weekday = calendar.component(.weekday, from: date) // 1=周日...7=周六
        return weekdayNames[(weekday - 1 + weekdayNames.count) % weekdayNames.count]
    }

    /// 「第N周」按周一起始、ISO 风格（当年第一个包含≥4天的周为第1周）计数,与
    /// `periodBounds` 里「周一起始」的口径一致,不受 Calendar 默认 `firstWeekday` 设置影响。
    private static func weekOfYearText(_ date: Date, calendar: Calendar) -> String {
        var isoCalendar = calendar
        isoCalendar.firstWeekday = 2
        isoCalendar.minimumDaysInFirstWeek = 4
        let week = isoCalendar.component(.weekOfYear, from: date)
        return "第\(week)周"
    }

    private static func monthText(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month], from: date)
        return "\(c.year ?? 0)年\(c.month ?? 0)月"
    }

    private static func rangeShortText(_ start: Date, _ end: Date, calendar: Calendar) -> String {
        let sc = calendar.dateComponents([.year, .month, .day], from: start)
        let ec = calendar.dateComponents([.year, .month, .day], from: end)
        if sc.year == ec.year, sc.month == ec.month {
            return "\(sc.month ?? 0)月\(sc.day ?? 0)日–\(ec.day ?? 0)日"
        }
        if sc.year == ec.year {
            return "\(sc.month ?? 0)月\(sc.day ?? 0)日–\(ec.month ?? 0)月\(ec.day ?? 0)日"
        }
        return "\(sc.year ?? 0)年\(sc.month ?? 0)月\(sc.day ?? 0)日–\(ec.year ?? 0)年\(ec.month ?? 0)月\(ec.day ?? 0)日"
    }

    private static func dayString(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// 缓存有效性按「实际起始日期」校验，不按 offset 字面：跨天后同一个 offset 的日历含义会漂移，
    /// 昨天存的 "today:-1" 到了今天可能已经不再指向期望的日期，必须判未命中而不是显示过期数字。
    private static func isCacheValid(_ summary: MobileSummary, periodID: String, expectedStartDate: String) -> Bool {
        guard summary.period.id == periodID else { return false }
        let actualStartDate = periodID == "today"
            ? (summary.period.date ?? summary.period.startDate)
            : summary.period.startDate
        return actualStartDate == expectedStartDate
    }
}

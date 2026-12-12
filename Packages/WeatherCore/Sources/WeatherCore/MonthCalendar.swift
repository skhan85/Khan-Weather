import Foundation

/// A month on one page: each day's forecast high and low, while the 14-day forecast reaches it,
/// beside its usual high and low (`ClimateNormals`), so a warm or cold spell stands out at a
/// glance. Days the forecast doesn't reach show the usual high and low only.
public struct MonthCalendar: Equatable, Sendable {
    public struct Day: Equatable, Sendable, Identifiable {
        public var date: Date
        public var dayOfMonth: Int
        /// The day's row from the daily list, when the forecast reaches it.
        public var forecast: DailyForecast?
        /// 1991–2020 normal high and low, °C.
        public var normalHigh: Double?
        public var normalLow: Double?
        public var isToday: Bool
        public var isPast: Bool
        public var id: Date { date }

        public init(date: Date, dayOfMonth: Int, forecast: DailyForecast?, normalHigh: Double?, normalLow: Double?,
                    isToday: Bool, isPast: Bool) {
            self.date = date
            self.dayOfMonth = dayOfMonth
            self.forecast = forecast
            self.normalHigh = normalHigh
            self.normalLow = normalLow
            self.isToday = isToday
            self.isPast = isPast
        }

        /// +1 warmer than usual, -1 colder, 0 about usual; nil without both a forecast and a normal.
        public var trend: Int? {
            guard let f = forecast, let n = normalHigh else { return nil }
            return NormalComparison.trend(high: f.high, normalHigh: n)
        }
    }

    /// "December 2026"
    public var title: String
    /// Empty cells before the 1st, in weeks that start on Sunday.
    public var leadingBlanks: Int
    public var days: [Day]

    public init(title: String, leadingBlanks: Int, days: [Day]) {
        self.title = title
        self.leadingBlanks = leadingBlanks
        self.days = days
    }

    /// One line over the grid: "4 forecast days warmer than usual and 2 colder." Nil when no day
    /// has both a forecast and a normal.
    public var summary: String? {
        Self.summary(trends: days.compactMap(\.trend))
    }

    static func summary(trends: [Int]) -> String? {
        guard !trends.isEmpty else { return nil }
        let warm = trends.filter { $0 > 0 }.count
        let cold = trends.filter { $0 < 0 }.count
        func days(_ n: Int) -> String { n == 1 ? "1 forecast day" : "\(n) forecast days" }
        switch (warm, cold) {
        case (0, 0): return "Every forecast day this month looks about usual."
        case (_, 0): return "\(days(warm)) warmer than usual, none colder."
        case (0, _): return "\(days(cold)) colder than usual, none warmer."
        default: return "\(days(warm)) warmer than usual and \(cold) colder."
        }
    }
}

public extension Forecast {
    /// The month `monthOffset` months after today's (0 is this month), with the daily list's rows
    /// (the same numbers as the 14-day list) and the usual high and low for every day.
    func monthCalendar(normals: ClimateNormals?, monthOffset: Int = 0, at date: Date = Date()) -> MonthCalendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: date)
        guard let thisMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: today)),
              let first = calendar.date(byAdding: .month, value: monthOffset, to: thisMonth),
              let range = calendar.range(of: .day, in: .month, for: first) else {
            return MonthCalendar(title: "", leadingBlanks: 0, days: [])
        }
        let rows = displayDaily(at: date)
        let usable = normals.flatMap { $0.covers(location) ? $0 : nil }
        var days: [MonthCalendar.Day] = []
        for offset in 0..<range.count {
            guard let day = calendar.date(byAdding: .day, value: offset, to: first) else { continue }
            let normal = usable?.normal(for: day, timeZone: timeZone)
            days.append(MonthCalendar.Day(
                date: day, dayOfMonth: offset + 1,
                forecast: rows.first { calendar.isDate($0.date, inSameDayAs: day) },
                normalHigh: normal?.high, normalLow: normal?.low,
                isToday: calendar.isDate(day, inSameDayAs: today), isPast: day < today))
        }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = timeZone
        fmt.dateFormat = "MMMM yyyy"
        return MonthCalendar(title: fmt.string(from: first),
                             leadingBlanks: calendar.component(.weekday, from: first) - 1,
                             days: days)
    }
}

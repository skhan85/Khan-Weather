import Foundation

/// Winter heads-ups for where you are: freezing rain or drizzle in the next day, and snow due
/// overnight. The Kotlin twin is `WinterHeadsUp.kt`; the wording is checked by parity-cases.json
/// (`winterHeadsUp`). Both apps post them under the "Freezing rain and snow tonight" switch.
public enum WinterHeadsUp {
    /// Freezing rain or drizzle somewhere in the next `hours`.
    public struct Ice: Equatable, Sendable {
        /// Start of the first icy hour and end of the last one.
        public let start: Date
        public let end: Date
        /// Only freezing drizzle, no freezing rain.
        public let drizzleOnly: Bool
        /// Coldest temperature in the icy hours, °C.
        public let coldest: Double
        /// Highest chance of precipitation in the icy hours.
        public let chance: Double
        /// When to post it: nil means now. Found overnight for later in the morning, it waits until 7 AM.
        public let fireAt: Date?
    }

    /// Snow tonight, from the evening to 8 AM.
    public struct SnowTonight: Equatable, Sendable {
        /// Total snow in the night's hours, cm.
        public let centimetres: Double
        /// Start of the first and end of the last hour with snow.
        public let start: Date
        public let end: Date
        /// Day the night starts on ("2026-12-14"), so it's sent once a night.
        public let dayKey: String
        /// When to post it: nil means now. Found before 6 PM, it waits until 6 PM.
        public let fireAt: Date?
    }

    /// Below this much snow overnight there's nothing to clear.
    public static let snowTonightMinimum = 2.0
    /// An icy hour needs at least this chance (freezing rain the models name) ...
    static let namedIceChance = 40.0
    /// ... or this chance for rain falling at or below 0 °C.
    static let rainBelowZeroChance = 50.0

    /// Whether an hour has freezing rain or drizzle: the forecast names it, or rain (not snow) is
    /// due with the temperature at or below 0 °C and at least half the models agree it's freezing.
    static func isIcy(_ h: HourlyForecast) -> Bool {
        let pop = h.precipitationProbability ?? 0
        if h.condition == .freezingRain || h.condition == .freezingDrizzle { return pop >= namedIceChance }
        let rain = h.rain ?? 0
        guard rain >= 0.2, pop >= rainBelowZeroChance, h.temperature <= 0,
              PrecipitationSlot.kind(rain: rain, snowfall: h.snowfall ?? 0) == .rain else { return false }
        if let n = h.modelCount, n >= 3, let cold = h.modelsFreezing {
            return Double(cold) >= (Double(n) * 0.5).rounded(.up)
        }
        return true
    }

    /// Freezing rain or drizzle in the next `hours` (an hour already under way counts).
    public static func ice(_ forecast: Forecast, now: Date = Date(), hours: Int = 18) -> Ice? {
        let window = forecast.hourly.filter {
            $0.time > now.addingTimeInterval(-3600) && $0.time <= now.addingTimeInterval(Double(hours) * 3600)
        }
        let icy = window.filter(isIcy)
        guard let first = icy.first, let last = icy.last else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = forecast.timeZone
        let hour = calendar.component(.hour, from: now)
        var fireAt: Date?
        // Late at night, ice that's still hours off waits for 7 AM rather than waking anyone.
        if hour >= 23 || hour < 6, first.time.timeIntervalSince(now) >= 3 * 3600 {
            let seven = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: now)!
            let at = seven > now ? seven : calendar.date(byAdding: .day, value: 1, to: seven)!
            if at < first.time { fireAt = at }
        }
        return Ice(start: max(first.time, now), end: last.time.addingTimeInterval(3600),
                   drizzleOnly: icy.allSatisfy { $0.condition == .freezingDrizzle },
                   coldest: icy.map(\.temperature).min() ?? 0,
                   chance: icy.compactMap(\.precipitationProbability).max() ?? 0,
                   fireAt: fireAt)
    }

    /// Snow tonight (6 PM, or now if later, to 8 AM) of at least `snowTonightMinimum` cm, in hours
    /// with at least a 40% chance. Nothing after 10 PM: by then it's no longer a heads-up.
    public static func snowTonight(_ forecast: Forecast, now: Date = Date()) -> SnowTonight? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = forecast.timeZone
        let hour = calendar.component(.hour, from: now)
        guard hour <= 22, let six = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: now),
              let eight = calendar.date(byAdding: .day, value: 1,
                                        to: calendar.date(bySettingHour: 8, minute: 0, second: 0, of: now)!) else { return nil }
        let from = max(six, now.addingTimeInterval(-3600))
        let snowy = forecast.hourly.filter {
            $0.time >= from && $0.time < eight && ($0.snowfall ?? 0) > 0 && ($0.precipitationProbability ?? 0) >= 40
        }
        let total = snowy.reduce(0) { $0 + ($1.snowfall ?? 0) }
        guard total >= snowTonightMinimum, let first = snowy.first, let last = snowy.last else { return nil }
        return SnowTonight(centimetres: total, start: max(first.time, now), end: last.time.addingTimeInterval(3600),
                           dayKey: AccuracyLog.dayString(now, timeZone: forecast.timeZone),
                           fireAt: now < six ? six : nil)
    }

    // MARK: Wording

    /// "6 cm" or "2.4 in": a night's total, whole centimetres or tenths of an inch.
    public static func snowTotal(_ cm: Double, unit: PrecipitationUnit = UnitSettings.current.precipitation) -> String {
        unit == .inches ? String(format: "%.1f in", cm / 2.54) : "\(Int(cm.rounded())) cm"
    }

    public static func iceTitle(_ ice: Ice) -> String {
        let what = ice.drizzleOnly ? "Freezing drizzle" : "Freezing rain"
        return ice.chance >= 70 ? "\(what) likely" : "\(what) possible"
    }

    /// `start` and `end` are clock times as the app shows them ("3 AM"), `coldest` a temperature ("-2°").
    public static func iceBody(start: String, end: String, coldest: String, startsNow: Bool) -> String {
        let when = startsNow ? "Now until about \(end)" : "From about \(start) to \(end)"
        return "\(when), with the temperature at \(coldest). Roads, sidewalks and steps can turn to ice."
    }

    public static func snowTitle(_ snow: SnowTonight, unit: PrecipitationUnit = UnitSettings.current.precipitation) -> String {
        "About \(snowTotal(snow.centimetres, unit: unit)) of snow tonight"
    }

    /// `start` and `end` are clock times as the app shows them.
    public static func snowBody(start: String, end: String) -> String {
        "Snow from about \(start) to \(end). Leave time to clear the driveway in the morning."
    }
}

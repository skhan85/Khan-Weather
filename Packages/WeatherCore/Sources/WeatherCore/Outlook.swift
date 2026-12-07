import Foundation

/// One plain sentence about what's coming, shown on the Now card, e.g.
/// "Warming to a high of 15° by 1 pm." or "Cooling to 1° by 11 pm."
public enum Outlook {
    /// Hours the warm-up or cool-down is followed for, so a 4 am "warming" sentence reaches
    /// the afternoon high instead of stopping a few hours in.
    static let trendHours = 18
    /// Hours looked at for rain, a change of sky, or "steady".
    static let nearHours = 6

    /// Whole degrees in the user's unit, exactly as the screen shows them.
    private static func shown(_ celsius: Double) -> Int {
        Int(UnitSettings.current.temperature.convert(celsius).rounded())
    }

    private static func isCloudOnly(_ c: WeatherCondition) -> Bool {
        [.mainlyClear, .partlyCloudy, .mostlyCloudy, .overcast].contains(c)
    }

    /// The end of a warm-up (`rising`) or cool-down starting now: the warmest (coldest) hour
    /// before the temperature turns back by 2° or more. Uses the hours exactly as the hourly
    /// curve shows them.
    static func turningPoint(now: Int, later: [HourlyForecast], rising: Bool,
                             limit: Int = trendHours) -> HourlyForecast? {
        var best: HourlyForecast?
        var bestShown = now
        for hour in later.prefix(limit) {
            let t = shown(hour.temperature)
            if rising ? t > bestShown : t < bestShown {
                best = hour
                bestShown = t
            } else if rising ? t <= bestShown - 2 : t >= bestShown + 2 {
                break
            }
        }
        return best
    }

    /// Built from the same numbers as the Now card, the hourly curve and today's high/low,
    /// so they never disagree. `hourText` formats an hour like "1 pm" in the place's time zone.
    public static func text(_ forecast: Forecast, at date: Date = Date(),
                            hourText: (Date) -> String) -> String? {
        if let nowcast = forecast.nowcast(at: date) { return nowcast.text }
        let later = Array(forecast.hoursStartingNow(from: date, count: max(trendHours + 1, 24)).dropFirst())
        let near = Array(later.prefix(nearHours))
        guard near.count >= 3, let last = near.last else { return nil }
        let now = forecast.current
        // Rain or snow coming up is the most useful thing to say.
        if let wet = near.first(where: { ($0.precipitationProbability ?? 0) >= 50 }) {
            return "\(wet.precipitationKind.noun.capitalized) likely around \(hourText(wet.time))."
        }
        let nowShown = shown(now.temperature)
        // Evening and night: tonight's low matters more than tomorrow afternoon's high.
        if let night = overnightLow(forecast, at: date, nowShown: nowShown, hourText: hourText) {
            return night
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = forecast.timeZone
        let peak = turningPoint(now: nowShown, later: later, rising: true)
        // A cool-down is followed to the end of tonight, so it reaches the Now card's low
        // ("Cooling to 1° by 12 am" under "L: -1°" read as a mistake, 2026-12-07).
        let tonightCount = later.filter { $0.time <= tonightEnd(date, calendar) }.count
        let trough = turningPoint(now: nowShown, later: later, rising: false, limit: max(trendHours, tonightCount))
        let warmDelta = peak.map { shown($0.temperature) - nowShown } ?? 0
        let coolDelta = trough.map { nowShown - shown($0.temperature) } ?? 0
        if max(warmDelta, coolDelta) >= 2, let target = warmDelta >= coolDelta ? peak : trough {
            let warming = warmDelta >= coolDelta
            // Name it the high (low) only when it's the same number as today's high (tonight's
            // low) on the Now card, and it falls today (tonight).
            let day = forecast.displayDay(at: date)
            let dayValue = warming ? day?.high : day?.low
            let isToday = warming ? calendar.isDate(target.time, inSameDayAs: date)
                                  : target.time <= tonightEnd(date, calendar)
            let label = (dayValue.map(shown) == shown(target.temperature) && isToday)
                ? (warming ? "a high of " : "a low of ") : ""
            return "\(warming ? "Warming" : "Cooling") to \(label)\(WeatherFormat.temperature(target.temperature)) by \(hourText(target.time))."
        }
        if last.condition != now.condition && !(isCloudOnly(last.condition) && isCloudOnly(now.condition)) {
            return "\(last.condition.description) by \(hourText(last.time))."
        }
        // Steady: quote the temperature the coming hours mostly show.
        let counts = Dictionary(grouping: near, by: { shown($0.temperature) }).mapValues(\.count)
        let typical = counts.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key ?? nowShown
        let typicalHour = near.first(where: { shown($0.temperature) == typical }) ?? last
        return "Steady around \(WeatherFormat.temperature(typicalHour.temperature)) for the next few hours."
    }

    /// Hours the headline looks ahead for rain, snow and wind.
    static let headlineHours = 12
    /// Gusts at least this strong (km/h) are worth the headline.
    static let windyGustKmh: Double = 50
    /// A change from yesterday at this time this big (°C) is worth the headline.
    static let bigChangeC: Double = 5

    /// The one sentence on the Now card: the most notable thing happening or coming, in this
    /// order: rain or snow starting or stopping (radar, with minutes), rain or snow likely in the
    /// next 12 hours (from when to when), strong gusts, a big change from yesterday, and
    /// otherwise the temperature outlook (`text`). Saad asked for "something happening" rather
    /// than a plain cooling line (2026-12-07).
    public static func headline(_ forecast: Forecast, at date: Date = Date(),
                                hourText: (Date) -> String) -> String? {
        if let nowcast = forecast.nowcast(at: date) { return nowcast.text }
        let next = Array(forecast.hoursStartingNow(from: date, count: headlineHours + 1).dropFirst())
        if let wet = wetSpell(next, hourText: hourText) { return wet }
        if let wind = gusts(now: forecast.current, next: next, hourText: hourText) { return wind }
        if let change = forecast.changeSinceYesterday(at: date), abs(change) >= bigChangeC {
            return YesterdayComparison.text(change) + "."
        }
        return text(forecast, at: date, hourText: hourText)
    }

    /// "Rain likely from 2 pm to 6 pm." / "Snow likely from 9 pm.": the first hour at 50% or more,
    /// to the end of the run of hours at 40% or more.
    static func wetSpell(_ next: [HourlyForecast], hourText: (Date) -> String) -> String? {
        guard let first = next.firstIndex(where: { ($0.precipitationProbability ?? 0) >= 50 }) else { return nil }
        var end = first
        while end + 1 < next.count, (next[end + 1].precipitationProbability ?? 0) >= 40 { end += 1 }
        let noun = next[first].precipitationKind.noun
        let kind = noun.prefix(1).uppercased() + noun.dropFirst()
        let start = hourText(next[first].time)
        if end == next.count - 1 { return "\(kind) likely from \(start)." }
        return "\(kind) likely from \(start) to \(hourText(next[end].time.addingTimeInterval(3600)))."
    }

    /// "Windy now, gusts up to 60 km/h." / "Gusts up to 65 km/h around 3 pm."
    static func gusts(now: CurrentConditions, next: [HourlyForecast], hourText: (Date) -> String) -> String? {
        let ahead = next.compactMap { h in h.windGusts.map { (gust: $0, time: h.time) } }
        let strongest = ahead.max { $0.gust < $1.gust }
        let nowGust = now.windGusts ?? 0
        let peak = max(nowGust, strongest?.gust ?? 0)
        guard peak >= windyGustKmh else { return nil }
        if nowGust >= windyGustKmh || (strongest.map { $0.time == next.first?.time } ?? false) {
            return "Windy now, gusts up to \(WeatherFormat.wind(peak))."
        }
        guard let strongest else { return nil }
        return "Gusts up to \(WeatherFormat.wind(strongest.gust)) around \(hourText(strongest.time))."
    }

    /// From 4 pm until 4 am, while it's still getting colder: "Cooling to a low of 3° by 6 am.",
    /// with the same low as the Now card's high/low chip, by the hour the hourly curve first reaches its coldest number.
    static let eveningStartHour = 16
    static let nightEndHour = 4

    private static func overnightLow(_ forecast: Forecast, at date: Date, nowShown: Int,
                                      hourText: (Date) -> String) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = forecast.timeZone
        let hour = calendar.component(.hour, from: date)
        guard hour >= eveningStartHour || hour < nightEndHour,
              forecast.tonightLow(from: date) != nil,
              let low = forecast.displayDay(at: date)?.low else { return nil }
        let end = tonightEnd(date, calendar)
        let tonight = forecast.hoursStartingNow(from: date, count: 24).filter { $0.time > date && $0.time <= end }
        // The first hour that reaches the coldest number the curve shows: "by" that hour.
        // Always quote the curve's own temperature at that hour (and only label it "a low of "
        // when it matches the Now card's low chip), so the sentence never disagrees with the strip.
        guard let coldestShown = tonight.map({ shown($0.temperature) }).min(),
              coldestShown < nowShown,
              let coldest = tonight.first(where: { shown($0.temperature) == coldestShown }) else { return nil }
        let label = shown(low) == coldestShown ? "a low of " : ""
        return "Cooling to \(label)\(WeatherFormat.temperature(coldest.temperature)) by \(hourText(coldest.time))."
    }

    /// 9 am tomorrow (or today, before 6 am): the end of "tonight", matching `tonightLow`.
    private static func tonightEnd(_ date: Date, _ calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: date)
        let hours = calendar.component(.hour, from: date) < 6 ? 9 : 33
        return calendar.date(byAdding: .hour, value: hours, to: start) ?? date
    }

    /// On a day with rain or snow ahead, returns the longest contiguous dry stretch (>= 2 hr)
    /// in the next 14 hours, e.g. "Driest window: 2 pm – 6 pm."
    public static func dryWindow(_ forecast: Forecast, at date: Date = Date(),
                                 hourText: (Date) -> String) -> String? {
        let upcoming = Array(forecast.hoursStartingNow(from: date, count: 14))
        guard upcoming.count >= 4,
              upcoming.prefix(12).contains(where: { ($0.precipitationProbability ?? 0) >= 40 }) else { return nil }
        var bestStart = -1, bestLen = 0, curStart = -1, curLen = 0
        for (i, h) in upcoming.enumerated() {
            let dry = (h.precipitationProbability ?? 0) < 25 && !h.condition.isPrecipitation
            if dry {
                if curStart == -1 { curStart = i }
                curLen += 1
                if curLen > bestLen { bestLen = curLen; bestStart = curStart }
            } else {
                curStart = -1; curLen = 0
            }
        }
        guard bestLen >= 2, bestStart >= 0 else { return nil }
        let start = upcoming[bestStart].time
        let end = upcoming[bestStart + bestLen - 1].time.addingTimeInterval(3600)
        return "Driest window: \(hourText(start)) – \(hourText(end))."
    }
}

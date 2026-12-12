import Foundation

// MARK: - The page that opens when a detail tile is tapped
//
// Same as Android core `DetailPages.kt`. Each tile under the Now card (Feels like, Wind, Pressure,
// Humidity, UV index, Visibility, Daylight, Rain and snow today) opens a page with the next 24 hours
// on a chart, a few facts and the scale the number is judged on. The scales live here so both apps
// call the same number the same thing (parity-cases.json "detailScale").

public enum DetailKind: String, CaseIterable, Sendable {
    case feelsLike, wind, pressure, humidity, uv, visibility, daylight, precipitation
}

/// One row of a tile's scale, such as "Moderate, 3–5".
public struct ScaleBand: Equatable, Sendable {
    public let label: String
    /// Lower bound, inclusive. nil for the open bottom row.
    public let from: Double?
    /// Upper bound, exclusive. nil for the open top row.
    public let to: Double?
    /// 0 fine, 1 mild, 2 take care, 3 serious, 4 extreme. The apps pick the colour from it.
    public let tone: Int

    public init(_ label: String, from: Double?, to: Double?, tone: Int) {
        self.label = label; self.from = from; self.to = to; self.tone = tone
    }

    public func contains(_ value: Double) -> Bool {
        (from.map { value >= $0 } ?? true) && (to.map { value < $0 } ?? true)
    }
}

public enum DetailScale {
    /// The rows of a tile's scale, lowest value first. Daylight has none.
    /// Units: °C (feels like, dew point), km/h, hPa, UV index, km, mm an hour.
    public static func bands(_ kind: DetailKind) -> [ScaleBand] {
        switch kind {
        case .uv:
            // WHO UV index bands.
            return [ScaleBand("Low", from: nil, to: 3, tone: 0),
                    ScaleBand("Moderate", from: 3, to: 6, tone: 1),
                    ScaleBand("High", from: 6, to: 8, tone: 2),
                    ScaleBand("Very high", from: 8, to: 11, tone: 3),
                    ScaleBand("Extreme", from: 11, to: nil, tone: 4)]
        case .wind:
            // Beaufort, grouped: 0–1, 2–3, 4–5, 6–7, 8–9, 10+.
            return [ScaleBand("Calm", from: nil, to: 6, tone: 0),
                    ScaleBand("Light", from: 6, to: 20, tone: 0),
                    ScaleBand("Moderate", from: 20, to: 39, tone: 1),
                    ScaleBand("Strong", from: 39, to: 62, tone: 2),
                    ScaleBand("Gale", from: 62, to: 89, tone: 3),
                    ScaleBand("Storm", from: 89, to: nil, tone: 4)]
        case .feelsLike:
            // Environment Canada: frostbite in under 30 minutes from -28; humidex discomfort past 35.
            return [ScaleBand("Extreme cold", from: nil, to: -28, tone: 4),
                    ScaleBand("Very cold", from: -28, to: -10, tone: 3),
                    ScaleBand("Cold", from: -10, to: 5, tone: 1),
                    ScaleBand("Comfortable", from: 5, to: 25, tone: 0),
                    ScaleBand("Hot", from: 25, to: 35, tone: 2),
                    ScaleBand("Dangerous heat", from: 35, to: nil, tone: 3)]
        case .humidity:
            // By dew point, the same cut-offs as the tile's note (DetailNotes.humidity).
            return [ScaleBand("Very dry", from: nil, to: -5, tone: 1),
                    ScaleBand("Comfortable", from: -5, to: 10, tone: 0),
                    ScaleBand("A little humid", from: 10, to: 16, tone: 1),
                    ScaleBand("Muggy", from: 16, to: 21, tone: 2),
                    ScaleBand("Oppressive", from: 21, to: nil, tone: 3)]
        case .pressure:
            return [ScaleBand("Very low", from: nil, to: 980, tone: 3),
                    ScaleBand("Low", from: 980, to: 1000, tone: 2),
                    ScaleBand("Normal", from: 1000, to: 1020, tone: 0),
                    ScaleBand("High", from: 1020, to: 1035, tone: 0),
                    ScaleBand("Very high", from: 1035, to: nil, tone: 1)]
        case .visibility:
            // The same cut-offs as the tile's note (DetailNotes.visibility).
            return [ScaleBand("Fog", from: nil, to: 1, tone: 3),
                    ScaleBand("Hazy or misty", from: 1, to: 5, tone: 2),
                    ScaleBand("A little haze", from: 5, to: 10, tone: 1),
                    ScaleBand("Clear", from: 10, to: nil, tone: 0)]
        case .precipitation:
            // Rain rate an hour (American Meteorological Society).
            return [ScaleBand("Light", from: nil, to: 2.5, tone: 0),
                    ScaleBand("Moderate", from: 2.5, to: 7.6, tone: 1),
                    ScaleBand("Heavy", from: 7.6, to: 50, tone: 2),
                    ScaleBand("Violent", from: 50, to: nil, tone: 3)]
        case .daylight:
            return []
        }
    }

    /// Index of the row a value falls in.
    public static func index(_ kind: DetailKind, value: Double) -> Int? {
        bands(kind).firstIndex { $0.contains(value) }
    }

    /// The heading over the scale.
    public static func title(_ kind: DetailKind) -> String? {
        switch kind {
        case .humidity: return "How it feels, by dew point"
        case .precipitation: return "Rain an hour"
        case .daylight: return nil
        default: return "Scale"
        }
    }

    /// A value in the user's units, for chart labels and scale rows.
    public static func valueText(_ kind: DetailKind, _ value: Double) -> String {
        switch kind {
        case .feelsLike: return WeatherFormat.temperature(value)
        case .humidity: return WeatherFormat.percent(value)
        case .wind: return WeatherFormat.wind(value)
        case .pressure: return WeatherFormat.pressure(value) ?? ""
        case .uv: return "\(Int(value.rounded()))"
        case .visibility: return WeatherFormat.distance(value) ?? ""
        case .precipitation: return WeatherFormat.rainAmount(value)
        case .daylight: return ""
        }
    }

    /// "0–2", "Under 6 km/h", "6 to 20 km/h", "89 km/h and up".
    public static func rangeText(_ kind: DetailKind, _ band: ScaleBand) -> String {
        if kind == .uv {
            let lo = Int(band.from ?? 0)
            guard let to = band.to else { return "\(lo)+" }
            return "\(lo)–\(Int(to) - 1)"
        }
        // Humidity's scale is in dew point, a temperature.
        let format: (Double) -> String = kind == .humidity ? { WeatherFormat.temperature($0) } : { valueText(kind, $0) }
        switch (band.from, band.to) {
        case (nil, let to?): return "Under \(format(to))"
        case (let from?, nil): return "\(format(from)) and up"
        case (let from?, let to?): return "\(dropSharedUnit(format(from), format(to))) to \(format(to))"
        default: return ""
        }
    }

    /// "6 km/h" before "20 km/h" reads as "6".
    static func dropSharedUnit(_ a: String, _ b: String) -> String {
        guard let space = a.lastIndex(of: " "), let other = b.lastIndex(of: " "),
              a[a.index(after: space)...] == b[b.index(after: other)...] else { return a }
        return String(a[..<space])
    }
}

/// The chart on a detail page.
public struct DetailChart: Equatable, Sendable {
    public let title: String
    public let times: [Date]
    public let values: [Double]
    /// A second, fainter line (wind gusts), the same length as `values`.
    public let secondary: [Double]?
    public let secondaryLabel: String?
    public let nowIndex: Int
    /// Bars instead of a line (rain an hour).
    public let bars: Bool
}

public struct DetailFact: Equatable, Sendable {
    public let label: String
    public let value: String
    public init(_ label: String, _ value: String) { self.label = label; self.value = value }
}

public struct DetailPage: Equatable, Sendable {
    public let kind: DetailKind
    public let chart: DetailChart?
    public let facts: [DetailFact]
    public let scale: [ScaleBand]
    /// The row that holds now's value, highlighted.
    public let currentBand: Int?
    /// One line under the scale on what it means.
    public let footnote: String?

    /// The current row's label, shown under the big number ("Low", "Muggy").
    public var level: String? { currentBand.map { scale[$0].label } }
}

public extension Forecast {
    /// Hourly values from `back` hours ago to `ahead` hours on, with their times and the index of now.
    func timedSeries(_ value: (HourlyForecast) -> Double?, back: Int = 0, ahead: Int = 24,
                     at date: Date = Date()) -> (times: [Date], values: [Double], nowIndex: Int)? {
        var byTime: [Date: HourlyForecast] = [:]
        for h in (recentHours ?? []) { byTime[h.time] = h }
        for h in hourly { byTime[h.time] = h }
        guard let now = hour(at: date) else { return nil }
        let start = now.time.addingTimeInterval(Double(-back) * 3600)
        let end = now.time.addingTimeInterval(Double(ahead) * 3600)
        var times: [Date] = [], values: [Double] = []
        var nowIndex = 0
        for h in byTime.values.filter({ $0.time >= start && $0.time < end }).sorted(by: { $0.time < $1.time }) {
            guard let v = value(h) else { continue }
            if h.time <= now.time { nowIndex = values.count }
            times.append(h.time); values.append(v)
        }
        return values.count >= 3 ? (times, values, nowIndex) : nil
    }

    /// Everything on a tile's page but the tile's own number and note, which the page repeats as is.
    /// `hourText` gives "3 PM", `timeText` gives "4:42 PM", both in the place's time zone.
    func detailPage(_ kind: DetailKind, at date: Date = Date(),
                    hourText: (Date) -> String, timeText: (Date) -> String) -> DetailPage {
        let now = current
        let hour = hour(at: date)
        let day = day(at: date)
        let shown = hoursStartingNow(from: date, count: 24)
        let bands = DetailScale.bands(kind)
        var facts: [DetailFact] = []
        var chart: DetailChart?
        var nowValue: Double?
        var footnote: String?

        func next24(_ value: (HourlyForecast) -> Double?) -> DetailChart? {
            let pairs = shown.compactMap { h in value(h).map { (h.time, $0) } }
            guard pairs.count >= 3 else { return nil }
            return DetailChart(title: "Next 24 hours", times: pairs.map(\.0), values: pairs.map(\.1),
                               secondary: nil, secondaryLabel: nil, nowIndex: 0, bars: false)
        }
        /// "−8° at 6 AM" for the lowest or highest of the next 24 hours.
        func extreme(_ value: (HourlyForecast) -> Double?, highest: Bool) -> (Double, Date)? {
            let pairs = shown.compactMap { h in value(h).map { ($0, h.time) } }
            return highest ? pairs.max { $0.0 < $1.0 } : pairs.min { $0.0 < $1.0 }
        }
        func whenText(_ pair: (Double, Date)?) -> String? {
            pair.map { "\(DetailScale.valueText(kind, $0.0)) at \(hourText($0.1))" }
        }

        switch kind {
        case .feelsLike:
            nowValue = now.feelsLike
            chart = next24 { $0.feelsLike ?? $0.temperature }
            facts.append(DetailFact("Actual temperature", WeatherFormat.temperature(now.temperature)))
            switch now.feelsLikeKind {
            case .windChill where now.feelsLike < now.temperature - 0.5:
                facts.append(DetailFact("Why", "Wind makes it feel colder"))
            case .humidex where now.feelsLike > now.temperature + 0.5:
                facts.append(DetailFact("Why", "Humidity makes it feel warmer"))
            default: break
            }
            if let lo = whenText(extreme({ $0.feelsLike ?? $0.temperature }, highest: false)) { facts.append(DetailFact("Coldest", lo)) }
            if let hi = whenText(extreme({ $0.feelsLike ?? $0.temperature }, highest: true)) { facts.append(DetailFact("Warmest", hi)) }
            footnote = "Below \(WeatherFormat.temperature(-28)), skin can freeze in under 30 minutes."

        case .wind:
            nowValue = now.windSpeed ?? hour?.windSpeed
            let rows = shown.filter { $0.windSpeed != nil }
            if rows.count >= 3 {
                let gusts = rows.map { $0.windGusts ?? $0.windSpeed! }
                chart = DetailChart(title: "Next 24 hours", times: rows.map(\.time), values: rows.map { $0.windSpeed! },
                                    secondary: rows.contains { $0.windGusts != nil } ? gusts : nil,
                                    secondaryLabel: "Gusts", nowIndex: 0, bars: false)
            }
            if let dir = WeatherFormat.compass(now.windDirection ?? hour?.windDirection) {
                facts.append(DetailFact("Coming from", dir))
            }
            if let g = now.windGusts ?? hour?.windGusts { facts.append(DetailFact("Gusts now", WeatherFormat.wind(g))) }
            if let top = whenText(extreme({ $0.windGusts ?? $0.windSpeed }, highest: true)) { facts.append(DetailFact("Strongest gust", top)) }
            footnote = "Gusts over \(WeatherFormat.wind(60)) can bring down branches."

        case .pressure:
            nowValue = now.pressure ?? hour?.pressure
            if let s = timedSeries({ $0.pressure }, back: 12, ahead: 12, at: date) {
                chart = DetailChart(title: "Last 12 and next 12 hours", times: s.times, values: s.values,
                                    secondary: nil, secondaryLabel: nil, nowIndex: s.nowIndex, bars: false)
            }
            if let change = pressureChange(at: date) {
                facts.append(DetailFact("Last 3 hours", PressureTrend.label(change: change)))
                facts.append(DetailFact("What it means", PressureTrend.from(change: change).advice))
            }
            footnote = "Falling pressure often brings cloud and rain. Rising pressure brings clearer skies."

        case .humidity:
            nowValue = hour?.dewPoint
            chart = next24 { $0.humidity }
            if let dew = hour?.dewPoint { facts.append(DetailFact("Dew point", WeatherFormat.temperature(dew))) }
            if let lo = whenText(extreme({ $0.humidity }, highest: false)) { facts.append(DetailFact("Driest", lo)) }
            if let hi = whenText(extreme({ $0.humidity }, highest: true)) { facts.append(DetailFact("Most humid", hi)) }
            footnote = "The dew point shows how sticky the air feels better than humidity does."

        case .uv:
            nowValue = hour?.uvIndex
            chart = next24 { $0.uvIndex }
            if let peak = WeatherFormat.uvLevel(day?.uvIndexMax) { facts.append(DetailFact("Today's peak", peak)) }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let today = upcomingHours(from: date, count: 24).filter { calendar.isDate($0.time, inSameDayAs: date) }
            facts.append(DetailFact("Sun protection", DetailNotes.uv(hours: today, hourText: hourText)
                .replacingOccurrences(of: "Use sun protection ", with: "Needed ")))
            footnote = "From 3 up, wear sunscreen, a hat and sunglasses when outside."

        case .visibility:
            nowValue = hour?.visibility.map { $0 / 1000 }
            chart = next24 { $0.visibility.map { $0 / 1000 } }
            if let lo = whenText(extreme({ $0.visibility.map { $0 / 1000 } }, highest: false)) { facts.append(DetailFact("Lowest", lo)) }
            footnote = "Under \(WeatherFormat.distance(1) ?? "1 km"), drive slowly with low beams."

        case .precipitation:
            let rows = shown.filter { $0.precipitation != nil }
            if rows.count >= 3 {
                chart = DetailChart(title: "Next 24 hours", times: rows.map(\.time), values: rows.map { $0.precipitation! },
                                    secondary: nil, secondaryLabel: nil, nowIndex: 0, bars: true)
            }
            if let p = rows.first?.precipitation, p >= 0.1 { nowValue = p }
            if let day {
                facts.append(DetailFact("Today", WeatherFormat.precipitationTotals(rainMm: day.rainSum, snowCm: day.snowfallSum) ?? "None"))
                if let chance = day.precipitationProbability { facts.append(DetailFact("Chance today", WeatherFormat.percent(chance))) }
            }
            if let w = precipitationTotals(days: 7, at: date) {
                facts.append(DetailFact("Next 7 days", WeatherFormat.precipitationTotals(rainMm: w.rainMm, snowCm: w.snowCm) ?? "None"))
            }
            if let wettest = extreme({ $0.precipitation }, highest: true), wettest.0 >= 0.1, let text = whenText(wettest) {
                facts.append(DetailFact("Wettest hour", text))
            }
            footnote = "Snow shows as the water it melts to on the chart."

        case .daylight:
            if let rise = day?.sunrise, let set = day?.sunset {
                facts.append(DetailFact("Sunrise", timeText(rise)))
                facts.append(DetailFact("Sunset", timeText(set)))
                facts.append(DetailFact("Sun highest", timeText(rise.addingTimeInterval(set.timeIntervalSince(rise) / 2))))
                let mins = Int(set.timeIntervalSince(rise) / 60)
                facts.append(DetailFact("Daylight", "\(mins / 60) hr \(mins % 60) min"))
                let days = displayDaily(at: date)
                if let i = days.firstIndex(where: { $0.date == day?.date }), i + 1 < days.count,
                   let r2 = days[i + 1].sunrise, let s2 = days[i + 1].sunset {
                    let diff = Int((s2.timeIntervalSince(r2) - set.timeIntervalSince(rise)) / 60)
                    facts.append(DetailFact("Tomorrow", diff == 0 ? "About the same"
                        : "\(abs(diff)) min \(diff > 0 ? "longer" : "shorter")"))
                }
            }
        }

        let currentBand = nowValue.flatMap { DetailScale.index(kind, value: $0) }
        return DetailPage(kind: kind, chart: chart, facts: facts, scale: bands, currentBand: currentBand,
                          footnote: footnote)
    }
}

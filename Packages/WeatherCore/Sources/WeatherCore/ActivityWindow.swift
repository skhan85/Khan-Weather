import Foundation

/// Outdoor activity presets scored against the hourly forecast to find the best window.
public enum ActivityKind: String, CaseIterable, Sendable, Equatable {
    case runBike
    case walk
    case patio

    public var label: String {
        switch self {
        case .runBike: return "Run / Bike"
        case .walk: return "Walk"
        case .patio: return "Patio"
        }
    }
}

public enum ActivityRating: String, Sendable, Equatable {
    case great
    case fair
    case poor

    public var label: String {
        switch self {
        case .great: return "Great"
        case .fair: return "Fair"
        case .poor: return "Poor"
        }
    }
}

public struct ActivityWindow: Equatable, Sendable, Identifiable {
    public var kind: ActivityKind
    public var start: Date
    /// Exclusive end of the window (typically start + 2 h, or 1 h if only one hour is available).
    public var end: Date
    public var score: Int
    public var rating: ActivityRating
    /// Primary limiting factor when not ideal, or a short positive summary.
    public var note: String

    public var id: String { "\(kind.rawValue)-\(Int(start.timeIntervalSince1970))" }

    public init(kind: ActivityKind, start: Date, end: Date, score: Int, rating: ActivityRating, note: String) {
        self.kind = kind
        self.start = start
        self.end = end
        self.score = score
        self.rating = rating
        self.note = note
    }
}

public enum ActivityWindows {
    /// Finds the best 2-hour daytime (06:00–22:00 local) window in the next 24 hours for each activity.
    public static func best(
        forecast: Forecast,
        airQuality: AirQuality? = nil,
        at date: Date = Date()
    ) -> [ActivityWindow] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = forecast.timeZone
        let upcoming = forecast.hoursStartingNow(from: date, count: 24)
        let daytime = upcoming.filter {
            let h = calendar.component(.hour, from: $0.time)
            return h >= 6 && h < 22
        }
        let candidates = daytime.isEmpty ? upcoming : daytime
        guard !candidates.isEmpty else { return [] }

        return ActivityKind.allCases.compactMap { kind in
            bestWindow(for: kind, hours: candidates, airQuality: airQuality, calendar: calendar, now: date)
        }
    }

    /// Scores a single forecast hour (0–100) for `kind` and returns the dominant reason if penalized.
    public static func scoreHour(
        _ h: HourlyForecast,
        kind: ActivityKind,
        airQuality: AirQuality? = nil,
        isToday: Bool = true
    ) -> (score: Int, reason: String?) {
        var score = 100
        var topPenalty = 0
        var topReason: String?

        func penalize(_ amount: Int, _ reason: String) {
            score -= amount
            if amount > topPenalty {
                topPenalty = amount
                topReason = reason
            }
        }

        let pop = h.precipitationProbability ?? 0
        let precip = h.precipitation ?? 0
        if h.condition.isPrecipitation || precip >= 0.5 || pop >= 60 {
            let label = h.precipitationKind == .snow ? "Snow" : "Rain"
            penalize(55, label)
        } else if pop >= 30 {
            penalize(20, "Chance of rain")
        }

        let gust = h.windGusts ?? h.windSpeed ?? 0
        switch kind {
        case .runBike, .patio:
            if gust >= 45 { penalize(35, "Windy") }
            else if gust >= 30 { penalize(15, "Breezy") }
        case .walk:
            if gust >= 50 { penalize(30, "Windy") }
            else if gust >= 35 { penalize(10, "Breezy") }
        }

        let temp = h.feelsLike ?? h.temperature
        switch kind {
        case .runBike:
            if temp < 0 { penalize(30, "Freezing") }
            else if temp > 30 { penalize(30, "Very hot") }
            else if temp < 8 { penalize(12, "Chilly") }
            else if temp > 24 { penalize(12, "Warm") }
        case .walk:
            if temp < -10 { penalize(30, "Very cold") }
            else if temp > 32 { penalize(30, "Very hot") }
            else if temp < 5 { penalize(10, "Chilly") }
            else if temp > 26 { penalize(10, "Warm") }
        case .patio:
            if temp < 0 { penalize(65, "Freezing") }
            else if temp < 5 { penalize(60, "Too cold") }
            else if temp < 10 { penalize(40, "Too cool") }
            else if temp > 33 { penalize(40, "Too hot") }
            else if temp < 15 { penalize(15, "Cool") }
            else if temp > 28 { penalize(15, "Hot") }
        }

        if (h.uvIndex ?? 0) >= 8 {
            penalize(10, "High UV")
        }

        if isToday, let aq = airQuality {
            let aqi = aq.usAQI ?? 0
            let aqhi = aq.aqhi ?? 0
            if aqi >= 150 || aqhi >= 7 {
                penalize(45, "Poor air")
            } else if aqi >= 100 || aqhi >= 4 {
                penalize(20, "Moderate air")
            }
        }

        let clamped = max(0, min(100, score))
        return (clamped, topReason)
    }

    private static func bestWindow(
        for kind: ActivityKind,
        hours: [HourlyForecast],
        airQuality: AirQuality?,
        calendar: Calendar,
        now: Date
    ) -> ActivityWindow? {
        guard !hours.isEmpty else { return nil }
        let scored = hours.map { h -> (HourlyForecast, Int, String?) in
            let sameDay = calendar.isDate(h.time, inSameDayAs: now)
            let res = scoreHour(h, kind: kind, airQuality: airQuality, isToday: sameDay)
            return (h, res.score, res.reason)
        }

        if scored.count == 1 {
            let (h, s, reason) = scored[0]
            return ActivityWindow(
                kind: kind,
                start: h.time,
                end: h.time.addingTimeInterval(3600),
                score: s,
                rating: rating(for: s),
                note: reason ?? "Ideal conditions"
            )
        }

        var bestIdx = 0
        var bestAvg = -1
        for i in 0..<(scored.count - 1) {
            let a = scored[i]
            let b = scored[i + 1]
            // Require contiguous hours (1 hour apart).
            guard abs(b.0.time.timeIntervalSince(a.0.time) - 3600) < 60 else { continue }
            let avg = (a.1 + b.1) / 2
            if avg > bestAvg {
                bestAvg = avg
                bestIdx = i
            }
        }

        if bestAvg < 0 {
            // Non-contiguous fallback: pick the single best hour.
            let best = scored.enumerated().max { lhs, rhs in
                if lhs.element.1 != rhs.element.1 { return lhs.element.1 < rhs.element.1 }
                return lhs.offset > rhs.offset
            }!
            let (h, s, reason) = best.element
            return ActivityWindow(
                kind: kind,
                start: h.time,
                end: h.time.addingTimeInterval(3600),
                score: s,
                rating: rating(for: s),
                note: reason ?? "Ideal conditions"
            )
        }

        let first = scored[bestIdx]
        let second = scored[bestIdx + 1]
        let note = first.2 ?? second.2 ?? "Ideal conditions"
        return ActivityWindow(
            kind: kind,
            start: first.0.time,
            end: second.0.time.addingTimeInterval(3600),
            score: bestAvg,
            rating: rating(for: bestAvg),
            note: note
        )
    }

    public static func rating(for score: Int) -> ActivityRating {
        if score >= 75 { return .great }
        if score >= 45 { return .fair }
        return .poor
    }
}

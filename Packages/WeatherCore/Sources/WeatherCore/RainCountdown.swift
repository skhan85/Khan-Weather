import Foundation

/// What the lock-screen rain countdown shows: rain (or snow) starting or ending at a time, read
/// from the same nowcast as the "Rain starting in" line and the heads-up notification. The app's
/// Live Activity uses it as its content, so it stays small and Codable.
public struct RainCountdown: Codable, Hashable, Sendable {
    public enum Phase: String, Codable, Sendable {
        /// Dry now, wet at `at`.
        case starting
        /// Wet now, dry at `at`.
        case ending
        /// Wet now and for the whole two-hour window; no time to count to.
        case ongoing
    }

    public var kind: Nowcast.Kind
    public var phase: Phase
    /// When it starts or ends; nil while `ongoing`.
    public var at: Date?
    /// When this was worked out, the start of the countdown bar.
    public var updated: Date
    /// Drizzle now, heavier rain at `at`.
    public var drizzleNow: Bool
    /// Confidence in the arrival/ending time and ±minutes uncertainty window.
    public var confidence: ForecastConfidence?
    public var uncertaintyMinutes: Int?

    public init(kind: Nowcast.Kind, phase: Phase, at: Date?, updated: Date,
                drizzleNow: Bool = false, confidence: ForecastConfidence? = nil, uncertaintyMinutes: Int? = nil) {
        self.kind = kind
        self.phase = phase
        self.at = at
        self.updated = updated
        self.drizzleNow = drizzleNow
        self.confidence = confidence
        self.uncertaintyMinutes = uncertaintyMinutes
    }

    /// Only count down to rain this close; further out the forecast moves too much to put a clock on it.
    public static let startWithin = RainHeadsUp.lookAhead

    /// The countdown for a nowcast, or nil when there's nothing to show (dry, or rain too far off).
    public static func from(_ nowcast: Nowcast?, motionQuality: Double? = nil, now: Date = Date()) -> RainCountdown? {
        // No countdown for a start only the models time (`Nowcast.unconfirmed`).
        guard let nowcast, !nowcast.unconfirmed else { return nil }
        // A ± window only when the radar track's quality is known. Nothing passes one yet, and a
        // made-up "±5 min (high confidence)" on every countdown overstates a radar that has called
        // false starts before (Dec 3 "rain in 40 min").
        func assess(_ minutes: Int) -> (ForecastConfidence?, Int?) {
            guard let q = motionQuality else { return (nil, nil) }
            let w = RadarMotion.arrivalWindowMinutes(quality: q, leadMinutes: minutes)
            let c: ForecastConfidence = w <= 5 ? .sure : (w <= 10 ? .fair : .unsure)
            return (c, w)
        }
        switch nowcast.change {
        case .starting(let m) where m <= startWithin:
            let (c, w) = assess(m)
            return RainCountdown(kind: nowcast.kind, phase: .starting, at: now.addingTimeInterval(Double(m) * 60),
                                 updated: now, confidence: c, uncertaintyMinutes: w)
        case .heavier(let m) where m <= startWithin:
            let (c, w) = assess(m)
            return RainCountdown(kind: .rain, phase: .starting, at: now.addingTimeInterval(Double(m) * 60),
                                 updated: now, drizzleNow: true, confidence: c, uncertaintyMinutes: w)
        case .stopping(let m):
            let (c, w) = assess(m)
            return RainCountdown(kind: nowcast.kind, phase: .ending, at: now.addingTimeInterval(Double(m) * 60),
                                 updated: now, confidence: c, uncertaintyMinutes: w)
        case .continuing:
            return RainCountdown(kind: nowcast.kind, phase: .ongoing, at: nil, updated: now, confidence: .sure)
        default:
            return nil
        }
    }

    /// Whether a new countdown should appear for this. Only rain on the way starts one; once it's
    /// showing, it follows the rain through to the end.
    public var startsCountdown: Bool { phase == .starting }

    /// "Rain starting in", "Snow ending in", "Rain for at least the next 2 hours". The time
    /// itself is drawn as a live timer next to it.
    public var title: String {
        switch phase {
        case .starting: return "\(kind.noun) starting in"
        case .ending: return "\(kind.noun) ending in"
        case .ongoing: return "\(kind.noun) for at least the next 2 hours"
        }
    }

    /// A line under the title, when there's something to add.
    public var subtitle: String? {
        var parts: [String] = []
        if drizzleNow { parts.append("Drizzle now") }
        else if phase == .ending { parts.append("\(kind.noun) now") }
        if let w = uncertaintyMinutes, let c = confidence, phase != .ongoing {
            let label = c == .sure ? "high confidence" : (c == .fair ? "moderate confidence" : "low confidence")
            parts.append("±\(w) min (\(label))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// SF Symbol for the kind of weather.
    public var symbol: String {
        switch kind {
        case .rain: return drizzleNow ? "cloud.drizzle.fill" : "cloud.rain.fill"
        case .snow: return "cloud.snow.fill"
        case .mixed: return "cloud.sleet.fill"
        }
    }

    /// After this the countdown is out of date: a quarter hour past the change, or past the
    /// two-hour window while it's raining on.
    public var staleAfter: Date {
        (at ?? updated.addingTimeInterval(Forecast.nowcastWindow - 900)).addingTimeInterval(900)
    }
}

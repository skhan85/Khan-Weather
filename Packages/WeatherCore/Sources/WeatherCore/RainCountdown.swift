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

    public init(kind: Nowcast.Kind, phase: Phase, at: Date?, updated: Date, drizzleNow: Bool = false) {
        self.kind = kind
        self.phase = phase
        self.at = at
        self.updated = updated
        self.drizzleNow = drizzleNow
    }

    /// Only count down to rain this close; further out the forecast moves too much to put a clock on it.
    public static let startWithin = RainHeadsUp.lookAhead

    /// The countdown for a nowcast, or nil when there's nothing to show (dry, or rain too far off).
    public static func from(_ nowcast: Nowcast?, now: Date = Date()) -> RainCountdown? {
        guard let nowcast else { return nil }
        switch nowcast.change {
        case .starting(let m) where m <= startWithin:
            return RainCountdown(kind: nowcast.kind, phase: .starting, at: now.addingTimeInterval(Double(m) * 60), updated: now)
        case .heavier(let m) where m <= startWithin:
            return RainCountdown(kind: .rain, phase: .starting, at: now.addingTimeInterval(Double(m) * 60), updated: now,
                                 drizzleNow: true)
        case .stopping(let m):
            return RainCountdown(kind: nowcast.kind, phase: .ending, at: now.addingTimeInterval(Double(m) * 60), updated: now)
        case .continuing:
            return RainCountdown(kind: nowcast.kind, phase: .ongoing, at: nil, updated: now)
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
        if drizzleNow { return "Drizzle now" }
        if phase == .ending { return "\(kind.noun) now" }
        return nil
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

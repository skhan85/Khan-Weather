import Foundation

/// Rain or snow the Now card showed falling earlier today, so today's row in the daily list still
/// shows it after it stops. 25 Dec 2026 in Milton: flurries through the morning (the Now card said
/// so), no model had any snow, and by 6 pm today's row was a dry cloud.
public struct FellToday: Codable, Equatable, Sendable {
    /// The place's calendar day, "2026-12-25".
    public var day: String
    public var latitude: Double
    public var longitude: Double
    public var condition: WeatherCondition
    /// What showed it falling: the Now card's sky source (radar, a station, a report). nil on
    /// entries saved before 27 Dec, which don't count: they may be the forecast alone.
    public var sky: String?

    public init(day: String, latitude: Double, longitude: Double, condition: WeatherCondition, sky: String? = nil) {
        self.day = day
        self.latitude = latitude
        self.longitude = longitude
        self.condition = condition
        self.sky = sky
    }

    /// A wet Now card counts this close (km).
    public static let reachKm: Double = 10
    /// Places remembered at once (the current spot and the saved places).
    public static let maxPlaces = 12

    /// `day` for `date` in `timeZone`.
    public static func dayKey(_ date: Date, _ timeZone: TimeZone) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        let d = c.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", d.year ?? 0, d.month ?? 0, d.day ?? 0)
    }

    func covers(_ f: Forecast, at date: Date) -> Bool {
        day == Self.dayKey(date, f.timeZone)
            && EnvironmentCanadaProvider.distanceKm(f.location, Coordinate(latitude: latitude, longitude: longitude)) <= Self.reachKm
    }

    /// The list after `f` is shown at `date`: today's entries only, with this place's updated when
    /// its Now card shows rain or snow falling (a fresh reading) that something saw: radar, a
    /// station or a report. 27 Dec in Milton: no airport, radar or station had snow all day, yet
    /// today's row kept a snow icon from a Now card that only the forecast had made snowy.
    public static func updated(_ list: [FellToday], with f: Forecast, at date: Date = Date()) -> [FellToday] {
        let today = dayKey(date, f.timeZone)
        var out = list.filter { $0.day == today && $0.sky != nil }
        let fresh = abs(f.current.time.timeIntervalSince(date)) < 7200
        // "Flurries possible" isn't snow that fell: about half of those echoes never reach the ground.
        guard fresh, f.current.condition.isPrecipitation, !f.showsFlurriesPossible, let sky = f.skySource ?? (f.radar != nil ? "radar over this spot" : nil)
        else { return out }
        out.removeAll { $0.covers(f, at: date) }
        out.append(FellToday(day: today, latitude: f.location.latitude, longitude: f.location.longitude,
                             condition: f.current.condition, sky: sky))
        return Array(out.suffix(maxPlaces))
    }
}

public extension Forecast {
    /// This forecast with what fell here earlier today, from the list `FellToday.updated` keeps.
    func noting(fellToday list: [FellToday], at date: Date = Date()) -> Forecast {
        var copy = self
        copy.fellToday = list.last { $0.sky != nil && $0.covers(self, at: date) }
        return copy
    }
}

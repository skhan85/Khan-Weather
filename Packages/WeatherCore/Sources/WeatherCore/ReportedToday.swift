import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Rain or snow that airports around the spot reported earlier today, for today's row in the daily
/// list when the app itself never saw it (`FellToday` covers what the Now card showed, in the app
/// or the background check).
///
/// Rule: at least `minStations` airports within `maxKm` each reported rain or snow in at least
/// `minHours` different hours since local midnight. Scored with tools/score_today_wet.py at 93
/// airports in 30 clusters on six continents (Oct 2025-Nov 2026, each airport in turn "here" and
/// its cluster's other airports its neighbours): when it fires, "here" had a wet hour that day
/// 97.1% of the time (93.2% on days that were otherwise mostly dry); for snow, 96.3% (89.4%). One
/// airport alone is much weaker (91% / 83%, and 25 Dec in Milton showed one snow shower 30 km away
/// says nothing about here at that moment), so one never counts.
public struct ReportedToday: Codable, Equatable, Sendable {
    /// The place's calendar day, "2026-12-25".
    public var day: String
    public var condition: WeatherCondition
    /// The airports that reported it, nearest first.
    public var stations: [String]

    public init(day: String, condition: WeatherCondition, stations: [String]) {
        self.day = day
        self.condition = condition
        self.stations = stations
    }
}

public enum TodayReports {
    public static let maxKm: Double = 40
    public static let minStations = 2
    public static let minHours = 2

    struct Metar: Decodable {
        let icaoId: String?
        let lat: Double?
        let lon: Double?
        let obsTime: Double?
        let wxString: String?
    }

    static func isWet(_ wx: String) -> Bool {
        ["DZ", "RA", "SN", "SG", "PL", "UP"].contains { wx.contains($0) }
    }

    static func isSnow(_ wx: String) -> Bool {
        ["SN", "SG", "PL"].contains { wx.contains($0) } && !["RA", "DZ"].contains { wx.contains($0) }
    }

    /// The rule applied to aviationweather.gov METAR JSON for the day holding `now` in `timeZone`.
    public static func evaluate(_ data: Data, near c: Coordinate, timeZone: TimeZone, now: Date) -> ReportedToday? {
        guard let list = try? JSONDecoder().decode([Metar].self, from: data) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let start = cal.startOfDay(for: now).timeIntervalSince1970
        var wet: [String: Set<Int>] = [:], snow: [String: Set<Int>] = [:], km: [String: Double] = [:]
        for m in list {
            guard let id = m.icaoId, let lat = m.lat, let lon = m.lon, let t = m.obsTime,
                  t >= start, t <= now.timeIntervalSince1970 + 600 else { continue }
            let d = EnvironmentCanadaProvider.distanceKm(c, Coordinate(latitude: lat, longitude: lon))
            guard d <= maxKm else { continue }
            km[id] = d
            let wx = (m.wxString ?? "").uppercased()
            guard isWet(wx) else { continue }
            let hour = Int((t - start) / 3600)
            wet[id, default: []].insert(hour)
            if isSnow(wx) { snow[id, default: []].insert(hour) }
        }
        let reporting = wet.filter { $0.value.count >= minHours }.keys.sorted { (km[$0] ?? 0) < (km[$1] ?? 0) }
        guard reporting.count >= minStations else { return nil }
        let wetHours = reporting.map { wet[$0]?.count ?? 0 }.reduce(0, +)
        let snowHours = reporting.map { snow[$0]?.count ?? 0 }.reduce(0, +)
        return ReportedToday(day: FellToday.dayKey(now, timeZone),
                             condition: snowHours * 2 >= wetHours ? .snowShowers : .rainShowers,
                             stations: reporting)
    }

    /// The last 26 hours of METARs around `c`: enough for any local day so far, whatever the time zone.
    public static func url(near c: Coordinate) -> URL? {
        let hours = 26
        let dLat = maxKm / 111
        let dLon = dLat / max(0.2, cos(c.latitude * .pi / 180))
        let bbox = [c.latitude - dLat, c.longitude - dLon, c.latitude + dLat, c.longitude + dLon]
            .map { String(format: "%.3f", $0) }.joined(separator: ",")
        return URL(string: "https://aviationweather.gov/api/data/metar?bbox=\(bbox)&hours=\(hours)&format=json")
    }
}

/// Fetches today's METARs around the spot and applies `TodayReports`.
public struct TodayReportsProvider: Sendable {
    private let loader: HTTPLoader
    public init(loader: @escaping HTTPLoader = defaultLoader) { self.loader = loader }

    /// The METAR JSON to give `TodayReports.evaluate` once the place's time zone is known.
    public func metars(near c: Coordinate) async -> Data? {
        guard let url = TodayReports.url(near: c) else { return nil }
        return try? await fetch(url, loader: loader)
    }

    public func reported(near c: Coordinate, timeZone: TimeZone, now: Date = Date()) async -> ReportedToday? {
        guard let data = await metars(near: c) else { return nil }
        return TodayReports.evaluate(data, near: c, timeZone: timeZone, now: now)
    }
}

public extension Forecast {
    /// This forecast with airports' reports of rain or snow earlier today (`TodayReports`).
    func applyingReportedToday(_ r: ReportedToday?) -> Forecast {
        guard let r else { return self }
        var copy = self
        copy.reportedToday = r
        return copy
    }
}

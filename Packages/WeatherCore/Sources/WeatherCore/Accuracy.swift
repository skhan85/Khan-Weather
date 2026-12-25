import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Each model's next-day high and low, written down the day before, then checked against
/// what Environment Canada's nearest climate station recorded.
public struct AccuracyLog: Codable, Equatable, Sendable {
    public struct Forecast: Codable, Equatable, Sendable {
        public var day: String                 // "2026-11-15", local to the place
        public var highs: [String: Double]     // WeatherModel raw value -> °C
        public var lows: [String: Double]
        /// Khan Weather's own high and low for the day, as the app showed them the day before.
        /// Optional so logs saved before it existed still decode.
        public var appHigh: Double?
        public var appLow: Double?
        public init(day: String, highs: [String: Double], lows: [String: Double],
                    appHigh: Double? = nil, appLow: Double? = nil) {
            self.day = day; self.highs = highs; self.lows = lows; self.appHigh = appHigh; self.appLow = appLow
        }
    }

    /// One day checked: what the app said the day before and what was recorded.
    public struct AppCheck: Equatable, Sendable {
        public var day: String
        public var saidHigh: Double, saidLow: Double
        public var wasHigh: Double, wasLow: Double
        public var station: String
    }
    public struct Observed: Codable, Equatable, Sendable {
        public var day: String
        public var high: Double
        public var low: Double
        public var station: String
        public init(day: String, high: Double, low: Double, station: String) {
            self.day = day; self.high = high; self.low = low; self.station = station
        }
    }
    public struct Score: Equatable, Sendable, Identifiable {
        public var model: WeatherModel
        public var days: Int
        public var highError: Double            // mean absolute error, °C
        public var lowError: Double
        public var overall: Double { (highError + lowError) / 2 }
        public var id: String { model.rawValue }
    }

    /// The day's lowest and highest local station reading, seen while the app was open. A stand-in
    /// for the climate station's record when that never arrives, so it is used only with care
    /// (see `usable(today:)`).
    public struct LocalRange: Codable, Equatable, Sendable {
        public var day: String
        public var high: Double
        public var low: Double
        public var station: String
        public var samples: Int
        /// Readings taken between midnight and 8 AM, when the low usually happens. Optional so
        /// ranges saved before it existed still decode.
        public var nightSamples: Int?

        public init(day: String, temperature: Double, station: String, isNight: Bool) {
            self.day = day; high = temperature; low = temperature; self.station = station
            samples = 1; nightSamples = isNight ? 1 : 0
        }

        public mutating func add(_ temperature: Double, station: String, isNight: Bool) {
            high = max(high, temperature)
            low = min(low, temperature)
            self.station = station
            samples += 1
            if isNight { nightSamples = (nightSamples ?? 0) + 1 }
        }

        /// Only after the climate station has had a full day to post (the day before yesterday or
        /// older), and only with readings overnight and through the day, so a range taken from a
        /// few afternoon looks never stands in for the real low.
        public func usable(today: String) -> Bool {
            guard let cutoff = AccuracyLog.day(today, offsetBy: -1), day < cutoff else { return false }
            return samples >= 6 && (nightSamples ?? 0) >= 1 && samples - (nightSamples ?? 0) >= 3
        }

        /// Whether `date` falls between midnight and 8 AM where the reading was taken.
        public static func isNight(_ date: Date, timeZone: TimeZone) -> Bool {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            return calendar.component(.hour, from: date) < 8
        }
    }

    /// "2026-11-15" shifted by `days`, or nil if it isn't a date.
    static func day(_ day: String, offsetBy days: Int) -> String? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        guard let date = f.date(from: day),
              let shifted = f.calendar.date(byAdding: .day, value: days, to: date) else { return nil }
        return f.string(from: shifted)
    }

    public var forecasts: [Forecast] = []
    public var observed: [Observed] = []
    public init() {}

    public static let keepDays = 45

    public mutating func record(_ f: Forecast) {
        if let i = forecasts.firstIndex(where: { $0.day == f.day }) {
            // Keep the day-before forecast; only fill in the app's own numbers if they're missing.
            if forecasts[i].appHigh == nil, let h = f.appHigh, let l = f.appLow {
                forecasts[i].appHigh = h
                forecasts[i].appLow = l
            }
            return
        }
        forecasts.append(f)
        forecasts = Array(forecasts.suffix(Self.keepDays))
    }

    public mutating func record(_ o: Observed) {
        observed.removeAll { $0.day == o.day }
        observed.append(o)
        observed = Array(observed.suffix(Self.keepDays))
    }

    /// Days that have a forecast but no observation yet, oldest first, excluding `today` and later.
    public func unscoredDays(before today: String) -> [String] {
        let seen = Set(observed.map(\.day))
        return forecasts.map(\.day).filter { $0 < today && !seen.contains($0) }.sorted()
    }

    /// Mean absolute error per model over the scored days, best first.
    public func scores() -> [Score] {
        let truth = Dictionary(observed.map { ($0.day, $0) }, uniquingKeysWith: { _, b in b })
        var out: [Score] = []
        for model in WeatherModel.allCases {
            var hi: [Double] = [], lo: [Double] = []
            for f in forecasts {
                guard let o = truth[f.day] else { continue }
                if let h = f.highs[model.rawValue] { hi.append(abs(h - o.high)) }
                if let l = f.lows[model.rawValue] { lo.append(abs(l - o.low)) }
            }
            let n = min(hi.count, lo.count)
            guard n > 0 else { continue }
            out.append(Score(model: model, days: n,
                             highError: hi.reduce(0, +) / Double(hi.count),
                             lowError: lo.reduce(0, +) / Double(lo.count)))
        }
        return out.sorted { $0.overall < $1.overall }
    }

    /// Every day with both the app's own forecast and a record, oldest first.
    public func appChecks() -> [AppCheck] {
        let truth = Dictionary(observed.map { ($0.day, $0) }, uniquingKeysWith: { _, b in b })
        return forecasts.compactMap { f in
            guard let h = f.appHigh, let l = f.appLow, let o = truth[f.day] else { return nil }
            return AppCheck(day: f.day, saidHigh: h, saidLow: l, wasHigh: o.high, wasLow: o.low, station: o.station)
        }.sorted { $0.day < $1.day }
    }

    /// The newest checked day from the last three days before `today`, for "How we did".
    public func latestAppCheck(today: String) -> AppCheck? {
        guard let oldest = Self.day(today, offsetBy: -3) else { return nil }
        return appChecks().last { $0.day >= oldest && $0.day < today }
    }

    /// Khan Weather's own average miss (°C) over the checked days: (days, high, low).
    public func appScore() -> (days: Int, highError: Double, lowError: Double)? {
        let c = appChecks()
        guard !c.isEmpty else { return nil }
        let n = Double(c.count)
        return (c.count, c.reduce(0) { $0 + abs($1.saidHigh - $1.wasHigh) } / n,
                c.reduce(0) { $0 + abs($1.saidLow - $1.wasLow) } / n)
    }

    /// "How we did yesterday: we said 4° / -2°, it was 5° / -1°" ("How we did on Dec 23: ..."
    /// when the newest checked day is older).
    public static func checkLine(_ c: AppCheck, today: String,
                                 unit: TemperatureUnit = UnitSettings.current.temperature) -> String {
        let t = { WeatherFormat.temperature($0, unit: unit) }
        let when: String
        if c.day == day(today, offsetBy: -1) {
            when = "yesterday"
        } else {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "yyyy-MM-dd"
            let out = DateFormatter()
            out.locale = Locale(identifier: "en_US_POSIX")
            out.timeZone = TimeZone(identifier: "UTC")
            out.dateFormat = "MMM d"
            when = "on " + (f.date(from: c.day).map { out.string(from: $0) } ?? c.day)
        }
        return "How we did \(when): we said \(t(c.saidHigh)) / \(t(c.saidLow)), it was \(t(c.wasHigh)) / \(t(c.wasLow))"
    }

    /// `date` (plus `offsetDays`) in `timeZone`, as "yyyy-MM-dd".
    public static func dayString(_ date: Date, timeZone: TimeZone, offsetDays: Int = 0) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let shifted = calendar.date(byAdding: .day, value: offsetDays, to: date) ?? date
        let c = calendar.dateComponents([.year, .month, .day], from: shifted)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

/// A day's recorded high and low from Environment Canada's climate stations
/// (https://api.weather.gc.ca, collection `climate-daily`). Canada only.
public struct ClimateDailyProvider: Sendable {
    private let loader: HTTPLoader
    public init(loader: @escaping HTTPLoader = defaultLoader) { self.loader = loader }

    public func observed(day: String, near coordinate: Coordinate) async throws -> AccuracyLog.Observed? {
        guard EnvironmentCanadaProvider.mightBeInCanada(coordinate) else { return nil }
        let span = 0.35
        let bbox = [coordinate.longitude - span * 1.4, coordinate.latitude - span,
                    coordinate.longitude + span * 1.4, coordinate.latitude + span]
            .map { String(format: "%.3f", $0) }.joined(separator: ",")
        var parts = URLComponents(string: "https://api.weather.gc.ca/collections/climate-daily/items")!
        parts.queryItems = [
            URLQueryItem(name: "f", value: "json"),
            URLQueryItem(name: "bbox", value: bbox),
            URLQueryItem(name: "datetime", value: day),
            URLQueryItem(name: "limit", value: "50"),
        ]
        return try Self.parse(try await fetch(parts.url!, loader: loader), day: day, near: coordinate)
    }

    /// The nearest station that recorded both a high and a low on `day`.
    static func parse(_ data: Data, day: String, near coordinate: Coordinate) throws -> AccuracyLog.Observed? {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let features = root["features"] as? [[String: Any]] else { throw ForecastError.missingData("features") }
        var best: (distance: Double, observed: AccuracyLog.Observed)?
        for feature in features {
            guard let p = feature["properties"] as? [String: Any],
                  let date = p["LOCAL_DATE"] as? String, date.hasPrefix(day),
                  let high = (p["MAX_TEMPERATURE"] as? NSNumber)?.doubleValue,
                  let low = (p["MIN_TEMPERATURE"] as? NSNumber)?.doubleValue,
                  let point = EnvironmentCanadaProvider.pointCoordinate(feature["geometry"]) else { continue }
            let distance = EnvironmentCanadaProvider.distanceKm(coordinate, point)
            guard distance < (best?.distance ?? .infinity) else { continue }
            let name = (p["STATION_NAME"] as? String) ?? "Climate station"
            best = (distance, AccuracyLog.Observed(day: day, high: high, low: low, station: name.capitalized))
        }
        return best?.observed
    }
}

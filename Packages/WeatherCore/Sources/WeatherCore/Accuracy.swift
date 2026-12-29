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
        /// Mean signed error (forecast - observed), °C. Positive = runs warm.
        public var highBias: Double
        public var lowBias: Double
        /// Root mean squared error across highs and lows, °C.
        public var rmse: Double
        /// Share of high/low forecasts within 2 °C of observed (0...1).
        public var within2C: Double
        public var overall: Double { (highError + lowError) / 2 }
        public var id: String { model.rawValue }

        public init(model: WeatherModel, days: Int, highError: Double, lowError: Double,
                    highBias: Double = 0, lowBias: Double = 0, rmse: Double = 0, within2C: Double = 0) {
            self.model = model
            self.days = days
            self.highError = highError
            self.lowError = lowError
            self.highBias = highBias
            self.lowBias = lowBias
            self.rmse = rmse
            self.within2C = within2C
        }
    }

    public struct AppScore: Equatable, Sendable {
        public var days: Int
        public var highError: Double
        public var lowError: Double
        public var highBias: Double
        public var lowBias: Double
        public var rmse: Double
        public var within2C: Double
        public var overall: Double { (highError + lowError) / 2 }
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

    public static let keepDays = 90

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

    /// Mean absolute error, bias, RMSE, and 2 °C hit rate per model over the scored days, best first.
    /// Pass `days` (e.g. 7, 30, 90) and `referenceToday` to restrict to a trailing window.
    public func scores(days: Int? = nil, referenceToday: String? = nil) -> [Score] {
        let truth = windowedTruth(days: days, referenceToday: referenceToday)
        var out: [Score] = []
        for model in WeatherModel.allCases {
            var hiErr: [Double] = [], loErr: [Double] = []
            var hiSigned: [Double] = [], loSigned: [Double] = []
            var sqErr: [Double] = []
            var hits = 0
            for f in forecasts {
                guard let o = truth[f.day],
                      let h = f.highs[model.rawValue],
                      let l = f.lows[model.rawValue] else { continue }
                let dh = h - o.high
                let dl = l - o.low
                hiSigned.append(dh)
                loSigned.append(dl)
                hiErr.append(abs(dh))
                loErr.append(abs(dl))
                sqErr.append(dh * dh)
                sqErr.append(dl * dl)
                if abs(dh) <= 2.0 { hits += 1 }
                if abs(dl) <= 2.0 { hits += 1 }
            }
            let n = hiErr.count
            guard n > 0 else { continue }
            let d = Double(n)
            out.append(Score(
                model: model,
                days: n,
                highError: hiErr.reduce(0, +) / d,
                lowError: loErr.reduce(0, +) / d,
                highBias: hiSigned.reduce(0, +) / d,
                lowBias: loSigned.reduce(0, +) / d,
                rmse: sqrt(sqErr.reduce(0, +) / Double(sqErr.count)),
                within2C: Double(hits) / Double(sqErr.count)
            ))
        }
        return out.sorted {
            if $0.overall != $1.overall { return $0.overall < $1.overall }
            return $0.rmse < $1.rmse
        }
    }

    private func windowedTruth(days: Int?, referenceToday: String?) -> [String: Observed] {
        let base = Dictionary(observed.map { ($0.day, $0) }, uniquingKeysWith: { _, b in b })
        guard let days, days > 0 else { return base }
        let anchor = referenceToday ?? observed.map(\.day).max()
        guard let anchor, let cutoff = Self.day(anchor, offsetBy: -days) else { return base }
        return base.filter { day, _ in
            if let referenceToday {
                return day >= cutoff && day < referenceToday
            }
            return day > cutoff
        }
    }

    /// Every day with both the app's own forecast and a record, oldest first.
    public func appChecks(days: Int? = nil, referenceToday: String? = nil) -> [AppCheck] {
        let truth = windowedTruth(days: days, referenceToday: referenceToday)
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
        guard let d = appScoreDetail() else { return nil }
        return (d.days, d.highError, d.lowError)
    }

    /// Detailed accuracy stats for Khan Weather's own forecast over an optional trailing window.
    public func appScoreDetail(days: Int? = nil, referenceToday: String? = nil) -> AppScore? {
        let c = appChecks(days: days, referenceToday: referenceToday)
        guard !c.isEmpty else { return nil }
        let n = Double(c.count)
        let hiSigned = c.map { $0.saidHigh - $0.wasHigh }
        let loSigned = c.map { $0.saidLow - $0.wasLow }
        let sq = hiSigned.map { $0 * $0 } + loSigned.map { $0 * $0 }
        let hits = hiSigned.filter { abs($0) <= 2.0 }.count + loSigned.filter { abs($0) <= 2.0 }.count
        return AppScore(
            days: c.count,
            highError: hiSigned.reduce(0) { $0 + abs($1) } / n,
            lowError: loSigned.reduce(0) { $0 + abs($1) } / n,
            highBias: hiSigned.reduce(0, +) / n,
            lowBias: loSigned.reduce(0, +) / n,
            rmse: sqrt(sq.reduce(0, +) / Double(sq.count)),
            within2C: Double(hits) / Double(sq.count)
        )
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

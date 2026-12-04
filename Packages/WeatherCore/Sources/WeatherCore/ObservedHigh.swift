import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Today's high, once the afternoon is over, corrected by how far off the models were at nearby
/// airports that recorded it.
///
/// All day the high is a forecast (the warmest blended hour plus `ModelBlend.highAllowance`). By
/// evening, airports a few tens of km away have recorded how warm it got, and their error is
/// mostly shared over a wide area (cloud breaking early, a front arriving late). So
///
///     high = forecast high + Σ w·k(d)·(recorded high − models' high there) / Σ w,   w = 1/d²
///
/// Highs at the airports are the warmest hourly METAR 10:00-18:00 local solar time, and the
/// models' high there is the mean of six global models over the same hours. Scored with
/// tools/score_dayhigh.py at 130 airports in 35 metro areas on six continents (Apr-Nov 2026,
/// each airport in turn treated as "here", k fitted with its region held out): MAE 0.96 → 0.78°,
/// better in every region (North America east 0.99 → 0.74, west 1.04 → 0.90, Europe 0.80 → 0.70,
/// East Asia 1.16 → 0.98, Australia 0.82 → 0.71, Gulf 0.85 → 0.66) and at every distance.
///
/// The Android port is android/core/.../ObservedHigh.kt.
public struct ObservedHighCorrection: Equatable, Sendable {
    public struct Airport: Equatable, Sendable {
        public let icao: String
        public let distanceKm: Double
        public let recorded: Double
        public let forecast: Double
    }
    /// Degrees to add to today's high.
    public let delta: Double
    /// The last hour of the window (UTC epoch); the correction is for the civil day holding it.
    public let windowEnd: Date
    public let airports: [Airport]
}

public enum ObservedHigh {
    /// Share of an airport's error taken, by its distance (km), fitted on all regions.
    public static let bandK: [(upToKm: Double, k: Double)] = [(20, 0.7), (35, 0.55), (50, 0.45), (80, 0.25)]
    public static let maxKm: Double = 80
    /// Local solar hours that hold the day's high.
    public static let windowHours = 10...18
    /// The six global models the score used for the airports' forecast high.
    public static let models = ["gfs_seamless", "ecmwf_ifs025", "ecmwf_aifs025_single", "icon_seamless",
                                "ukmo_seamless", "gem_seamless"]
    static let maxAirports = 6
    static let maxDelta: Double = 4
    /// A METAR within this many seconds of the hour stands for it.
    static let hourSlack: Double = 20 * 60

    public static func k(distanceKm d: Double) -> Double {
        bandK.first { d < $0.upToKm }?.k ?? 0
    }

    /// The window's hours (UTC epochs, rounded to the hour) for the local solar day holding `now`
    /// at longitude `lon`.
    public static func windowEpochs(now: Date, longitude lon: Double) -> [Double] {
        let shift = lon / 15 * 3600
        let solarNow = now.timeIntervalSince1970 + shift
        let dayStart = floor(solarNow / 86400) * 86400
        return windowHours.map { h in
            let t = dayStart + Double(h) * 3600 - shift
            return (t / 3600).rounded() * 3600
        }
    }

    /// True once the window's last report should be in.
    public static func isReady(now: Date, longitude lon: Double) -> Bool {
        guard let last = windowEpochs(now: now, longitude: lon).last else { return false }
        return now.timeIntervalSince1970 >= last + hourSlack + 300
    }

    /// Inverse-distance mean of each airport's error, each shrunk by its band's k.
    public static func delta(_ airports: [(distanceKm: Double, error: Double)]) -> Double? {
        let use = airports.filter { $0.distanceKm < maxKm }
        guard !use.isEmpty else { return nil }
        let w = use.map { 1 / pow(max($0.distanceKm, 1), 2) }
        let sum = w.reduce(0, +)
        let d = zip(w, use).map { $0 * k(distanceKm: $1.distanceKm) * $1.error }.reduce(0, +) / sum
        return min(maxDelta, max(-maxDelta, d))
    }

    struct MetarStation {
        let icao: String
        let coordinate: Coordinate
        var reports: [(time: Double, temp: Double)]
    }

    /// METARs grouped by station (aviationweather.gov JSON with `hours=`).
    static func parseMetars(_ data: Data) -> [MetarStation] {
        struct M: Decodable {
            let icaoId: String?
            let lat: Double?
            let lon: Double?
            let obsTime: Double?
            let temp: Double?
        }
        guard let list = try? JSONDecoder().decode([M].self, from: data) else { return [] }
        var by: [String: MetarStation] = [:]
        for m in list {
            guard let id = m.icaoId, let lat = m.lat, let lon = m.lon, let t = m.obsTime, let temp = m.temp,
                  temp > -70, temp < 60 else { continue }
            by[id, default: MetarStation(icao: id, coordinate: Coordinate(latitude: lat, longitude: lon), reports: [])]
                .reports.append((t, temp))
        }
        return Array(by.values)
    }

    /// The warmest window hour from the report nearest each hour; nil unless every hour has one.
    static func recordedHigh(_ reports: [(time: Double, temp: Double)], window: [Double]) -> Double? {
        var vals: [Double] = []
        for h in window {
            guard let r = reports.filter({ abs($0.time - h) <= hourSlack })
                    .min(by: { abs($0.time - h) < abs($1.time - h) }) else { return nil }
            vals.append(r.temp)
        }
        return vals.max()
    }

    /// Open-Meteo answers one location with an object and several with an array. Returns, per
    /// location, the mean of the models at each hour where at least four have a value.
    static func parseModelMeans(_ data: Data) -> [[Double: Double]] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let items: [[String: Any]] = (json as? [[String: Any]]) ?? ((json as? [String: Any]).map { [$0] } ?? [])
        return items.map { item in
            guard let hourly = item["hourly"] as? [String: Any], let times = hourly["time"] as? [Any] else { return [:] }
            let series = models.compactMap { hourly["temperature_2m_\($0)"] as? [Any] }
            var out: [Double: Double] = [:]
            for (i, t) in times.enumerated() {
                guard let epoch = (t as? NSNumber)?.doubleValue else { continue }
                let v = series.compactMap { i < $0.count ? ($0[i] as? NSNumber)?.doubleValue : nil }
                if v.count >= 4 { out[epoch] = v.reduce(0, +) / Double(v.count) }
            }
            return out
        }
    }
}

/// Fetches the nearby airports' METARs (aviationweather.gov) and the models' high there (Open-Meteo).
public struct ObservedHighProvider: Sendable {
    private let loader: HTTPLoader
    public init(loader: @escaping HTTPLoader = defaultLoader) { self.loader = loader }

    public func correction(near c: Coordinate, now: Date = Date()) async -> ObservedHighCorrection? {
        guard ObservedHigh.isReady(now: now, longitude: c.longitude) else { return nil }
        let window = ObservedHigh.windowEpochs(now: now, longitude: c.longitude)
        let dLat = ObservedHigh.maxKm / 111
        let dLon = dLat / max(0.2, cos(c.latitude * .pi / 180))
        let bbox = [c.latitude - dLat, c.longitude - dLon, c.latitude + dLat, c.longitude + dLon]
            .map { String(format: "%.3f", $0) }.joined(separator: ",")
        let hours = Int(ceil((now.timeIntervalSince1970 - window[0]) / 3600)) + 1
        guard let url = URL(string: "https://aviationweather.gov/api/data/metar?bbox=\(bbox)&hours=\(min(hours, 30))&format=json"),
              let data = try? await fetch(url, loader: loader) else { return nil }
        let stations = ObservedHigh.parseMetars(data).compactMap { s -> (ObservedHigh.MetarStation, Double, Double)? in
            let d = EnvironmentCanadaProvider.distanceKm(c, s.coordinate)
            guard d < ObservedHigh.maxKm, let hi = ObservedHigh.recordedHigh(s.reports, window: window) else { return nil }
            return (s, d, hi)
        }.sorted { $0.1 < $1.1 }.prefix(ObservedHigh.maxAirports)
        guard !stations.isEmpty else { return nil }
        var parts = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        parts.queryItems = [
            URLQueryItem(name: "latitude", value: stations.map { String(format: "%.4f", $0.0.coordinate.latitude) }.joined(separator: ",")),
            URLQueryItem(name: "longitude", value: stations.map { String(format: "%.4f", $0.0.coordinate.longitude) }.joined(separator: ",")),
            URLQueryItem(name: "hourly", value: "temperature_2m"),
            URLQueryItem(name: "models", value: ObservedHigh.models.joined(separator: ",")),
            URLQueryItem(name: "past_days", value: "1"),
            URLQueryItem(name: "forecast_days", value: "1"),
            URLQueryItem(name: "timezone", value: "GMT"),
            URLQueryItem(name: "timeformat", value: "unixtime"),
        ]
        guard let mUrl = parts.url, let mData = try? await fetch(mUrl, loader: loader) else { return nil }
        let means = ObservedHigh.parseModelMeans(mData)
        guard means.count == stations.count else { return nil }
        var airports: [ObservedHighCorrection.Airport] = []
        for (i, (s, d, hi)) in stations.enumerated() {
            let v = window.compactMap { means[i][$0] }
            guard v.count == window.count, let fc = v.max() else { continue }
            airports.append(.init(icao: s.icao, distanceKm: d, recorded: hi, forecast: fc))
        }
        guard let delta = ObservedHigh.delta(airports.map { ($0.distanceKm, $0.recorded - $0.forecast) }) else { return nil }
        return ObservedHighCorrection(delta: delta, windowEnd: Date(timeIntervalSince1970: window.last!), airports: airports)
    }
}

public extension Forecast {
    /// Today's high, after the afternoon, moved by `correction` (see `ObservedHigh`). Today's past
    /// hours are capped at the new high so the day screen's curve never peaks above it; a higher
    /// high is met by the hourly peak lift (`alignDisplayedExtremes`). Never below "now".
    func applyingObservedHigh(_ correction: ObservedHighCorrection?) -> Forecast {
        guard let correction, abs(correction.delta) >= 0.05 else { return self }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let i = daily.firstIndex(where: { calendar.isDate($0.date, inSameDayAs: correction.windowEnd) }),
              calendar.isDate(current.time, inSameDayAs: correction.windowEnd) else { return self }
        var copy = self
        var high = daily[i].high + correction.delta
        high = max(high, current.temperature)
        let shift = high - daily[i].high
        copy.daily[i].high = high
        copy.daily[i].feelsLikeHigh = daily[i].feelsLikeHigh.map { $0 + shift }
        if shift < 0 {
            let now = current.time
            copy.hourly = hourly.map { h in
                guard calendar.isDate(h.time, inSameDayAs: correction.windowEnd), h.time <= now,
                      h.temperature > high else { return h }
                var x = h
                let cut = h.temperature - high
                x.temperature = high
                x.feelsLike = h.feelsLike.map { $0 - cut }
                return x
            }
        }
        return copy
    }
}

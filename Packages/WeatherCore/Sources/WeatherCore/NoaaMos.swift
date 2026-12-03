import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// NOAA's station forecasts for the nearest US airport: LAMP (hourly, to 25 h) and then GFS MOS
/// (every 3 hours, filled in hour by hour) out to 72 h. Statistically corrected for that one
/// airport, so they help only close to it.
///
/// Scored with tools/score_national.py (Apr-Nov 2026, ~18 US airports, app opened 5 h after the
/// 00/12 UTC runs): blended into the app's own forecast at 35% today, 30% tomorrow and 25% the
/// day after, they cut the hourly temperature error at the airport by about 6-9% today and 5-7%
/// tomorrow, at 8-9 of every 10 airports. From an airport 11-14 km away they still helped (at
/// about half that weight); from 16 km on they made things worse. So the weight is full within
/// `fullWeightKm` and fades to nothing at `zeroWeightKm`. Nothing past 72 h: NOAA's extended
/// MOS gives temperatures only every 12 hours. The National Blend's station text (NBS) didn't
/// help at all, nor did any other national model tried (see the script).
public struct NoaaMosForecast: Equatable, Sendable {
    public struct Hour: Equatable, Sendable {
        public let epoch: Double
        public let temp: Double
    }
    public let station: String
    public let distanceKm: Double
    public let hours: [Hour]
}

public enum NoaaMos {
    /// Weight by hours ahead of now: up to 24 h, 48 h, 72 h.
    public static let bandWeights: [(upToHours: Double, weight: Double)] = [(24, 0.35), (48, 0.30), (72, 0.25)]
    public static let fullWeightKm = 8.0
    public static let zeroWeightKm = 16.0

    /// Share of the band weight at this distance from the airport.
    public static func taper(distanceKm d: Double) -> Double {
        if d <= fullWeightKm { return 1 }
        return max(0, (zeroWeightKm - d) / (zeroWeightKm - fullWeightKm))
    }

    struct Station: Sendable {
        let icao: String
        let coordinate: Coordinate
    }

    static let stations: [Station] = NoaaMosStationTable.rows.compactMap { row in
        let p = row.split(separator: " ")
        guard p.count == 3, let la = Double(p[1]), let lo = Double(p[2]) else { return nil }
        return Station(icao: String(p[0]), coordinate: Coordinate(latitude: la, longitude: lo))
    }

    /// The nearest airport with NOAA station forecasts, if it's close enough to count.
    public static func nearest(to c: Coordinate) -> (icao: String, distanceKm: Double)? {
        var best: (String, Double)?
        for s in stations where abs(s.coordinate.latitude - c.latitude) < 0.3 && abs(s.coordinate.longitude - c.longitude) < 0.4 {
            let d = EnvironmentCanadaProvider.distanceKm(c, s.coordinate)
            if d < (best?.1 ?? .infinity) { best = (s.icao, d) }
        }
        guard let best, best.1 < zeroWeightKm else { return nil }
        return best
    }

    /// {hour epoch: °C} from IEM's MOS JSON (`data[]` rows with `ftime` in UTC and `tmp` in °F).
    static func parse(_ data: Data) -> [Int: Double] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = obj["data"] as? [[String: Any]] else { return [:] }
        let iso = ISO8601DateFormatter()
        var out: [Int: Double] = [:]
        for r in rows {
            guard let ft = r["ftime"] as? String, ft.count >= 13 else { continue }
            let f: Double
            if let v = r["tmp"] as? Double { f = v } else if let v = r["tmp"] as? Int { f = Double(v) } else { continue }
            guard f > -80, f < 140 else { continue }
            let stamp = String(ft.replacingOccurrences(of: " ", with: "T").prefix(13)) + ":00:00Z"
            guard let t = iso.date(from: stamp) else { continue }
            out[Int(t.timeIntervalSince1970)] = (f - 32) * 5 / 9
        }
        return out
    }

    /// Straight-line hourly values between steps no more than `maxGapHours` apart.
    static func fill(_ pts: [Int: Double], maxGapHours: Int) -> [Int: Double] {
        let keys = pts.keys.sorted()
        var out: [Int: Double] = [:]
        for (a, b) in zip(keys, keys.dropFirst()) {
            let gap = (b - a) / 3600
            guard gap >= 1, gap <= maxGapHours, let va = pts[a], let vb = pts[b] else { continue }
            for k in 0..<gap {
                out[a + k * 3600] = va + (vb - va) * Double(k) / Double(gap)
            }
        }
        if let last = keys.last { out[last] = pts[last] }
        return out
    }

    /// LAMP where it has the hour, else GFS MOS; hours from an hour ago to 72 h ahead.
    static func combine(lamp: [Int: Double], gfs: [Int: Double], now: Date) -> [NoaaMosForecast.Hour] {
        var all = fill(gfs, maxGapHours: 3)
        for (k, v) in fill(lamp, maxGapHours: 3) { all[k] = v }
        let lo = now.timeIntervalSince1970 - 3600
        let hi = now.timeIntervalSince1970 + 72 * 3600
        return all.keys.sorted().compactMap { k in
            let e = Double(k)
            guard e >= lo, e <= hi, let v = all[k] else { return nil }
            return NoaaMosForecast.Hour(epoch: e, temp: v)
        }
    }
}

/// Fetches NOAA's station forecasts from the Iowa Environmental Mesonet (free, no key).
public struct NoaaMosProvider: Sendable {
    private let loader: HTTPLoader
    public init(loader: @escaping HTTPLoader = defaultLoader) { self.loader = loader }

    public func forecast(near c: Coordinate, now: Date = Date()) async -> NoaaMosForecast? {
        guard let (icao, km) = NoaaMos.nearest(to: c) else { return nil }
        async let lamp = series(icao, model: "LAV")
        async let gfs = series(icao, model: "GFS")
        let hours = NoaaMos.combine(lamp: await lamp, gfs: await gfs, now: now)
        guard !hours.isEmpty else { return nil }
        return NoaaMosForecast(station: icao, distanceKm: km, hours: hours)
    }

    private func series(_ icao: String, model: String) async -> [Int: Double] {
        var parts = URLComponents(string: "https://mesonet.agron.iastate.edu/api/1/mos.json")!
        parts.queryItems = [URLQueryItem(name: "station", value: icao), URLQueryItem(name: "model", value: model)]
        guard let url = parts.url, let data = try? await fetch(url, loader: loader) else { return [:] }
        return NoaaMos.parse(data)
    }
}

public extension Forecast {
    /// Blends NOAA's station forecast into `hourly` (and today's now, highs and lows) with the
    /// weights in `NoaaMos.bandWeights`, tapered by distance to the airport.
    func applyingNoaaMos(_ mos: NoaaMosForecast?) -> Forecast {
        guard let mos, !mos.hours.isEmpty else { return self }
        let taper = NoaaMos.taper(distanceKm: mos.distanceKm)
        guard taper > 0 else { return self }
        let now = current.time.timeIntervalSince1970
        var out = self
        var from = -Double.infinity
        for band in NoaaMos.bandWeights {
            let to = now + band.upToHours * 3600
            let items = mos.hours.filter { $0.epoch > from && $0.epoch <= to }
            from = to
            let w = band.weight * taper
            guard w > 0.005, !items.isEmpty else { continue }
            out = out.applyingSupplement(items.map { ($0.epoch, $0.temp) }, weight: w, horizonHours: band.upToHours)
        }
        return out
    }
}

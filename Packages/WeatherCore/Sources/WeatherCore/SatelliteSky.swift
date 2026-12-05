import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the weather satellites saw over this spot in the last half hour: how much of a clear
/// sky's sunshine reached the ground. Open-Meteo serves it every 10-30 minutes (GOES-19 over the
/// Americas, MTG over Europe and Africa, Himawari over Asia and Oceania), 20-30 minutes late.
public struct SatelliteSky: Equatable, Codable, Sendable {
    /// End of the satellite step.
    public var time: Date
    /// Sunlight on the ground over a clear sky's (Ineichen, Linke turbidity 3).
    public var clearSkyIndex: Double
    /// Direct sun over a clear sky's, when the satellite gives it.
    public var directIndex: Double?
    /// Sun's height (°) in the middle of the step.
    public var sunElevation: Double

    public init(time: Date, clearSkyIndex: Double, directIndex: Double?, sunElevation: Double) {
        self.time = time
        self.clearSkyIndex = clearSkyIndex
        self.directIndex = directIndex
        self.sunElevation = sunElevation
    }

    // MARK: Scored settings (tools/score_satellite.py)

    /// Scored against METAR cloud reports at 80 airports on six continents (Jan, Apr, Jul and Oct
    /// 2026, sun at least 15° up, the satellite step 30 minutes before each report, thresholds fitted
    /// on half the airports and scored on the other half): the satellite called sunny / partly /
    /// cloudy right 71% of the time, the forecast 60%. Better at 74 of 80 airports and in every
    /// region (Europe 56 -> 71%, eastern North America 63 -> 71%, South Asia 66 -> 72%).
    public static let regions: Set<String> = ["na_east", "na_west", "europe_alps", "europe", "sw_asia",
                                              "east_asia", "oceania", "global"]
    /// Sky class edges on the clear-sky index: sunny at or above, cloudy below. The best split is
    /// nearly a single line: sun getting through (sunny) or not (cloudy). Even the forecast gets
    /// "partly cloudy" (scattered cloud) right only a quarter of the time.
    public static let clearAtOrAbove: Double = 0.92
    public static let cloudyBelow: Double = 0.90
    /// Within the sunny side, this much above `clearAtOrAbove` is fully clear (else mainly clear);
    /// within the cloudy side, this much below `cloudyBelow` is overcast (else mostly cloudy).
    static let clearMargin: Double = 0.08
    static let overcastMargin: Double = 0.30
    /// Low sun makes the index noisy: below this (°) the forecast keeps its sky.
    public static let minSunElevation: Double = 15
    /// Older than this, the reading is too stale to say what the sky is doing now.
    public static let maxAge: TimeInterval = 75 * 60

    /// An equivalent cloud cover (%) on the app's own sky edges (ModelBlend.skyCondition: 15, 30,
    /// 70, 88), so the three scored classes are kept exactly and split into five levels.
    var cloudCover: Double {
        let k = clearSkyIndex
        if k >= Self.clearAtOrAbove + Self.clearMargin { return 10 }
        if k >= Self.clearAtOrAbove { return 20 }
        if k >= Self.cloudyBelow { return 50 }
        if k >= Self.cloudyBelow - Self.overcastMargin { return 80 }
        return 95
    }

    /// The sky the satellite says, or nil when it can't say (sun too low).
    var condition: WeatherCondition? {
        guard sunElevation >= Self.minSunElevation else { return nil }
        return ModelBlend.skyCondition(cloudCover: cloudCover)
    }

    // MARK: Sun and clear sky (same formulas as the scorer and Android)

    /// The sun's height above the horizon (°), NOAA's simplified formulas.
    public static func sunElevation(at time: Date, latitude: Double, longitude: Double) -> Double {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.hour, .minute, .second], from: time)
        let doy = Double(cal.ordinality(of: .day, in: .year, for: time) ?? 1)
        let hour = Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60 + Double(c.second ?? 0) / 3600
        let g = 2 * Double.pi / 365 * (doy - 1 + (hour - 12) / 24)
        let eqt = 229.18 * (0.000075 + 0.001868 * cos(g) - 0.032077 * sin(g)
                            - 0.014615 * cos(2 * g) - 0.040849 * sin(2 * g))
        let decl = 0.006918 - 0.399912 * cos(g) + 0.070257 * sin(g) - 0.006758 * cos(2 * g)
            + 0.000907 * sin(2 * g) - 0.002697 * cos(3 * g) + 0.00148 * sin(3 * g)
        let tst = hour * 60 + eqt + 4 * longitude
        let ha = (tst / 4 - 180) * .pi / 180
        let la = latitude * .pi / 180
        let cz = sin(la) * sin(decl) + cos(la) * cos(decl) * cos(ha)
        return asin(max(-1, min(1, cz))) * 180 / .pi
    }

    /// (sunlight, direct sun) in W/m² under a clear sky, or nil with the sun below 2°.
    public static func clearSky(at time: Date, latitude: Double, longitude: Double,
                                elevation: Double) -> (ghi: Double, dni: Double)? {
        let e = sunElevation(at: time, latitude: latitude, longitude: longitude)
        guard e >= 2 else { return nil }
        let zDeg = 90 - e
        let cz = cos(zDeg * .pi / 180)
        let am = 1 / (cz + 0.50572 * pow(96.07995 - zDeg, -1.6364))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let doy = Double(cal.ordinality(of: .day, in: .year, for: time) ?? 1)
        let i0 = 1361 * (1 + 0.033 * cos(2 * .pi * doy / 365))
        let h = max(0, elevation)
        let fh1 = exp(-h / 8000), fh2 = exp(-h / 1250)
        let cg1 = 5.09e-5 * h + 0.868, cg2 = 3.92e-5 * h + 0.0387
        let tl = 3.0
        let ghi = cg1 * i0 * cz * exp(-cg2 * am * (fh1 + fh2 * (tl - 1)))
        let b = 0.664 + 0.163 / fh1
        let dni = min(b * i0 * exp(-0.09 * am * (tl - 1)), ghi / cz)
        return (ghi, dni)
    }
}

public struct SatelliteSkyProvider: Sendable {
    let loader: HTTPLoader

    public init(loader: @escaping HTTPLoader = defaultLoader) { self.loader = loader }

    /// Only asked where it's scored to help and the sun is up.
    public static func covers(_ c: Coordinate, at time: Date = Date()) -> Bool {
        SatelliteSky.regions.contains(BlendRegion.at(c).id) &&
            SatelliteSky.sunElevation(at: time, latitude: c.latitude, longitude: c.longitude) >= SatelliteSky.minSunElevation
    }

    public func latest(at c: Coordinate, now: Date = Date()) async -> SatelliteSky? {
        guard Self.covers(c, at: now) else { return nil }
        let r = c.rounded
        var components = URLComponents(string: "https://satellite-api.open-meteo.com/v1/archive")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(r.latitude)),
            URLQueryItem(name: "longitude", value: String(r.longitude)),
            URLQueryItem(name: "hourly", value: "shortwave_radiation,direct_normal_irradiance"),
            URLQueryItem(name: "models", value: "satellite_radiation_seamless"),
            URLQueryItem(name: "temporal_resolution", value: "native"),
            URLQueryItem(name: "timezone", value: "GMT"),
            URLQueryItem(name: "timeformat", value: "unixtime"),
            URLQueryItem(name: "past_days", value: "1"),
        ]
        guard let url = components.url, let data = try? await fetch(url, loader: loader) else { return nil }
        return Self.parse(data, at: c, now: now)
    }

    /// The newest step with sunlight in it, as indices against a clear sky.
    static func parse(_ data: Data, at c: Coordinate, now: Date) -> SatelliteSky? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hourly = root["hourly"] as? [String: Any],
              let times = (hourly["time"] as? [Any])?.compactMap({ ($0 as? NSNumber)?.doubleValue }) else { return nil }
        let ghi = (hourly["shortwave_radiation"] as? [Any]) ?? []
        let dni = (hourly["direct_normal_irradiance"] as? [Any]) ?? []
        let elevation = (root["elevation"] as? NSNumber)?.doubleValue ?? 0
        guard let i = times.indices.last(where: { idx in
            idx < ghi.count && ghi[idx] is NSNumber && times[idx] <= now.timeIntervalSince1970
        }) else { return nil }
        let end = Date(timeIntervalSince1970: times[i])
        guard now.timeIntervalSince(end) <= SatelliteSky.maxAge else { return nil }
        let step = i > 0 ? times[i] - times[i - 1] : 600
        let mid = end.addingTimeInterval(-step / 2)
        guard let g = (ghi[i] as? NSNumber)?.doubleValue,
              let cs = SatelliteSky.clearSky(at: mid, latitude: c.latitude, longitude: c.longitude,
                                             elevation: elevation), cs.ghi >= 20 else { return nil }
        let n = i < dni.count ? (dni[i] as? NSNumber)?.doubleValue : nil
        return SatelliteSky(time: end, clearSkyIndex: g / cs.ghi,
                            directIndex: n.flatMap { cs.dni > 20 ? $0 / cs.dni : nil },
                            sunElevation: SatelliteSky.sunElevation(at: mid, latitude: c.latitude, longitude: c.longitude))
    }
}

extension Forecast {
    /// By day, where no station within 10 km reports the sky, the satellite's view of how much sun
    /// is getting through sets "now"'s sky (sunny, partly cloudy, cloudy). Rain, snow, fog and
    /// storms are left alone: the satellite only says how cloudy it is. Runs after the radar and
    /// before family reports, so a report still wins. The first hour follows `current`.
    public func applyingSatelliteSky(_ sky: SatelliteSky?, now: Date = Date()) -> Forecast {
        guard let sky, current.isDay, let condition = sky.condition,
              now.timeIntervalSince(sky.time) <= SatelliteSky.maxAge,
              observation?.condition == nil, radar == nil,
              current.condition.isDrySky else { return self }
        var copy = self
        copy.current.condition = condition
        copy.observation?.conditionText = nil
        let minutes = max(0, Int((now.timeIntervalSince(sky.time) / 60).rounded()))
        copy.skySource = "the weather satellite, \(minutes) min ago"
        return copy
    }
}

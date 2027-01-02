import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the radar sees over one point right now.
public struct RadarNow: Equatable, Codable, Sendable {
    /// Rain rate, mm/h.
    public var rainMmPerHour: Double
    /// Snow rate, cm/h.
    public var snowCmPerHour: Double
    /// Time of the radar frame.
    public var time: Date

    public init(rainMmPerHour: Double, snowCmPerHour: Double, time: Date) {
        self.rainMmPerHour = rainMmPerHour
        self.snowCmPerHour = snowCmPerHour
        self.time = time
    }

    /// Below these the radar is reading noise.
    static let rainThreshold: Double = 0.1
    static let snowThreshold: Double = 0.05

    public var isSnowing: Bool { snowCmPerHour >= Self.snowThreshold }
    public var isRaining: Bool { rainMmPerHour >= Self.rainThreshold }
    public var isPrecipitating: Bool { isSnowing || isRaining }

    /// Snow wins when both show, as the radar splits mixed precipitation by temperature.
    public var condition: WeatherCondition? {
        if isSnowing { return .snow }
        if isRaining { return rainMmPerHour < 0.5 ? .drizzle : .rain }
        return nil
    }

    /// The mosaic's rain and snow layers both light up for the same echo (each is the echo read as
    /// rain, or as snow), and outside Canada the snow layer isn't split by temperature at all. So the
    /// type comes from here: rain at 3°C and above, snow at -2°C and below, and in between whatever
    /// the models' rain-or-snow vote says for this hour (`ModelBlend.precipitationType`, 97% right
    /// against ECCC observers), falling back to snow at or below 1°C when the models are split or dry.
    /// 26 Nov, 9:40 pm in Milton: 0° from a station 8 km away turned a 3.2 mm/h rain echo into
    /// "Heavy snow" while it was raining (Pearson and Hamilton reported rain at 1-2°).
    ///
    /// The thresholds are on the wet-bulb temperature when the humidity is known: falling snow cools
    /// to it, so in dry air snow reaches the ground well above 0°. 7 Dec, 4 pm in Milton: flurries at
    /// 3.8° with 64-79% humidity (wet-bulb about 1-1.5°), Pearson reporting snow showers at 3°, and the
    /// card said "Cloudy". Snow reported by a station or airport within 40 km (`snowNearby`) decides
    /// it when the wet-bulb is at or below `snowWetBulb`, ahead of the models, which type by their own
    /// (often warmer) temperatures.
    ///
    /// The rate comes from the matching layer: snow uses the snow layer's cm/h, not the rain
    /// layer's mm/h (3.2 mm/h of rain is about 1.7 cm/h of snow, not 3.2).
    public func typed(byTemperature celsius: Double?, humidity: Double? = nil, models: PrecipitationKind? = nil,
                      snowNearby: Bool = false) -> RadarNow {
        guard let t = celsius, isPrecipitating else { return self }
        let snow = Self.isSnow(temperature: t, humidity: humidity, models: models, snowNearby: snowNearby)
        var r = self
        if snow {
            r.snowCmPerHour = snowCmPerHour > 0 ? snowCmPerHour : rainMmPerHour
            r.rainMmPerHour = 0
        } else {
            r.rainMmPerHour = rainMmPerHour > 0 ? rainMmPerHour : snowCmPerHour
            r.snowCmPerHour = 0
        }
        return r
    }

    /// Snow reported nearby makes it snow here when the wet-bulb is at or below this (°C).
    public static let snowWetBulb: Double = 2.0

    /// Whether precipitation falling now is snow (see `typed`).
    public static func isSnow(temperature celsius: Double, humidity: Double?, models: PrecipitationKind?,
                              snowNearby: Bool = false) -> Bool {
        let t = ModelBlend.wetBulbCelsius(temperature: celsius, humidity: humidity)
        if t >= 3 { return false }
        if t <= -2 { return true }
        if snowNearby, t <= snowWetBulb { return true }
        if models == .rain { return false }
        if models == .snow { return true }
        return t <= (humidity != nil ? 1.3 : 1.0)
    }

    /// "Light snow", "Moderate rain", using Environment Canada's rate bands.
    public var description: String? {
        if isSnowing { return Self.snowDescription(cmPerHour: snowCmPerHour) }
        if isRaining {
            let r = rainMmPerHour
            return (r < 2.5 ? "Light" : r < 7.6 ? "Moderate" : "Heavy") + " rain"
        }
        return nil
    }
}

/// "Flurries" below 0.2 cm/h, then "Light snow", "Moderate snow", "Heavy snow" (Environment
/// Canada's bands).
public extension RadarNow {
    static let flurriesRate: Double = 0.2
    static func snowDescription(cmPerHour s: Double) -> String {
        s < flurriesRate ? "Flurries" : (s < 0.5 ? "Light" : s < 1 ? "Moderate" : "Heavy") + " snow"
    }
}

/// Environment Canada's North American 1 km radar mosaic (MSC GeoMet WMS, Open Government Licence).
/// Covers Canada and the US; elsewhere it returns nothing useful and is ignored.
public struct ECCCRadarProvider: Sendable {
    public typealias DataLoader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private let loader: DataLoader
    /// Older frames are ignored; GeoMet publishes every 6 minutes.
    let maxAge: TimeInterval = 30 * 60

    public init(loader: @escaping DataLoader = { try await URLSession.shared.data(for: $0) }) {
        self.loader = loader
    }

    public func now(at coordinate: Coordinate) async throws -> RadarNow? {
        async let rain = neighbourhood("RADAR_1KM_RRAI", at: coordinate)
        async let snow = neighbourhood("RADAR_1KM_RSNO", at: coordinate)
        let (r, s) = try await (rain, snow)
        guard let time = [r?.time, s?.time].compactMap({ $0 }).max(),
              Date().timeIntervalSince(time) < maxAge else { return nil }
        return RadarNow(rainMmPerHour: r?.value ?? 0, snowCmPerHour: s?.value ?? 0, time: time)
    }

    /// About 2 km apart: wider than one 1 km pixel, narrower than any real band of rain or snow.
    static let neighbourOffsetKm = 2.0

    /// The spot plus four points about 2 km north, south, east and west of it.
    static func neighbourhoodPoints(around c: Coordinate) -> [Coordinate] {
        let dLat = neighbourOffsetKm / 111.0
        let dLon = neighbourOffsetKm / (111.0 * max(0.2, cos(c.latitude * .pi / 180)))
        return [c,
                Coordinate(latitude: c.latitude + dLat, longitude: c.longitude),
                Coordinate(latitude: c.latitude - dLat, longitude: c.longitude),
                Coordinate(latitude: c.latitude, longitude: c.longitude + dLon),
                Coordinate(latitude: c.latitude, longitude: c.longitude - dLon)]
    }

    /// The median of the five points' readings. One bright pixel over the spot (ground clutter
    /// from a tower, a hill or the escarpment, which shows up most on cold, clear nights) is
    /// outvoted by its dry neighbours, while real rain or snow covers all five and still counts.
    static func median(_ values: [Double]) -> Double {
        let v = values.sorted()
        guard !v.isEmpty else { return 0 }
        return v.count % 2 == 1 ? v[v.count / 2] : (v[v.count / 2 - 1] + v[v.count / 2]) / 2
    }

    private func neighbourhood(_ layer: String, at coordinate: Coordinate) async throws -> (value: Double, time: Date)? {
        let points = Self.neighbourhoodPoints(around: coordinate)
        let readings = try await withThrowingTaskGroup(of: (Int, (value: Double, time: Date)?).self) { group in
            for (i, p) in points.enumerated() {
                group.addTask {
                    return (i, try? await self.sample(layer, at: p))
                }
            }
            var out: [Int: (value: Double, time: Date)] = [:]
            for try await (i, r) in group { if let r { out[i] = r } }
            return out
        }
        guard let anchor = readings[0] ?? readings.values.max(by: { $0.time < $1.time }) else { return nil }
        // Only neighbours from the same frame vote.
        let sameFrame = readings.values.filter { abs($0.time.timeIntervalSince(anchor.time)) < 60 }.map(\.value)
        if readings[0] == nil && sameFrame.count < 3 { return nil }
        guard sameFrame.count >= 3 else { return anchor }
        return (Self.median(sameFrame), anchor.time)
    }

    /// Environment Canada's North American 1 km mosaic covers Canada and the continental US/Alaska.
    public static func covers(_ c: Coordinate) -> Bool {
        (24...70).contains(c.latitude) && (-168 ... -50).contains(c.longitude)
    }

    /// One layer's reading at one point: rain in mm/h (RADAR_1KM_RRAI) or snow in cm/h (RADAR_1KM_RSNO).
    public func reading(_ layer: String, at coordinate: Coordinate) async throws -> (value: Double, time: Date)? {
        try await sample(layer, at: coordinate)
    }

    private func sample(_ layer: String, at coordinate: Coordinate) async throws -> (value: Double, time: Date)? {
        let (data, response) = try await loader(URLRequest(url: Self.url(layer: layer, at: coordinate), timeoutInterval: 15))
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ForecastError.httpStatus(http.statusCode)
        }
        return try Self.parse(data)
    }

    static func url(layer: String, at coordinate: Coordinate) -> URL {
        let c = coordinate.rounded
        let d = 0.01
        // WMS 1.3.0 with EPSG:4326 takes the box as lat,lon order. The 3x3 image's middle pixel is the point.
        let bbox = [c.latitude - d, c.longitude - d, c.latitude + d, c.longitude + d]
            .map { String(format: "%.4f", $0) }.joined(separator: ",")
        var comps = URLComponents(string: "https://geo.weather.gc.ca/geomet")!
        comps.queryItems = [
            URLQueryItem(name: "service", value: "WMS"),
            URLQueryItem(name: "version", value: "1.3.0"),
            URLQueryItem(name: "request", value: "GetFeatureInfo"),
            URLQueryItem(name: "layers", value: layer),
            URLQueryItem(name: "query_layers", value: layer),
            URLQueryItem(name: "crs", value: "EPSG:4326"),
            URLQueryItem(name: "bbox", value: bbox),
            URLQueryItem(name: "width", value: "3"),
            URLQueryItem(name: "height", value: "3"),
            URLQueryItem(name: "i", value: "1"),
            URLQueryItem(name: "j", value: "1"),
            URLQueryItem(name: "info_format", value: "application/json"),
        ]
        return comps.url!
    }

    static func parse(_ data: Data) throws -> (value: Double, time: Date)? {
        struct Collection: Decodable { let features: [Feature] }
        struct Feature: Decodable { let properties: Properties }
        struct Properties: Decodable {
            let value: Double?
            let time: String?
            let classification: String?
            enum CodingKeys: String, CodingKey {
                case value, time
                case classification = "class"
            }
        }
        guard let p = try JSONDecoder().decode(Collection.self, from: data).features.first?.properties,
              let time = p.time.flatMap(EnvironmentCanadaProvider.parseDate) else { return nil }
        if p.classification?.caseInsensitiveCompare("Undetected") == .orderedSame {
            return (0, time)
        }
        return (p.value ?? 0, time)
    }
}

public extension Forecast {
    /// Radar rain lighter than this (mm/h) is overruled by dry local rain gauges.
    static let gaugeVetoRate: Double = 1.0

    /// The models' rain-or-snow call for the hour holding `time`, when that hour has rain or snow in it.
    func modelPrecipitationKind(at time: Date) -> PrecipitationKind? {
        guard let h = hourly.last(where: { $0.time <= time }), time.timeIntervalSince(h.time) < 3600,
              (h.rain ?? 0) > 0 || (h.snowfall ?? 0) > 0 else { return nil }
        return h.precipitationKind
    }

    /// A station's rain this far away or more loses to a dry radar over the spot itself (27 Nov, 3 am:
    /// "Light Rain" from Campbellville 8 km away on the Now card, while the radar over Milton was dry
    /// and Next 2 hours said "Rain starting in about 55 min"). Drizzle stays: radar often misses it.
    static let radarBeatsStationKm: Double = 3

    var skyStationBeyondRadarReach: Bool {
        guard let o = observation, current.condition != .drizzle, current.condition != .freezingDrizzle else { return false }
        let km = o.skyStationName == nil ? o.distanceKm : o.skyDistanceKm
        return (km ?? 0) >= Self.radarBeatsStationKm
    }

    /// Drizzle in damp air: radar beams pass over the low cloud it falls from, so a dry radar
    /// doesn't overrule it (27 Nov, 10:36 am in Milton: drizzling, radar dry, card "Overcast").
    var drizzleRadarCantSee: Bool {
        guard current.condition == .drizzle || current.condition == .freezingDrizzle else { return false }
        return (current.humidity ?? 0) >= Self.drizzleHumidity || observation?.nearbyDrizzleStation != nil
    }

    /// How far the station reporting rain is, when the sky comes from a station.
    var stationRainKm: Double? {
        guard let o = observation else { return nil }
        return o.skyStationName == nil ? o.distanceKm : o.skyDistanceKm
    }

    /// In saturated air, a station this close (km) reporting rain under a dry radar means drizzle here.
    static let stationRainUnderDryRadarKm: Double = 25

    /// In cold air (wet-bulb below 1°), a sky station this close (km) reporting snow keeps it under a
    /// dry radar: light lake-effect flurries fall from cloud below the beam.
    static let stationSnowUnderDryRadarKm: Double = 10

    /// In air this damp (%), a light radar echo (0.1-0.5 mm/h) is reaching the ground.
    static let dampEchoHumidity: Double = 90

    /// A station or airport within 40 km reported snow in the last 90 minutes.
    var snowReportedNearby: Bool { !(observation?.nearbySnowStations ?? []).isEmpty }

    /// Air this damp (%) under low cloud can drizzle.
    static let drizzleHumidity: Double = 88

    /// When the radar shows rain or snow falling here now, say so even if the model or a
    /// distant station says cloudy. A dry radar changes nothing: it can miss very light snow.
    func applyingRadar(_ radar: RadarNow?) -> Forecast {
        let rawRadarRain = radar?.rainMmPerHour ?? 0
        guard let radar = radar?.typed(byTemperature: current.temperature,
                                       humidity: current.humidity,
                                       models: modelPrecipitationKind(at: current.time),
                                       snowNearby: snowReportedNearby) else { return self }
        let wetBulb = ModelBlend.wetBulbCelsius(temperature: current.temperature, humidity: current.humidity)
        // Virga guard: in dry surface air, weak overhead radar (< 1.0 mm/h) evaporates before
        // reaching the ground, and below 0.5 mm/h it can be clutter. In saturated air (RH >= 90%)
        // or when nearby surface stations already report rain, light echoes reach the ground.
        // Flurries in sub-saturated air (e.g. 3-5°C, RH 60-75%, wet-bulb ~1°C) stay snow and
        // are only suppressed in very dry air (< 55% RH) or weak clear-sky clutter, and never when
        // snow is reported nearby (7 Dec, 4 pm in Milton: flurries dropped as evaporating rain).
        let damp = (current.humidity ?? 0) >= Self.dampEchoHumidity
        let groundConfirmed = !rainReportsHere.isEmpty
            || observation?.nearbyDrizzleStation != nil
        if !(groundConfirmed && radar.rainMmPerHour >= 0.2) {
            if !radar.isSnowing, current.temperature >= 3, !damp, (radar.rainMmPerHour < 0.5 || (rawRadarRain < 0.5)) {
                if radar.isPrecipitating { return self }
            }
            if radar.isSnowing, !groundConfirmed, snowReportsHere.isEmpty {
                let modelsWet = (modelWetShareNow ?? 0) >= Self.modelsWetDrizzleShare
                let minRate = Self.snowEchoMinRate(humidity: current.humidity, condition: current.condition,
                                                   snowNearby: false, modelsWet: modelsWet)
                if radar.snowCmPerHour < minRate || (radar.snowCmPerHour < RadarNow.flurriesRate && !modelsWet) {
                    return self
                }
            }
            if let rh = current.humidity, radar.isRaining, !radar.isSnowing, current.temperature > 1,
               (observation?.rainLastHourMm ?? 0) < 0.1,
               (rh < 80 && radar.rainMmPerHour < 1.0) || (!damp && radar.rainMmPerHour < 0.5) {
                return self
            }
        }
        guard let condition = radar.condition else {
            // Dry radar overhead, yet precipitation from a station far away or the model.
            // Local snow stays (radar can miss very light flurries), while distant/model snow is
            // cleared when wet-bulb is warm or both surface air and hourly models are dry.
            let notLocalSky = !(observation?.skyIsLocal ?? false) || skyStationBeyondRadarReach
            let clearDistantRain = current.temperature > 1 && current.condition.isRainLike && notLocalSky && !drizzleRadarCantSee
            let isSnowCondition = current.condition.isPrecipitation && !current.condition.isRainLike
            let drySunnyAir = (current.humidity ?? 100) < 75 && modelPrecipitationKind(at: current.time) == nil
            let minorityModelSnow = snowReportsHere.isEmpty && (modelWetShareNow ?? 0) < Self.modelsWetDrizzleShare
            // 25 Dec, 6-9 am in Milton: Campbellville (6 km) reported light snow, the radar was dry and the
            // models had none, and it was flurrying (Saad). Shallow lake-effect flurries sit under the
            // beam, so in cold air a sky station within 10 km reporting snow stays.
            let closeStationSnowInCold = (stationRainKm ?? .infinity) <= Self.stationSnowUnderDryRadarKm && wetBulb < 1.0
            let clearDistantSnow = isSnowCondition && notLocalSky && !closeStationSnowInCold
                && (wetBulb >= 2.0 || drySunnyAir || minorityModelSnow)
            guard clearDistantRain || clearDistantSnow else { return self }
            var copy = self
            // 27 Nov, 7:48 pm in Mississauga: Pearson (9 km) reported light rain, the air was at 92%,
            // the radar was dry and it drizzled. In saturated air a nearby station's rain is drizzle
            // falling below the radar beam, not rain from somewhere else.
            if clearDistantRain, let km = stationRainKm, km <= Self.stationRainUnderDryRadarKm,
               (current.humidity ?? 0) >= Self.dampEchoHumidity {
                let name = WeatherFormat.plainStationName(observation?.skyStationName ?? observation?.stationName ?? "")
                copy.current.condition = .drizzle
                copy.observation?.conditionText = "Drizzle"
                copy.skySource = "light rain reported at \(name), \(WeatherFormat.roughDistance(km)) away (radar can't see drizzle)"
                return copy
            }
            let modelDrySky = hourly.last(where: { $0.time <= current.time })?.condition
            copy.current.condition = (clearDistantSnow && modelDrySky?.isDrySky == true) ? modelDrySky! : .overcast
            copy.observation?.conditionText = nil
            copy.skySource = "radar over this spot (dry)"
            return copy
        }
        // A light rain echo over dry rain gauges next door is rain aloft that isn't reaching the
        // ground. Snow and heavier rain still count.
        if observation?.gaugesSayDry == true, !radar.isSnowing, radar.rainMmPerHour < Self.gaugeVetoRate {
            return self
        }
        var copy = self
        copy.current.condition = condition
        copy.observation?.conditionText = radar.description
        copy.radar = radar
        copy.skySource = "radar over this spot"
        if flurriesOnlyPossible(radar) {
            copy.observation?.conditionText = Self.flurriesPossibleText
            copy.skySource = "a faint radar echo over this spot, with no model snowing this hour"
        }
        return copy
    }

    /// A snow echo fainter than this (cm/h) is the lightest level the radar shows.
    static let faintSnowRate: Double = 0.25

    static let flurriesPossibleText = "Flurries possible"

    /// The lightest snow echo, while every model is dry this hour and nothing within
    /// `Observation.localRadiusKm` reports snow, is a coin flip: "Flurries possible", not "Flurries".
    /// 1 Jan 2027 in Milton: "Flurries" at 7:43 pm and (Apple TV) 9:22 pm from 0.1-0.24 cm/h echoes
    /// while it was dry (Saad). Scored at 21 US airports over the winters 2024-25, 2025-26 and Dec 2026
    /// (tools/score_faint_echo.py, NEXRAD 10-20 dBZ new within 30 min): a METAR reported snow for 42%
    /// of those echoes when no model had any (n=367), against 79% when some models had it and 97% when
    /// half or more did. Dropping them would miss the real half (25 Dec, 10:50 am: real flurries).
    func flurriesOnlyPossible(_ radar: RadarNow) -> Bool {
        guard radar.isSnowing, radar.snowCmPerHour < Self.faintSnowRate,
              let share = modelWetShareNow, share == 0 else { return false }
        if !rainReportsHere.isEmpty || observation?.nearbyDrizzleStation != nil { return false }
        return !snowReportedClose
    }

    /// A station or airport within `Observation.localRadiusKm` reports snow.
    var snowReportedClose: Bool {
        guard let o = observation, let snow = o.nearbySnowStations, !snow.isEmpty else { return false }
        let km = (o.stationReports ?? []).filter { snow.contains($0.name) }.map(\.distanceKm).min()
        return (km ?? .infinity) <= Observation.localRadiusKm
    }

    /// The Now card hedges its flurries (`flurriesOnlyPossible`).
    var showsFlurriesPossible: Bool { observation?.conditionText == Self.flurriesPossibleText }
}

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Free, keyless station observations and alerts outside Canada:
// US National Weather Service, Germany's DWD via Bright Sky, and airport METARs worldwide.

public typealias HTTPLoader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

public let defaultLoader: HTTPLoader = { try await URLSession.shared.data(for: $0) }

/// NWS asks every client to identify itself.
let userAgent = "KhanWeather/0.1 (github.com/skhan85/Khan-Weather)"

func fetch(_ url: URL, loader: HTTPLoader, accept: String? = nil) async throws -> Data {
    var request = URLRequest(url: url, timeoutInterval: 15)
    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
    let (data, response) = try await loader(request)
    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
        throw ForecastError.httpStatus(http.statusCode)
    }
    return data
}

/// Rough boxes to decide which national services to ask. Overlap is fine; each returns nil when it has nothing.
enum Region {
    static func inUS(_ c: Coordinate) -> Bool {
        (24...50).contains(c.latitude) && (-125 ... -66).contains(c.longitude)      // lower 48
            || (51...72).contains(c.latitude) && (-170 ... -129).contains(c.longitude) // Alaska
            || (18...23).contains(c.latitude) && (-161 ... -154).contains(c.longitude) // Hawaii
    }
    static func inGermany(_ c: Coordinate) -> Bool {
        (47.2...55.1).contains(c.latitude) && (5.8...15.1).contains(c.longitude)
    }
    static func inCanada(_ c: Coordinate) -> Bool {
        (41.6...84).contains(c.latitude) && (-141 ... -52).contains(c.longitude)
    }
    static func inEuropeNational(_ c: Coordinate) -> Bool {
        ((45.7...70.1).contains(c.latitude) && (2.5...31.6).contains(c.longitude) && !inGermany(c)) ||
        ((51.3...55.5).contains(c.latitude) && (-10.7 ... -5.9).contains(c.longitude))
    }
    static func inJapan(_ c: Coordinate) -> Bool {
        (24.0...46.0).contains(c.latitude) && (122.0...146.0).contains(c.longitude)
    }
    static func inAustralia(_ c: Coordinate) -> Bool {
        (-44.0 ... -10.0).contains(c.latitude) && (112.0...154.0).contains(c.longitude)
    }
    static func inSingapore(_ c: Coordinate) -> Bool {
        (1.15...1.50).contains(c.latitude) && (103.6...104.1).contains(c.longitude)
    }
    static func inRelayOfficial(_ c: Coordinate) -> Bool {
        inEuropeNational(c) || inJapan(c) || inAustralia(c) || inSingapore(c)
    }
}

extension WeatherCondition {
    /// From words like "Light Rain and Fog/Mist" or "Mostly Cloudy".
    init?(text: String?) {
        guard let t = text?.lowercased(), !t.isEmpty else { return nil }
        if t.contains("thunder") { self = .thunderstorm }
        else if t.contains("freezing rain") { self = .freezingRain }
        else if t.contains("freezing drizzle") { self = .freezingDrizzle }
        else if t.contains("snow") || t.contains("sleet") { self = .snow }
        else if t.contains("drizzle") { self = .drizzle }
        else if t.contains("shower") { self = .rainShowers }
        else if t.contains("rain") { self = .rain }
        else if t.contains("fog") || t.contains("mist") || t.contains("haze") { self = .fog }
        else if t.contains("mostly cloudy") || t.contains("considerable cloud") { self = .mostlyCloudy }
        else if t.contains("overcast") || t == "cloudy" { self = .overcast }
        else if t.contains("partly") || t.contains("cloud") { self = .partlyCloudy }
        else if t.contains("clear") || t.contains("sunny") || t.contains("fair") { self = .clear }
        else { return nil }
    }

    /// From METAR present weather ("-RA BR") and cloud cover ("OVC").
    init?(metarWeather wx: String?, cover: String?) {
        let w = wx ?? ""
        if w.contains("TS") { self = .thunderstorm }
        else if w.contains("FZRA") { self = .freezingRain }
        else if w.contains("FZDZ") { self = .freezingDrizzle }
        else if w.contains("SN") || w.contains("SG") || w.contains("PL") { self = .snow }
        else if w.contains("SHRA") { self = .rainShowers }
        else if w.contains("RA") { self = .rain }
        else if w.contains("DZ") { self = .drizzle }
        else if w.contains("FG") || w.contains("BR") || w.contains("HZ") { self = .fog }
        else {
            switch cover?.uppercased() {
            case "SKC", "CLR", "CAVOK", "NSC", "NCD": self = .clear
            case "FEW": self = .mainlyClear
            case "SCT": self = .partlyCloudy
            case "BKN": self = .mostlyCloudy
            case "OVC", "OVX": self = .overcast
            default: return nil
            }
        }
    }
}

/// Relative humidity (%) from temperature and dew point, Magnus formula.
func relativeHumidity(temperature t: Double, dewPoint td: Double) -> Double {
    let a = 17.625, b = 243.04
    return min(100, max(0, 100 * exp(a * td / (b + td) - a * t / (b + t))))
}

// MARK: - US: National Weather Service

public struct NWSObservationProvider: ObservationProvider {
    public let attribution = "Observations: US National Weather Service"
    private let loader: HTTPLoader
    /// Stations farther than this are skipped.
    let maxDistanceKm: Double = Observation.neighbourMaxKm
    let maxAge: TimeInterval = 2 * 3600

    public init(loader: @escaping HTTPLoader = defaultLoader) { self.loader = loader }

    public func observation(near coordinate: Coordinate) async throws -> Observation? {
        guard Region.inUS(coordinate) else { return nil }
        let c = coordinate.rounded
        let points = try await fetch(URL(string: "https://api.weather.gov/points/\(c.latitude),\(c.longitude)")!,
                                     loader: loader, accept: "application/geo+json")
        guard let stationsURL = try Self.stationsURL(points) else { return nil }
        let stations = try Self.parseStations(try await fetch(stationsURL, loader: loader, accept: "application/geo+json"),
                                              near: coordinate, maxDistanceKm: maxDistanceKm)
        // Nearest first; small airports sometimes go quiet, so try a few.
        for station in stations.prefix(3) {
            let url = URL(string: "https://api.weather.gov/stations/\(station.id)/observations/latest")!
            guard let data = try? await fetch(url, loader: loader, accept: "application/geo+json"),
                  let obs = try? Self.parseObservation(data, station: station, now: Date(), maxAge: maxAge) else { continue }
            return obs
        }
        return nil
    }

    struct Station { let id: String; let name: String; let distanceKm: Double; var coordinate: Coordinate? = nil }

    static func stationsURL(_ data: Data) throws -> URL? {
        struct R: Decodable { struct P: Decodable { let observationStations: String? }; let properties: P }
        return try JSONDecoder().decode(R.self, from: data).properties.observationStations.flatMap(URL.init(string:))
    }

    static func parseStations(_ data: Data, near c: Coordinate, maxDistanceKm: Double) throws -> [Station] {
        struct R: Decodable {
            struct F: Decodable {
                struct G: Decodable { let coordinates: [Double] }
                struct P: Decodable { let stationIdentifier: String; let name: String }
                let geometry: G?
                let properties: P
            }
            let features: [F]
        }
        return try JSONDecoder().decode(R.self, from: data).features.compactMap { f in
            guard let g = f.geometry, g.coordinates.count >= 2 else { return nil }
            let at = Coordinate(latitude: g.coordinates[1], longitude: g.coordinates[0])
            let d = EnvironmentCanadaProvider.distanceKm(c, at)
            return d <= maxDistanceKm ? Station(id: f.properties.stationIdentifier, name: f.properties.name, distanceKm: d,
                                                coordinate: at) : nil
        }.sorted { $0.distanceKm < $1.distanceKm }
    }

    static func parseObservation(_ data: Data, station: Station, now: Date, maxAge: TimeInterval) throws -> Observation? {
        struct Q: Decodable { let value: Double? }
        struct R: Decodable {
            struct P: Decodable {
                let timestamp: String?
                let textDescription: String?
                let temperature: Q?
                let dewpoint: Q?
                let windSpeed: Q?
                let windDirection: Q?
                let relativeHumidity: Q?
            }
            let properties: P
        }
        let p = try JSONDecoder().decode(R.self, from: data).properties
        guard let t = p.temperature?.value,
              let time = p.timestamp.flatMap(EnvironmentCanadaProvider.parseDate),
              now.timeIntervalSince(time) < maxAge else { return nil }
        var humidity = p.relativeHumidity?.value
        if humidity == nil, let td = p.dewpoint?.value { humidity = relativeHumidity(temperature: t, dewPoint: td) }
        var o = Observation(stationName: station.name, observedAt: time, temperature: t, humidity: humidity,
                            windSpeed: p.windSpeed?.value, windDirection: p.windDirection?.value,
                            condition: WeatherCondition(text: p.textDescription),
                            conditionText: (p.textDescription?.isEmpty ?? true) ? nil : p.textDescription,
                            distanceKm: station.distanceKm)
        o.dataProvider = "NWS"
        o.stationCoordinate = station.coordinate
        return o
    }
}

public struct NWSAlertProvider: AlertProvider {
    private let loader: HTTPLoader
    public init(loader: @escaping HTTPLoader = defaultLoader) { self.loader = loader }

    public func alerts(near coordinate: Coordinate) async throws -> [WeatherAlert] {
        guard Region.inUS(coordinate) else { return [] }
        let c = coordinate.rounded
        let url = URL(string: "https://api.weather.gov/alerts/active?point=\(c.latitude),\(c.longitude)")!
        return try Self.parse(try await fetch(url, loader: loader, accept: "application/geo+json"), now: Date())
    }

    static func parse(_ data: Data, now: Date) throws -> [WeatherAlert] {
        struct R: Decodable {
            struct F: Decodable {
                struct P: Decodable {
                    let id: String?
                    let event: String?
                    let severity: String?
                    let headline: String?
                    let description: String?
                    let instruction: String?
                    let areaDesc: String?
                    let effective: String?
                    let expires: String?
                    let ends: String?
                    let status: String?
                    let messageType: String?
                }
                let properties: P
            }
            let features: [F]
        }
        return try JSONDecoder().decode(R.self, from: data).features.compactMap { f in
            let p = f.properties
            guard p.status == nil || p.status == "Actual", p.messageType != "Cancel" else { return nil }
            let ends = p.ends.flatMap(EnvironmentCanadaProvider.parseDate)
            let expires = p.expires.flatMap(EnvironmentCanadaProvider.parseDate)
            if let end = ends ?? expires, end <= now { return nil }
            let event = p.event ?? "Weather alert"
            let lower = event.lowercased()
            let kind: WeatherAlert.Kind = lower.contains("warning") ? .warning : lower.contains("watch") ? .watch
                : lower.contains("advisory") ? .advisory : lower.contains("statement") ? .statement : .other
            let risk: WeatherAlert.Risk
            switch p.severity {
            case "Extreme": risk = .red
            case "Severe": risk = .orange
            case "Moderate", "Minor": risk = .yellow
            default: risk = .unknown
            }
            var text = p.description ?? p.headline ?? ""
            if let i = p.instruction, !i.isEmpty { text += "\n\n" + i }
            return WeatherAlert(id: p.id ?? UUID().uuidString, title: event, kind: kind, risk: risk, text: text,
                                area: p.areaDesc, issuedAt: p.effective.flatMap(EnvironmentCanadaProvider.parseDate),
                                expiresAt: expires, eventEndsAt: ends, source: "US National Weather Service")
        }.sorted { $0.kind < $1.kind }
    }
}

// MARK: - Germany: DWD via Bright Sky

public struct BrightSkyProvider: ObservationProvider {
    public let attribution = "Observations: Deutscher Wetterdienst via Bright Sky"
    private let loader: HTTPLoader
    let maxAge: TimeInterval = 2 * 3600

    public init(loader: @escaping HTTPLoader = defaultLoader) { self.loader = loader }

    public func observation(near coordinate: Coordinate) async throws -> Observation? {
        guard Region.inGermany(coordinate) else { return nil }
        let c = coordinate.rounded
        let url = URL(string: "https://api.brightsky.dev/current_weather?lat=\(c.latitude)&lon=\(c.longitude)")!
        return try Self.parse(try await fetch(url, loader: loader), now: Date(), maxAge: maxAge)
    }

    static func parse(_ data: Data, now: Date, maxAge: TimeInterval) throws -> Observation? {
        struct R: Decodable {
            struct W: Decodable {
                let timestamp: String?
                let temperature: Double?
                let relative_humidity: Double?
                let wind_speed_10: Double?
                let wind_direction_10: Double?
                let condition: String?
                let icon: String?
                let source_id: Int?
            }
            struct S: Decodable { let id: Int?; let station_name: String?; let distance: Double?; let lat: Double?; let lon: Double? }
            let weather: W
            let sources: [S]?
        }
        let r = try JSONDecoder().decode(R.self, from: data)
        let w = r.weather
        guard let t = w.temperature, let time = w.timestamp.flatMap(EnvironmentCanadaProvider.parseDate),
              now.timeIntervalSince(time) < maxAge else { return nil }
        let source = r.sources?.first { $0.id == w.source_id } ?? r.sources?.first
        let condition: WeatherCondition?
        switch w.condition {
        case "rain": condition = .rain
        case "sleet", "snow", "hail": condition = .snow
        case "thunderstorm": condition = .thunderstorm
        case "fog": condition = .fog
        default:
            switch w.icon {
            case "clear-day", "clear-night": condition = .clear
            case "partly-cloudy-day", "partly-cloudy-night": condition = .partlyCloudy
            case "cloudy": condition = .overcast
            default: condition = nil
            }
        }
        var o = Observation(stationName: source?.station_name ?? "DWD station", observedAt: time, temperature: t,
                            humidity: w.relative_humidity, windSpeed: w.wind_speed_10, windDirection: w.wind_direction_10,
                            condition: condition, distanceKm: source?.distance.map { $0 / 1000 })
        o.dataProvider = "DWD"
        if let lat = source?.lat, let lon = source?.lon { o.stationCoordinate = Coordinate(latitude: lat, longitude: lon) }
        return o
    }
}

public struct BrightSkyAlertProvider: AlertProvider {
    private let loader: HTTPLoader
    public init(loader: @escaping HTTPLoader = defaultLoader) { self.loader = loader }

    public func alerts(near coordinate: Coordinate) async throws -> [WeatherAlert] {
        guard Region.inGermany(coordinate) else { return [] }
        let c = coordinate.rounded
        let url = URL(string: "https://api.brightsky.dev/alerts?lat=\(c.latitude)&lon=\(c.longitude)")!
        return try Self.parse(try await fetch(url, loader: loader), now: Date())
    }

    static func parse(_ data: Data, now: Date) throws -> [WeatherAlert] {
        struct R: Decodable {
            struct A: Decodable {
                let id: Int?
                let alert_id: String?
                let event_en: String?
                let headline_en: String?
                let description_en: String?
                let instruction_en: String?
                let severity: String?
                let effective: String?
                let onset: String?
                let expires: String?
            }
            let alerts: [A]
        }
        return try JSONDecoder().decode(R.self, from: data).alerts.compactMap { a in
            let expires = a.expires.flatMap(EnvironmentCanadaProvider.parseDate)
            if let expires, expires <= now { return nil }
            let event = a.event_en ?? a.headline_en ?? "Weather warning"
            let risk: WeatherAlert.Risk
            switch a.severity {
            case "extreme": risk = .red
            case "severe": risk = .orange
            case "moderate", "minor": risk = .yellow
            default: risk = .unknown
            }
            var text = a.description_en ?? ""
            if let i = a.instruction_en, !i.isEmpty { text += "\n\n" + i }
            return WeatherAlert(id: a.alert_id ?? String(a.id ?? 0),
                                title: event.prefix(1).uppercased() + event.dropFirst(),
                                kind: .warning, risk: risk, text: text,
                                issuedAt: a.effective.flatMap(EnvironmentCanadaProvider.parseDate),
                                expiresAt: expires, source: "Deutscher Wetterdienst")
        }
    }
}

// MARK: - Worldwide: airport METARs

public struct METARProvider: ObservationProvider {
    public let attribution = "Airport observations: NOAA Aviation Weather Center"
    private let loader: HTTPLoader
    let maxDistanceKm: Double = Observation.neighbourMaxKm
    let skyMaxDistanceKm: Double = Observation.skyFallbackMaxKm
    let maxAge: TimeInterval = 3 * 3600

    public struct SkyFallback: Equatable, Sendable {
        public let condition: WeatherCondition
        public let conditionText: String?
        public let stationName: String
        public let distanceKm: Double
        public let observedAt: Date
    }

    public init(loader: @escaping HTTPLoader = defaultLoader) { self.loader = loader }

    public func observation(near coordinate: Coordinate) async throws -> Observation? {
        try await observationAndSky(near: coordinate).observation
    }

    func observationAndSky(near coordinate: Coordinate) async throws -> (observation: Observation?, skyFallback: SkyFallback?) {
        let c = coordinate.rounded
        let d = 0.75
        let bbox = [c.latitude - d, c.longitude - d * 1.5, c.latitude + d, c.longitude + d * 1.5]
            .map { String(format: "%.3f", $0) }.joined(separator: ",")
        let url = URL(string: "https://aviationweather.gov/api/data/metar?bbox=\(bbox)&format=json")!
        let data = try await fetch(url, loader: loader)
        let now = Date()
        let obs = try Self.parse(data, near: coordinate, now: now, maxDistanceKm: maxDistanceKm, maxAge: maxAge)
        let sky = (obs?.condition == nil)
            ? (try? Self.parseSkyFallback(data, near: coordinate, now: now, minDistanceKm: 40,
                                           maxDistanceKm: skyMaxDistanceKm, maxAge: maxAge))
            : nil
        return (obs, sky)
    }

    static func parseSkyFallback(_ data: Data, near c: Coordinate, now: Date,
                                 minDistanceKm: Double = 40, maxDistanceKm: Double = 75,
                                 maxAge: TimeInterval = 3 * 3600) throws -> SkyFallback? {
        struct M: Decodable {
            let name: String?
            let icaoId: String?
            let lat: Double?
            let lon: Double?
            let obsTime: Double?
            let wxString: String?
            let cover: String?
        }
        let list = try JSONDecoder().decode([M].self, from: data)
        let match = list.compactMap { m -> (M, Double, Date, WeatherCondition)? in
            guard let lat = m.lat, let lon = m.lon, let t = m.obsTime else { return nil }
            let time = Date(timeIntervalSince1970: t)
            let d = EnvironmentCanadaProvider.distanceKm(c, Coordinate(latitude: lat, longitude: lon))
            guard d > minDistanceKm, d <= maxDistanceKm, now.timeIntervalSince(time) < maxAge else { return nil }
            guard let cond = WeatherCondition(metarWeather: m.wxString, cover: m.cover),
                  cond == .thunderstorm || cond == .thunderstormHail || cond == .freezingRain || cond == .freezingDrizzle else {
                return nil
            }
            return (m, d, time, cond)
        }.min { $0.1 < $1.1 }
        guard let (m, d, time, cond) = match else { return nil }
        let name = (m.name ?? m.icaoId ?? "Airport").components(separatedBy: ",").first ?? "Airport"
        return SkyFallback(condition: cond, conditionText: m.wxString, stationName: name, distanceKm: d, observedAt: time)
    }

    static func parse(_ data: Data, near c: Coordinate, now: Date, maxDistanceKm: Double, maxAge: TimeInterval) throws -> Observation? {
        struct M: Decodable {
            let name: String?
            let icaoId: String?
            let lat: Double?
            let lon: Double?
            let obsTime: Double?
            let temp: Double?
            let dewp: Double?
            let wdir: Flexible?
            let wspd: Double?
            let wxString: String?
            let cover: String?
        }
        /// "VRB" wind direction or "6+" visibility come as strings.
        struct Flexible: Decodable {
            let number: Double?
            init(from decoder: Decoder) throws {
                let c = try decoder.singleValueContainer()
                number = (try? c.decode(Double.self)) ?? (try? c.decode(String.self)).flatMap(Double.init)
            }
        }
        let list = try JSONDecoder().decode([M].self, from: data)
        let candidates = list.compactMap { m -> (M, Double, Date)? in
            guard let lat = m.lat, let lon = m.lon, m.temp != nil, let t = m.obsTime else { return nil }
            let time = Date(timeIntervalSince1970: t)
            let d = EnvironmentCanadaProvider.distanceKm(c, Coordinate(latitude: lat, longitude: lon))
            guard d <= maxDistanceKm, now.timeIntervalSince(time) < maxAge else { return nil }
            return (m, d, time)
        }.sorted { $0.1 < $1.1 }
        guard let (m, distance, time) = candidates.first, let temp = m.temp else { return nil }
        let name = (m.name ?? m.icaoId ?? "Airport").components(separatedBy: ",").first ?? "Airport"
        var o = Observation(stationName: name, observedAt: time, temperature: temp,
                            humidity: m.dewp.map { relativeHumidity(temperature: temp, dewPoint: $0) },
                            windSpeed: m.wspd.map { $0 * 1.852 }, windDirection: m.wdir?.number,
                            condition: WeatherCondition(metarWeather: m.wxString, cover: m.cover),
                            distanceKm: distance)
        o.dataProvider = "METAR"
        if let lat = m.lat, let lon = m.lon { o.stationCoordinate = Coordinate(latitude: lat, longitude: lon) }
        if !o.isLocal {
            let neighbours = candidates.prefix(3).compactMap { item -> Observation.NeighbourReading? in
                guard let lat = item.0.lat, let lon = item.0.lon, let t = item.0.temp,
                      item.1 > Observation.localRadiusKm, item.1 <= Observation.neighbourMaxKm else { return nil }
                let nName = (item.0.name ?? item.0.icaoId ?? "Airport").components(separatedBy: ",").first ?? "Airport"
                return Observation.NeighbourReading(
                    stationName: nName, observedAt: item.2, temperature: t,
                    distanceKm: item.1, coordinate: Coordinate(latitude: lat, longitude: lon))
            }
            if neighbours.count >= 2 { o.neighbourReadings = neighbours }
        }
        // The other airports within reach: drizzle or rain at two of them is widespread light rain
        // the radar may not see here, and one can supply sky if the nearest didn't report cover.
        let others = list.compactMap { x -> (M, Double, Date)? in
            guard let lat = x.lat, let lon = x.lon, let t = x.obsTime, x.icaoId != m.icaoId else { return nil }
            let time = Date(timeIntervalSince1970: t)
            let d = EnvironmentCanadaProvider.distanceKm(c, Coordinate(latitude: lat, longitude: lon))
            guard d <= maxDistanceKm, now.timeIntervalSince(time) < maxAge else { return nil }
            return (x, d, time)
        }.sorted { $0.1 < $1.1 }
        for (x, d, time) in others {
            let otherName = (x.name ?? x.icaoId ?? "Airport").components(separatedBy: ",").first ?? "Airport"
            let cond = WeatherCondition(metarWeather: x.wxString, cover: x.cover)
            o.noteDrizzle(station: otherName, km: d, condition: cond, observedAt: time, now: now)
            if o.condition == nil, let cond {
                o.condition = cond
                o.conditionText = x.wxString
                o.skyStationName = otherName
                o.skyDataProvider = "METAR"
                o.skyDistanceKm = d
            }
        }
        return o
    }
}

/// Official regional national weather services served by the relay (MeteoSwiss, GeoSphere, SMHI, FMI, IMGW, JMA AMeDAS).
public struct RelayOfficialProvider: ObservationProvider {
    public let attribution = "Observations: regional national weather services"
    private let baseURL: URL
    private let loader: HTTPLoader

    public init(baseURL: URL = URL(string: "https://weather-relay.khanofmilton.ca/v1/obs")!,
                loader: @escaping HTTPLoader = defaultLoader) {
        self.baseURL = baseURL
        self.loader = loader
    }

    public func observation(near coordinate: Coordinate) async throws -> Observation? {
        guard Region.inRelayOfficial(coordinate) else { return nil }
        var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "lat", value: String(format: "%.3f", coordinate.latitude)),
            URLQueryItem(name: "lon", value: String(format: "%.3f", coordinate.longitude)),
        ]
        var req = URLRequest(url: parts.url!, timeoutInterval: 4)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await loader(req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try Self.parse(data)
    }

    static func parse(_ data: Data) throws -> Observation? {
        struct S: Decodable {
            let name: String
            let observed: Double
            let temperature: Double
            let humidity: Double?
            let wind_kmh: Double?
            let gust_kmh: Double?
            let wind_dir: Double?
            let distance_km: Double?
            let provider: String?
        }
        struct R: Decodable { let station: S? }
        guard let s = try JSONDecoder().decode(R.self, from: data).station else { return nil }
        var o = Observation(
            stationName: s.name,
            observedAt: Date(timeIntervalSince1970: s.observed),
            temperature: s.temperature,
            humidity: s.humidity,
            windSpeed: s.wind_kmh,
            windDirection: s.wind_dir,
            windGusts: s.gust_kmh,
            distanceKm: s.distance_km
        )
        o.dataProvider = s.provider ?? "Europe"
        return o
    }
}

// MARK: - Routing

/// Picks the right national services for the spot, falling back to the nearest airport anywhere.
public struct WorldObservationProvider: ObservationProvider {
    static let airportDeadline: Double = 5
    public let attribution = "Observations: national weather services and airports"
    private let canada: ObservationProvider
    private let us: ObservationProvider
    private let germany: ObservationProvider
    private let europeNational: ObservationProvider
    private let airports: ObservationProvider
    /// The blend's temperature at a station's own spot and time (nil when unavailable).
    private let model: @Sendable (Coordinate, Date) async -> Double?

    public init(canada: ObservationProvider = CanadaObservationProvider(),
                us: ObservationProvider = NWSObservationProvider(),
                germany: ObservationProvider = BrightSkyProvider(),
                europeNational: ObservationProvider = RelayOfficialProvider(),
                airports: ObservationProvider = METARProvider(),
                modelAtStation: @escaping @Sendable (Coordinate, Date) async -> Double? = { at, time in
                    await OpenMeteoProvider().blendedTemperature(atStation: at, time: time)
                }) {
        self.model = modelAtStation
        self.canada = canada
        self.us = us
        self.germany = germany
        self.europeNational = europeNational
        self.airports = airports
    }

    public func observation(near coordinate: Coordinate) async throws -> Observation? {
        guard let o = try await nearest(coordinate) else { return nil }
        return await stationModel(o)
    }

    /// For a station too far to stand in for the spot, what the blend says at the station itself,
    /// so `Forecast.applying` can carry part of the models' error there over to the spot.
    private func stationModel(_ o: Observation) async -> Observation {
        guard !o.isLocal, (o.distanceKm ?? .infinity) <= Observation.neighbourMaxKm else { return o }
        let model = self.model
        if let readings = o.neighbourReadings, !readings.isEmpty {
            let filled: [Observation.NeighbourReading]? = await Deadline.run(3) {
                await withTaskGroup(of: (Int, Double?).self) { group in
                    for (idx, r) in readings.prefix(3).enumerated() {
                        group.addTask {
                            let val: Double?
                            if let existing = r.modelAtStation {
                                val = existing
                            } else {
                                val = await model(r.coordinate, r.observedAt)
                            }
                            return (idx, val)
                        }
                    }
                    var updated = Array(readings.prefix(3))
                    for await (idx, val) in group { updated[idx].modelAtStation = val }
                    return updated
                }
            }
            if let filled {
                var out = o
                out.neighbourReadings = filled
                if out.modelAtStation == nil { out.modelAtStation = filled.first?.modelAtStation }
                return out
            }
        }
        guard let at = o.stationCoordinate, o.modelAtStation == nil else { return o }
        let time = o.observedAt
        var out = o
        out.modelAtStation = await Deadline.run(3) { await model(at, time) }
        return out
    }

    private func nearest(_ coordinate: Coordinate) async throws -> Observation? {
        if Region.inCanada(coordinate) {
            // The nearest airport too, only for drizzle: Milton has no official sky station close
            // enough, and Hamilton airport's "DZ" is the best ground truth for drizzle nearby.
            let airports = self.airports
            async let metar = Deadline.run(Self.airportDeadline) { try? await airports.observation(near: coordinate) }
            if var o = try? await canada.observation(near: coordinate) {
                if let m = await metar ?? nil {
                    o.noteDrizzle(station: m.stationName, km: m.distanceKm, condition: m.condition, observedAt: m.observedAt)
                    o.mergeNearbyReports(from: m)
                }
                return o
            }
            _ = await metar
        }
        async let a = try? us.observation(near: coordinate)
        async let b = try? germany.observation(near: coordinate)
        async let c = try? europeNational.observation(near: coordinate)
        async let d = fetchAirports(coordinate)
        let metarPair = await d
        let sky = metarPair.observation
        let found = [await a ?? nil, await b ?? nil, await c ?? nil, sky].compactMap { $0 }
        guard var best = found.min(by: { ($0.distanceKm ?? .infinity) < ($1.distanceKm ?? .infinity) }) else { return nil }
        if let sky, sky.stationName != best.stationName {
            best.noteDrizzle(station: sky.stationName, km: sky.distanceKm, condition: sky.condition, observedAt: sky.observedAt)
        }
        best.mergeNearbyReports(from: sky)
        if best.condition == nil, let sky, sky.condition != nil {
            best.condition = sky.condition
            best.conditionText = sky.conditionText
            best.skyStationName = sky.stationName
            best.skyDataProvider = sky.dataProvider
            best.skyDistanceKm = sky.distanceKm
        } else if best.condition == nil, let fb = metarPair.skyFallback {
            best.condition = fb.condition
            best.conditionText = fb.conditionText
            best.skyStationName = fb.stationName
            best.skyDataProvider = "METAR"
            best.skyDistanceKm = fb.distanceKm
        }
        return best
    }

    private func fetchAirports(_ coordinate: Coordinate) async -> (observation: Observation?, skyFallback: METARProvider.SkyFallback?) {
        if let metarProvider = airports as? METARProvider {
            return (try? await metarProvider.observationAndSky(near: coordinate)) ?? (nil, nil)
        }
        return (try? await airports.observation(near: coordinate), nil)
    }
}

public struct WorldAlertProvider: AlertProvider {
    private let providers: [AlertProvider]

    public init(providers: [AlertProvider] = [ECCCAlertProvider(), NWSAlertProvider(), BrightSkyAlertProvider()]) {
        self.providers = providers
    }

    public func alerts(near coordinate: Coordinate) async throws -> [WeatherAlert] {
        let count = providers.count
        guard count > 0 else { return [] }
        let (all, failures) = await withTaskGroup(of: [WeatherAlert]?.self) { group in
            for p in providers {
                group.addTask { try? await p.alerts(near: coordinate) }
            }
            var collected: [WeatherAlert] = []
            var failed = 0
            for await res in group {
                if let res {
                    collected += res
                } else {
                    failed += 1
                }
            }
            return (collected, failed)
        }
        // Only report failure when every service failed, so the app keeps its last list.
        if failures == count { throw ForecastError.missingData("alerts") }
        return all.sorted { $0.kind < $1.kind }
    }
}

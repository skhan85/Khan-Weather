import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct TravelWeatherReport: Codable, Equatable, Sendable {
    public struct Summary: Codable, Equatable, Sendable {
        public let distance_km: Double
        public let duration_s: Int
        public let static_duration_s: Int
        public let traffic_delay_s: Int
        public let worst_hazard_level: String
        public let headline: String
        public let incident_count: Int
    }

    public struct WaypointWeather: Codable, Equatable, Sendable {
        public let time_epoch: Double?
        public let temperature_c: Double?
        public let feels_like_c: Double?
        public let dew_point_c: Double?
        public let precip_mm: Double?
        public let precip_prob: Double?
        public let snow_cm: Double?
        public let weather_code: Int?
        public let wind_kmh: Double?
        public let wind_gusts_kmh: Double?
        public let visibility_m: Double?
    }

    public struct StationObs: Codable, Equatable, Sendable {
        public let source: String
        public let station: String
        public let temperature_c: Double
        public let wind_kmh: Double?
    }

    public struct WeatherAlert: Codable, Equatable, Sendable, Identifiable {
        public let event: String
        public let severity: String
        public let headline: String
        public let area: String
        public var id: String { "\(event)-\(headline)" }
    }

    public struct Waypoint: Codable, Equatable, Sendable, Identifiable {
        public let index: Int
        public let name: String
        public let lat: Double
        public let lon: Double
        public let distance_km: Double
        public let eta_epoch: Double
        public let elevation_m: Int?
        public let weather: WaypointWeather?
        public let station_obs: StationObs?
        public let hazard_level: String
        public let hazard_tags: [String]
        public var id: Int { index }
    }

    public struct Incident: Codable, Equatable, Sendable, Identifiable {
        public let type: String
        public let criticality: String
        public let road_closed: Bool
        public let description: String
        public let lat: Double
        public let lon: Double
        public var id: String { "\(type)-\(lat)-\(lon)-\(description)" }
    }

    public struct DepartOption: Codable, Equatable, Sendable, Identifiable {
        public let offset_hours: Int
        public let depart_epoch: Double
        public let duration_s: Int
        public let hazard_level: String
        public let hazard_tags: [String]
        public var id: Int { offset_hours }
    }

    public struct AlternativeRoute: Codable, Equatable, Sendable, Identifiable {
        public let index: Int
        public let label: String
        public let distance_km: Double
        public let duration_s: Int
        public let traffic_delay_s: Int
        public let worst_hazard_level: String
        public let headline: String
        public let polyline: [[Double]]
        public let waypoints: [Waypoint]
        public var id: Int { index }
    }

    public let generated: Double?
    public let provider: String?
    public let incidents_source: String?
    public let summary: Summary
    public let polyline: [[Double]]
    public let waypoints: [Waypoint]
    public let alternatives: [AlternativeRoute]?
    public let incidents: [Incident]
    public let weather_alerts: [WeatherAlert]?
    public let depart_options: [DepartOption]

    /// Summary of weather hazards along the route's waypoints.
    public func routeHazardSummary() -> String? {
        let hazardous = waypoints.filter { TravelFormatting.hazardRank($0.hazard_level) > 0 }
        guard !hazardous.isEmpty else { return nil }
        let tags = Array(Set(hazardous.flatMap(\.hazard_tags))).sorted()
        let places = hazardous.prefix(3).map(\.name).joined(separator: ", ")
        let tagText = tags.isEmpty ? "weather hazard" : tags.joined(separator: ", ")
        return "\(tagText.prefix(1).uppercased() + tagText.dropFirst()) near \(places)"
    }

    /// Compares alternative departure times against leaving now, noting arrival-time deltas and hazard changes.
    public func departureComparisons() -> [(offsetHours: Int, arrivalDeltaMinutes: Int, summary: String)] {
        let baseDuration = summary.duration_s
        let baseRank = TravelFormatting.hazardRank(summary.worst_hazard_level)
        return depart_options.filter { $0.offset_hours != 0 }.map { opt in
            let deltaMin = Int(((Double(opt.duration_s - baseDuration)) / 60.0).rounded())
            let rank = TravelFormatting.hazardRank(opt.hazard_level)
            var parts: [String] = []
            if deltaMin <= -2 { parts.append("\(-deltaMin)m faster") }
            else if deltaMin >= 2 { parts.append("+\(deltaMin)m slower") }
            else { parts.append("similar drive time") }
            if rank < baseRank { parts.append("lower hazard (\(opt.hazard_level))") }
            else if rank > baseRank { parts.append("worse hazard (\(opt.hazard_level))") }
            return (opt.offset_hours, deltaMin, "Leave in \(opt.offset_hours)h: " + parts.joined(separator: ", "))
        }
    }
}

public struct SavedTravelRoute: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let originName: String
    public let originLat: Double
    public let originLon: Double
    public let destName: String
    public let destLat: Double
    public let destLon: Double
    public var pinned: Bool

    public init(
        originName: String,
        originLat: Double,
        originLon: Double,
        destName: String,
        destLat: Double,
        destLon: Double,
        pinned: Bool = false
    ) {
        self.id = String(format: "%.3f,%.3f->%.3f,%.3f", originLat, originLon, destLat, destLon)
        self.originName = originName
        self.originLat = originLat
        self.originLon = originLon
        self.destName = destName
        self.destLat = destLat
        self.destLon = destLon
        self.pinned = pinned
    }
}

public enum TravelFormatting {
    public static func durationText(_ seconds: Int) -> String {
        let mins = max(1, (seconds + 30) / 60)
        let h = mins / 60
        let m = mins % 60
        if h == 0 { return "\(m)m" }
        if m == 0 { return "\(h)h" }
        return "\(h)h \(m)m"
    }

    public static func delayText(_ seconds: Int) -> String? {
        let mins = seconds / 60
        guard mins >= 2 else { return nil }
        return "+\(mins)m traffic"
    }

    public static func hazardRank(_ level: String) -> Int {
        switch level.lowercased() {
        case "severe": return 3
        case "moderate": return 2
        case "caution": return 1
        default: return 0
        }
    }
}

public struct TravelWeatherClient: Sendable {
    public static let defaultURL = "https://weather-relay.khanofmilton.ca/v1/travel"
    private let baseURL: String
    private let session: URLSession

    public init(baseURL: String = defaultURL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    public func fetch(
        originLat: Double,
        originLon: Double,
        destLat: Double,
        destLon: Double,
        viaLat: Double? = nil,
        viaLon: Double? = nil,
        departEpoch: Double? = nil,
        compare: Bool = true
    ) async throws -> TravelWeatherReport {
        var comps = URLComponents(string: baseURL)!
        var items = [
            URLQueryItem(name: "o_lat", value: String(format: "%.5f", originLat)),
            URLQueryItem(name: "o_lon", value: String(format: "%.5f", originLon)),
            URLQueryItem(name: "d_lat", value: String(format: "%.5f", destLat)),
            URLQueryItem(name: "d_lon", value: String(format: "%.5f", destLon)),
            URLQueryItem(name: "compare", value: compare ? "1" : "0"),
        ]
        if let viaLat, let viaLon {
            items.append(URLQueryItem(name: "v_lat", value: String(format: "%.5f", viaLat)))
            items.append(URLQueryItem(name: "v_lon", value: String(format: "%.5f", viaLon)))
        }
        if let departEpoch {
            items.append(URLQueryItem(name: "depart", value: String(Int(departEpoch.rounded()))))
        }
        comps.queryItems = items
        var req = URLRequest(url: comps.url!)
        req.timeoutInterval = 15
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(TravelWeatherReport.self, from: data)
    }
}

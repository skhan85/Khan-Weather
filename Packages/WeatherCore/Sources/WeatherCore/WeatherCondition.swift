import Foundation

/// Provider-neutral sky/precipitation state.
public enum WeatherCondition: String, Codable, Sendable, CaseIterable {
    case clear, mainlyClear, partlyCloudy, overcast, fog
    /// More cloud than sky: Environment Canada's and NWS's "Mostly Cloudy", a METAR's BKN layer.
    /// Added last among the sky states so saved forecasts still decode.
    case mostlyCloudy
    case drizzle, freezingDrizzle, rain, freezingRain
    case snow, snowGrains, rainShowers, snowShowers
    case thunderstorm, thunderstormHail
    case unknown

    /// WMO weather interpretation codes, as used by Open-Meteo.
    public init(wmoCode: Int?) {
        switch wmoCode {
        case 0: self = .clear
        case 1: self = .mainlyClear
        case 2: self = .partlyCloudy
        case 3: self = .overcast
        case 45, 48: self = .fog
        case 51, 53, 55: self = .drizzle
        case 56, 57: self = .freezingDrizzle
        case 61, 63, 65: self = .rain
        case 66, 67: self = .freezingRain
        case 71, 73, 75: self = .snow
        case 77: self = .snowGrains
        case 80, 81, 82: self = .rainShowers
        case 85, 86: self = .snowShowers
        case 95: self = .thunderstorm
        case 96, 99: self = .thunderstormHail
        default: self = .unknown
        }
    }

    public var description: String {
        switch self {
        case .clear: return "Clear"
        case .mainlyClear: return "Mainly clear"
        case .partlyCloudy: return "Partly cloudy"
        case .mostlyCloudy: return "Mostly cloudy"
        case .overcast: return "Overcast"
        case .fog: return "Fog"
        case .drizzle: return "Drizzle"
        case .freezingDrizzle: return "Freezing drizzle"
        case .rain: return "Rain"
        case .freezingRain: return "Freezing rain"
        case .snow: return "Snow"
        case .snowGrains: return "Snow grains"
        case .rainShowers: return "Rain showers"
        case .snowShowers: return "Snow showers"
        case .thunderstorm: return "Thunderstorm"
        case .thunderstormHail: return "Thunderstorm with hail"
        case .unknown: return "Unknown"
        }
    }

    /// SF Symbol name for this condition.
    public func symbolName(isDay: Bool = true) -> String {
        switch self {
        case .clear: return isDay ? "sun.max.fill" : "moon.stars.fill"
        case .mainlyClear, .partlyCloudy: return isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case .mostlyCloudy: return isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case .overcast: return "cloud.fill"
        case .fog: return "cloud.fog.fill"
        case .drizzle: return "cloud.drizzle.fill"
        case .freezingDrizzle, .freezingRain: return "cloud.sleet.fill"
        case .rain: return "cloud.rain.fill"
        case .snow, .snowGrains, .snowShowers: return "cloud.snow.fill"
        case .rainShowers: return "cloud.heavyrain.fill"
        case .thunderstorm: return "cloud.bolt.rain.fill"
        case .thunderstormHail: return "cloud.hail.fill"
        case .unknown: return "questionmark.circle"
        }
    }
}

public enum WeatherFormat {
    /// "21°" style, rounded to whole degrees.
    /// Takes °C and shows it in the user's unit.
    public static func temperature(_ value: Double?) -> String {
        temperature(value, unit: UnitSettings.current.temperature)
    }

    public static func temperature(_ value: Double?, unit: TemperatureUnit) -> String {
        guard let value else { return "--" }
        let whole = Int(unit.convert(value).rounded())
        return "\(whole == 0 ? 0 : whole)°" // avoid "-0°"
    }

    /// Takes km/h: "12 km/h", "7 mph".
    public static func wind(_ kmh: Double?, unit: WindUnit = UnitSettings.current.wind) -> String {
        guard let kmh else { return "--" }
        return "\(Int(unit.convert(kmh).rounded())) \(unit.label)"
    }

    /// Takes km/h, number only in the user's unit: "45" (for tight spots like "Gust 45").
    public static func windNumber(_ kmh: Double?, unit: WindUnit = UnitSettings.current.wind) -> String {
        guard let kmh else { return "--" }
        return "\(Int(unit.convert(kmh).rounded()))"
    }

    public static func percent(_ value: Double?) -> String {
        guard let value else { return "--" }
        return "\(Int(value.rounded()))%"
    }

    public static func feelsLikeLabel(_ kind: FeelsLikeKind) -> String {
        switch kind {
        // Wind chill and humidex are both shown as plain "Feels like" (Saad, 2026-11-15).
        case .apparent, .humidex, .windChill: return "Feels like"
        }
    }

    /// "CR-27 Campbellville" -> "Campbellville": drops the road or network code some stations
    /// carry in front of the place name.
    public static func plainStationName(_ name: String) -> String {
        let trimmed = name.replacingOccurrences(of: #"^[A-Z]{1,4}-?\d+[A-Z]?\s+"#, with: "", options: .regularExpression)
        return trimmed.isEmpty ? name : trimmed
    }

    /// "Home stations nearby read 2°, but the forecast models side with Campbellville.": why the
    /// card shows an official station when the home stations read differently (`Forecast.tieBroken`).
    public static func tieBreakNote(_ o: Observation) -> String? {
        guard let home = o.setAsideHomeTemperature, o.dataProvider != "NETATMO" else { return nil }
        return "Home stations nearby read \(temperature(home)), but the forecast models side with \(plainStationName(o.stationName))."
    }

    /// "3 home weather stations about 3 km away" or "Toronto Pearson, 25 km away": where a
    /// reading came from, in plain words.
    public static func readingSource(_ o: Observation) -> String {
        let place: String
        if o.dataProvider == "NETATMO" {
            let n = Int(o.stationName.prefix(while: \.isNumber)) ?? 1
            place = n > 1 ? "\(n) home weather stations" : "a home weather station"
        } else {
            place = plainStationName(o.stationName) + ","
        }
        guard let km = o.distanceKm else { return place.trimmingCharacters(in: [","]) }
        // Several home stations: say how far the nearest and the farthest are ("4–7 km away"),
        // not just the nearest, so it's clear the reading spans that area. A single named
        // station has one distance, and the range always runs nearest first.
        let other = o.dataProvider == "NETATMO" ? o.farthestKm : nil
        let near = roughDistance(min(km, other ?? km))
        if let far = other.map({ roughDistance(max(km, $0)) }), far != near {
            for unit in [" km", " miles"] where near.hasSuffix(unit) && far.hasSuffix(unit) {
                return place + " " + near.dropLast(unit.count) + "–" + far + " away"
            }
            return place + " " + near + " to " + far + " away"
        }
        return place + " about " + near + " away"
    }
}

extension WeatherCondition {
    /// The same kind of weather as rain or as snow: snow showers become rain showers and so on.
    /// Freezing rain and drizzle, thunderstorms and dry skies stay as they are.
    func converted(to type: PrecipitationKind) -> WeatherCondition {
        switch (self, type) {
        case (.rain, .snow), (.drizzle, .snow): return .snow
        case (.rainShowers, .snow): return .snowShowers
        case (.snow, .rain), (.snowGrains, .rain): return .rain
        case (.snowShowers, .rain): return .rainShowers
        default: return self
        }
    }
}

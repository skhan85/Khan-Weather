import Foundation

/// Compact side-by-side comparison between the active location and a pinned commute/saved place.
public enum CommuteCompare {
    public struct Summary: Equatable, Sendable {
        public let primaryName: String
        public let primaryTemp: Double
        public let primaryCondition: WeatherCondition
        public let primaryIsDay: Bool
        public let primaryPrecipChance: Double?
        public let compareName: String
        public let compareTemp: Double
        public let compareCondition: WeatherCondition
        public let compareIsDay: Bool
        public let comparePrecipChance: Double?
        public let tempDelta: Double
        public let headline: String
    }

    public static func summarize(
        primaryName: String,
        primary: Forecast,
        compareName: String,
        compare: Forecast,
        now: Date = Date(),
        temperatureUnit: TemperatureUnit = UnitSettings.current.temperature
    ) -> Summary {
        let horizon = now.addingTimeInterval(4 * 3600)
        let primaryPop = primary.hourly
            .filter { $0.time >= now && $0.time <= horizon }
            .compactMap(\.precipitationProbability)
            .max()
        let comparePop = compare.hourly
            .filter { $0.time >= now && $0.time <= horizon }
            .compactMap(\.precipitationProbability)
            .max()
        let delta = compare.current.temperature - primary.current.temperature
        let scale = temperatureUnit == .fahrenheit ? 1.8 : 1.0
        let rounded = Int((delta * scale).rounded())
        let headline: String
        if abs(rounded) >= 2 {
            let dir = rounded > 0 ? "warmer" : "cooler"
            headline = "\(compareName) is \(abs(rounded))° \(dir)"
        } else if let cPop = comparePop, cPop >= 40, cPop - (primaryPop ?? 0) >= 20 {
            headline = "\(compareName) has \(Int(cPop.rounded()))% precip next 4h"
        } else {
            headline = "Similar conditions at \(compareName)"
        }
        return Summary(
            primaryName: primaryName,
            primaryTemp: primary.current.temperature,
            primaryCondition: primary.current.condition,
            primaryIsDay: primary.current.isDay,
            primaryPrecipChance: primaryPop,
            compareName: compareName,
            compareTemp: compare.current.temperature,
            compareCondition: compare.current.condition,
            compareIsDay: compare.current.isDay,
            comparePrecipChance: comparePop,
            tempDelta: delta,
            headline: headline
        )
    }
}

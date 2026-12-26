import Foundation

/// Where the blend's weights come from: one set per part of the world.
///
/// Each region's weights were fitted on hourly readings at its own airports
/// (tools/score_regions.py, about 65 airports on six continents), and kept only where they beat
/// the worldwide weights at airports left out of the fit; otherwise the region uses the worldwide
/// set (`fallback`). `useBlend` is false where Open-Meteo's own best match scored better than the
/// blend, and the app then shows best match there. The numbers live in BlendRegionTable.swift,
/// generated from Packages/WeatherCore/blend-regions.json (the same table for any port of the app).
public struct BlendRegion: Equatable, Sendable {
    /// latitude latMin...latMax, longitude lonMin...lonMax (degrees east).
    public struct Box: Equatable, Sendable {
        public var latMin, latMax, lonMin, lonMax: Double
        init(_ latMin: Double, _ latMax: Double, _ lonMin: Double, _ lonMax: Double) {
            (self.latMin, self.latMax, self.lonMin, self.lonMax) = (latMin, latMax, lonMin, lonMax)
        }
        func contains(_ c: Coordinate) -> Bool {
            (latMin...latMax).contains(c.latitude) && (lonMin...lonMax).contains(c.longitude)
        }
    }

    public var id: String
    public var name: String
    public var boxes: [Box]
    /// Whether the blend beat best match here (else the app keeps best match's temperatures).
    public var useBlend: Bool
    /// The models asked for here: the ones that cover the region. All of them vote on rain or
    /// snow and the chance of rain; those with a weight make the temperatures.
    public var models: [WeatherModel]
    /// Weights by forecast day, centred at lead hours 12, 36, 60, 84, 108 and 132.
    public var byDay: [[WeatherModel: Double]]
    /// Weights for the next 12 hours, fitted on each model's newest run as the app really gets
    /// it (tools/score_short_range.py): lead hours 0-2, 3-5 and 6-11, centred at `shortRangeCentres`.
    /// Empty where they didn't beat `byDay[0]`; the curve then uses `byDay` alone.
    public var shortRange: [[WeatherModel: Double]] = []
    public static let shortRangeCentres: [Double] = [1, 4, 8.5]
    /// Weights by forecast day fitted on winter runs only (tools/score_regions.py, target
    /// regions-winter), used in `winterMonths` where they beat the year-round weights on later days
    /// they never saw. Empty elsewhere.
    public var winterByDay: [[WeatherModel: Double]] = []
    /// December to February (UTC). Only northern regions carry winter weights.
    public static let winterMonths: Set<Int> = [12, 1, 2]

    /// The region for a spot: the first whose box holds it, else the worldwide weights; in winter,
    /// with its winter weights where it has them.
    public static func at(_ coordinate: Coordinate, on date: Date = Date()) -> BlendRegion {
        var r = regions.first { $0.boxes.contains { $0.contains(coordinate) } } ?? fallback
        if !r.winterByDay.isEmpty, isWinter(date) { r.byDay = r.winterByDay }
        return r
    }

    static func isWinter(_ date: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return winterMonths.contains(calendar.component(.month, from: date))
    }

    /// The region of the app's default spot (Toronto); used when a caller names none.
    public static let home = at(.fallback)

    /// Plain-English explanation of how temperatures are blended at `coordinate`.
    public static func summary(at coordinate: Coordinate) -> String {
        let region = at(coordinate)
        let regionLabel = region.name.isEmpty ? "your region" : region.name
        func topNames(_ weights: [WeatherModel: Double]?) -> String? {
            guard let weights, !weights.isEmpty else { return nil }
            let picked = weights.filter { $0.value > 0 }
                .sorted { $0.value > $1.value }
                .prefix(3)
                .map(\.key.name)
            switch picked.count {
            case 0: return nil
            case 1: return picked[0]
            case 2: return "\(picked[0]) and \(picked[1])"
            default: return "\(picked[0]), \(picked[1]) and \(picked[2])"
            }
        }
        let today = topNames(region.byDay.first)
        let laterDay = region.byDay.count > 2 ? region.byDay[2] : region.byDay.last
        let later = topNames(laterDay)
        var parts = ["Khan Weather's temperatures are a blend tailored for \(regionLabel), tuned by regional accuracy and updated with recent performance nearby."]
        if let today, let later, today != later {
            parts.append("Today \(today) lead; further out \(later) carry the most weight.")
        } else if let today {
            parts.append("\(today) carry the most weight.")
        }
        parts.append("The first hours are also eased toward nearby station readings.")
        return parts.joined(separator: " ")
    }
}

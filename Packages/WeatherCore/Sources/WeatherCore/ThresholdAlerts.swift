import Foundation

/// User-configured weather thresholds (wind gusts, muggy dew point, AQHI) evaluated against the next 12 hours.
public enum ThresholdAlerts {
    public struct Rules: Equatable, Codable, Sendable {
        public var gustKmh: Double?
        public var dewPointC: Double?
        public var aqhi: Double?

        public init(gustKmh: Double? = nil, dewPointC: Double? = nil, aqhi: Double? = nil) {
            self.gustKmh = gustKmh
            self.dewPointC = dewPointC
            self.aqhi = aqhi
        }
    }

    public struct Hit: Equatable, Sendable {
        public let kind: String
        public let title: String
        public let body: String
    }

    public static func evaluate(
        forecast: Forecast,
        airQuality: AirQuality? = nil,
        rules: Rules,
        now: Date = Date(),
        hourText: (Date) -> String
    ) -> [Hit] {
        var hits: [Hit] = []
        let horizon = now.addingTimeInterval(12 * 3600)
        let upcoming = forecast.hourly.filter { $0.time >= now && $0.time <= horizon }

        if let minGust = rules.gustKmh, minGust > 0,
           let match = upcoming.first(where: { ($0.windGusts ?? 0) >= minGust }),
           let gust = match.windGusts {
            hits.append(Hit(
                kind: "gust",
                title: "Strong gusts ahead",
                body: "Gusts reaching \(WeatherFormat.wind(gust)) around \(hourText(match.time))."
            ))
        }

        if let minDew = rules.dewPointC,
           let match = upcoming.first(where: { ($0.dewPoint ?? -999) >= minDew }),
           let dew = match.dewPoint {
            hits.append(Hit(
                kind: "dewPoint",
                title: "Muggy air ahead",
                body: "Dew point reaching \(WeatherFormat.temperature(dew)) around \(hourText(match.time))."
            ))
        }

        if let minAqhi = rules.aqhi, minAqhi > 0,
           let currentAqhi = airQuality?.aqhi, currentAqhi >= minAqhi {
            hits.append(Hit(
                kind: "aqhi",
                title: "Air quality alert",
                body: "AQHI is \(Int(currentAqhi.rounded())) right now."
            ))
        }

        return hits
    }
}

/// Overnight quiet hours helper shared between iPhone and Android.
public enum QuietHours {
    public static func isQuiet(hour: Int, enabled: Bool, startHour: Int = 22, endHour: Int = 7) -> Bool {
        guard enabled, startHour != endHour else { return false }
        if startHour > endHour {
            return hour >= startHour || hour < endHour
        }
        return hour >= startHour && hour < endHour
    }
}

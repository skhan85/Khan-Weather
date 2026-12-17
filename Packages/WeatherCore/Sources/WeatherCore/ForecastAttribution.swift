import Foundation

/// Plain-English attribution explaining why the blended/learned forecast differs from raw models.
public enum ForecastAttribution {
    public static func bullets(
        learned: LearnedCorrections?,
        observation: Observation?,
        appHigh: Double?,
        modelHighs: [Double],
        temperatureUnit: TemperatureUnit = UnitSettings.current.temperature
    ) -> [String] {
        var out: [String] = []

        if let learned {
            out.append(learned.summary)
        }

        if let obs = observation {
            var line = "Anchored to \(obs.stationName)"
            if let km = obs.distanceKm {
                line += " (\(Int(km.rounded())) km away)"
            }
            if let provider = obs.dataProvider, !provider.isEmpty {
                line += " via \(provider)"
            }
            out.append(line + ".")
        }

        if let appHigh, !modelHighs.isEmpty {
            let avg = modelHighs.reduce(0, +) / Double(modelHighs.count)
            let diffC = appHigh - avg
            if abs(diffC) >= 0.8 {
                let scale = temperatureUnit == .fahrenheit ? 1.8 : 1.0
                let shown = Int((abs(diffC) * scale).rounded())
                if shown > 0 {
                    let dir = diffC > 0 ? "warmer" : "cooler"
                    out.append("App high is \(shown)° \(dir) than the raw model average.")
                }
            }
        }

        return out
    }
}

import Foundation

/// Plain-English attribution explaining why the blended/learned forecast differs from raw models.
public enum ForecastAttribution {
    public static func bullets(
        learned: LearnedCorrections?,
        observation: Observation?,
        appHigh: Double?,
        modelHighs: [Double],
        temperatureUnit: TemperatureUnit = UnitSettings.current.temperature,
        appPrecipMm: Double? = nil,
        modelPrecipsMm: [Double] = [],
        precipitationUnit: PrecipitationUnit = UnitSettings.current.precipitation,
        elevationAdjustmentC: Double? = nil,
        elevationMeters: Double? = nil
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

        if let appPrecipMm, !modelPrecipsMm.isEmpty {
            let avg = modelPrecipsMm.reduce(0, +) / Double(modelPrecipsMm.count)
            let diffMm = appPrecipMm - avg
            if abs(diffMm) >= 1.0 {
                let dir = diffMm > 0 ? "more" : "less"
                if precipitationUnit == .inches {
                    let inches = abs(diffMm) / 25.4
                    if inches >= 0.05 {
                        out.append(String(format: "App precip blend is %.2f in %@ than the raw model average.", inches, dir))
                    }
                } else {
                    let shown = Int(abs(diffMm).rounded())
                    if shown > 0 {
                        out.append("App precip blend is \(shown) mm \(dir) than the raw model average.")
                    }
                }
            }
        }

        if let elevAdjC = elevationAdjustmentC, abs(elevAdjC) >= 0.8 {
            let scale = temperatureUnit == .fahrenheit ? 1.8 : 1.0
            let shown = Int((abs(elevAdjC) * scale).rounded())
            if shown > 0 {
                let dir = elevAdjC > 0 ? "warmer" : "cooler"
                if let elevM = elevationMeters {
                    out.append("Adjusted \(shown)° \(dir) for \(Int(elevM.rounded())) m elevation.")
                } else {
                    out.append("Adjusted \(shown)° \(dir) for local elevation.")
                }
            }
        }

        return out
    }
}

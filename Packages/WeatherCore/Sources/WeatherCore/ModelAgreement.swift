import Foundation

/// Heads-ups that fire only when most of the blended models agree.
public enum ModelAgreement {
    /// True when at least half the models have rain or snow in one of the next `hours` hours,
    /// or when there are no model counts to go on (where the blend isn't used).
    public static func wetAgrees(_ hourly: [HourlyForecast], now: Date = Date(), hours: Int = 2) -> Bool {
        let window = hourly.filter { $0.time.addingTimeInterval(3600) > now && $0.time < now.addingTimeInterval(Double(hours) * 3600) }
        let counted = window.compactMap { h -> Double? in
            guard let n = h.modelCount, n > 0, let wet = h.modelsWet else { return nil }
            return Double(wet) / Double(n)
        }
        guard let best = counted.max() else { return true }
        return best >= 0.5
    }

    public struct Frost: Equatable, Sendable {
        public var agreeing: Int
        public var total: Int
        public var time: Date
    }

    /// Frost tonight: most models (60 % or more, at least 3) at or below 0 °C at some hour in the
    /// next `hours`. nil if it's already freezing now or too few models agree.
    public static func frost(_ forecast: Forecast, now: Date = Date(), hours: Int = 16) -> Frost? {
        guard forecast.current.temperature > 0.5 else { return nil }
        let window = forecast.hourly.filter { $0.time > now && $0.time <= now.addingTimeInterval(Double(hours) * 3600) }
        var best: Frost?
        for h in window {
            guard let n = h.modelCount, n >= 3, let cold = h.modelsFreezing,
                  Double(cold) >= (Double(n) * 0.6).rounded(.up) else { continue }
            if best == nil || Double(cold) / Double(n) > Double(best!.agreeing) / Double(best!.total) {
                best = Frost(agreeing: cold, total: n, time: h.time)
            }
        }
        return best
    }

    public enum UncertaintyKind: String, Codable, Sendable, Equatable {
        case low
        case outlier
        case normalSpread
        case genuinelyUncertain

        public var label: String {
            switch self {
            case .low: return "Models agree"
            case .outlier: return "Outlier model differs"
            case .normalSpread: return "Normal model spread"
            case .genuinelyUncertain: return "Genuinely uncertain weather"
            }
        }
    }

    public struct ConfidenceDetail: Equatable, Codable, Sendable {
        public var level: ForecastConfidence
        /// 0...100 confidence score.
        public var score: Int
        public var temperatureLevel: ForecastConfidence
        public var precipitationLevel: ForecastConfidence
        /// Human-readable summary of model agreement for temperature and precipitation.
        public var explanation: String
        public var uncertaintyKind: UncertaintyKind
        public var outlierModels: [String]

        public init(level: ForecastConfidence, score: Int,
                    temperatureLevel: ForecastConfidence,
                    precipitationLevel: ForecastConfidence,
                    explanation: String,
                    uncertaintyKind: UncertaintyKind = .low,
                    outlierModels: [String] = []) {
            self.level = level
            self.score = score
            self.temperatureLevel = temperatureLevel
            self.precipitationLevel = precipitationLevel
            self.explanation = explanation
            self.uncertaintyKind = uncertaintyKind
            self.outlierModels = outlierModels
        }
    }

    private static func tempConfidence(_ spread: Double) -> (ForecastConfidence, Int) {
        if spread <= 2.5 {
            let s = max(75, min(98, Int((98 - spread * 8).rounded())))
            return (.sure, s)
        }
        if spread <= 4.5 {
            let s = max(50, min(74, Int((74 - (spread - 2.5) * 12).rounded())))
            return (.fair, s)
        }
        let s = max(20, min(49, Int((49 - (spread - 4.5) * 6).rounded())))
        return (.unsure, s)
    }

    private static func precipConfidence(wet: Int, total: Int) -> (ForecastConfidence, Int, String) {
        let consensus = max(wet, total - wet)
        let ratio = Double(consensus) / Double(total)
        let wetMajority = wet > total - wet
        let call = wet == 0 ? "dry" : (wet == total ? "rain/snow" : (wetMajority ? "wet" : "dry"))
        let desc: String
        if wet == 0 {
            desc = "all \(total) models dry"
        } else if wet == total {
            desc = "all \(total) models wet"
        } else if ratio >= 0.75 {
            desc = "\(consensus) of \(total) models call it \(call)"
        } else {
            desc = "models split on rain (\(wet) of \(total) wet)"
        }
        if ratio >= 0.75 { return (.sure, Int((ratio * 95).rounded()), desc) }
        if ratio >= 0.6 { return (.fair, Int((ratio * 85).rounded()), desc) }
        return (.unsure, max(25, Int((ratio * 80).rounded())), desc)
    }

    private static func worseLevel(_ a: ForecastConfidence, _ b: ForecastConfidence) -> ForecastConfidence {
        switch (a, b) {
        case (.unsure, _), (_, .unsure): return .unsure
        case (.fair, _), (_, .fair): return .fair
        default: return .sure
        }
    }

    /// Confidence and model-agreement explanation for a single hour.
    public static func confidence(for hour: HourlyForecast,
                                  unit: TemperatureUnit = UnitSettings.current.temperature) -> ConfidenceDetail? {
        let anomaly: ModelBlend.AnomalyResult<String>? = {
            if let temps = hour.modelTemperatures, temps.count >= 4 {
                return ModelBlend.detectAnomalies(temps)
            }
            return nil
        }()
        let rawSpread: Double? = {
            if let lo = hour.modelLow, let hi = hour.modelHigh { return max(0, hi - lo) }
            return nil
        }()
        let outliers = anomaly.map { Array($0.outliers).sorted() } ?? []
        let spread: Double? = anomaly != nil ? anomaly!.coreSpread : rawSpread
        let hasPrecip = (hour.modelCount ?? 0) >= 2 && hour.modelsWet != nil
        guard spread != nil || hasPrecip else { return nil }

        var parts: [String] = []
        var tLevel: ForecastConfidence = .sure
        var tScore = 85
        if let spread {
            (tLevel, tScore) = tempConfidence(spread)
            let shownSpread = unit == .fahrenheit ? spread * 1.8 : spread
            let unitSym = unit == .fahrenheit ? "°F" : "°C"
            if !outliers.isEmpty {
                let noun = outliers.count == 1 ? "1 outlier model differs" : "\(outliers.count) outlier models differ"
                parts.append(String(format: "%@; core temps within %.1f%@", noun, shownSpread, unitSym))
            } else {
                parts.append(String(format: "temps within %.1f%@", shownSpread, unitSym))
            }
        }

        var pLevel: ForecastConfidence = .sure
        var pScore = 85
        if hasPrecip, let total = hour.modelCount, let wet = hour.modelsWet {
            let (lvl, sc, desc) = precipConfidence(wet: wet, total: total)
            pLevel = lvl
            pScore = sc
            parts.append(desc)
        }

        let uncertaintyKind: UncertaintyKind
        if !outliers.isEmpty && (spread ?? 0) <= 2.5 && pLevel != .unsure {
            uncertaintyKind = .outlier
        } else if (spread ?? 0) > 4.5 || (tLevel != .sure && pLevel == .unsure) {
            uncertaintyKind = .genuinelyUncertain
        } else if tLevel != .sure || pLevel != .sure {
            uncertaintyKind = .normalSpread
        } else {
            uncertaintyKind = .low
        }

        let level = worseLevel(tLevel, pLevel)
        let score = (spread != nil && hasPrecip) ? (tScore + pScore) / 2 : (spread != nil ? tScore : pScore)
        var text = parts.joined(separator: "; ")
        if uncertaintyKind == .genuinelyUncertain && !text.isEmpty {
            text = "genuinely uncertain: " + text
        }
        let explanation = text.isEmpty ? level.label : text.prefix(1).uppercased() + text.dropFirst()
        return ConfidenceDetail(level: level, score: score, temperatureLevel: tLevel, precipitationLevel: pLevel,
                                explanation: explanation, uncertaintyKind: uncertaintyKind, outlierModels: outliers)
    }

    /// The large widget's one-line note when today's models really disagree (spread over 4.5°, or a
    /// wide spread with the models split on rain). nil on ordinary days, so the line stays free for
    /// alerts and Next 2 hours and doesn't say "normal spread" most winter days.
    public static func widgetNote(for day: DailyForecast, hours: [HourlyForecast] = []) -> String? {
        guard confidence(for: day, hours: hours)?.uncertaintyKind == .genuinelyUncertain else { return nil }
        return "Models disagree today"
    }

    /// Confidence and model-agreement explanation for a day, combining daily temperature spread
    /// with hourly precipitation model agreement.
    public static func confidence(for day: DailyForecast, hours: [HourlyForecast] = [],
                                  unit: TemperatureUnit = UnitSettings.current.temperature) -> ConfidenceDetail? {
        guard let spread = day.modelSpread else { return nil }
        let (tLevel, tScore) = tempConfidence(spread)
        let shownSpread = unit == .fahrenheit ? spread * 1.8 : spread
        let unitSym = unit == .fahrenheit ? "°F" : "°C"
        var parts = [String(format: "temps within %.1f%@", shownSpread, unitSym)]

        var pLevel: ForecastConfidence = .sure
        var pScore = tScore
        let wetHours = hours.filter { ($0.modelCount ?? 0) >= 2 && $0.modelsWet != nil }
        if !wetHours.isEmpty {
            let worst = wetHours.min { a, b in
                let ra = Double(max(a.modelsWet!, a.modelCount! - a.modelsWet!)) / Double(a.modelCount!)
                let rb = Double(max(b.modelsWet!, b.modelCount! - b.modelsWet!)) / Double(b.modelCount!)
                return ra < rb
            }!
            let (lvl, sc, desc) = precipConfidence(wet: worst.modelsWet!, total: worst.modelCount!)
            pLevel = lvl
            pScore = sc
            parts.append(desc)
        }

        let uncertaintyKind: UncertaintyKind
        if spread > 4.5 || (tLevel != .sure && pLevel == .unsure) {
            uncertaintyKind = .genuinelyUncertain
        } else if tLevel != .sure || pLevel != .sure {
            uncertaintyKind = .normalSpread
        } else {
            uncertaintyKind = .low
        }

        let level = worseLevel(tLevel, pLevel)
        let score = wetHours.isEmpty ? tScore : (tScore + pScore) / 2
        var text = parts.joined(separator: "; ")
        if uncertaintyKind == .genuinelyUncertain {
            text = "genuinely uncertain: " + text
        }
        let explanation = text.prefix(1).uppercased() + text.dropFirst()
        return ConfidenceDetail(level: level, score: score, temperatureLevel: tLevel, precipitationLevel: pLevel,
                                explanation: explanation, uncertaintyKind: uncertaintyKind)
    }
}

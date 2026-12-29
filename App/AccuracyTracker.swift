import SwiftUI
import WeatherCore

/// Writes down tomorrow's forecast from each model, and later checks it against what
/// Environment Canada's nearest climate station (or local PWS/SWOB readings) recorded.
/// Runs for the current location only.
enum AccuracyTracker {
    private static let logKey = "accuracyLog"
    private static let lastRunKey = "accuracyLastRun"
    private static let localObsKey = "accuracyLocalRanges"
    private static let defaults = UserDefaults.standard

    static var log: AccuracyLog {
        get {
            guard let data = defaults.data(forKey: logKey),
                  let log = try? JSONDecoder().decode(AccuracyLog.self, from: data) else { return AccuracyLog() }
            return log
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: logKey) }
    }

    /// Saved under a new key: ranges from the first version recorded raw home-station readings.
    private static var localRanges: [String: AccuracyLog.LocalRange] {
        get {
            guard let data = defaults.data(forKey: localObsKey),
                  let dict = try? JSONDecoder().decode([String: AccuracyLog.LocalRange].self, from: data) else { return [:] }
            return dict
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: localObsKey) }
    }

    /// Notes the day's temperature range from a nearby station (preferring local stations within
    /// `localRadiusKm`, and falling back to stations within 25 km for areas without local gauges).
    @MainActor
    static func recordObservation(_ obs: Observation?, shownTemperature: Double, timeZone: TimeZone, now: Date = Date()) {
        guard let obs else { return }
        let sample: Double
        if obs.isLocal, shownTemperature.isFinite {
            sample = shownTemperature
        } else if (obs.distanceKm ?? .infinity) <= 25, obs.temperature.isFinite {
            sample = obs.temperature
        } else {
            return
        }
        let today = AccuracyLog.dayString(now, timeZone: timeZone)
        let night = AccuracyLog.LocalRange.isNight(now, timeZone: timeZone)
        var ranges = localRanges
        if var existing = ranges[today] {
            existing.add(sample, station: obs.stationName, isNight: night)
            ranges[today] = existing
        } else {
            ranges[today] = AccuracyLog.LocalRange(day: today, temperature: sample,
                                                   station: obs.stationName, isNight: night)
        }
        // Keep about two weeks.
        let oldest = AccuracyLog.dayString(now, timeZone: timeZone, offsetDays: -14)
        localRanges = ranges.filter { $0.key >= oldest }
    }

    @MainActor
    static func update(location: Coordinate, timeZone: TimeZone, observation: Observation? = nil,
                       shownTemperature: Double? = nil, appTomorrow: (high: Double, low: Double)? = nil,
                       now: Date = Date()) async {
        if let shownTemperature {
            recordObservation(observation, shownTemperature: shownTemperature, timeZone: timeZone, now: now)
        }
        let tomorrow = AccuracyLog.dayString(now, timeZone: timeZone, offsetDays: 1)
        // The app's own numbers for tomorrow, the first time they're seen today (kept even when the
        // models' are written down later, see AccuracyLog.record).
        if let app = appTomorrow {
            var log = self.log
            if !log.forecasts.contains(where: { $0.day == tomorrow && $0.appHigh != nil }) {
                log.record(AccuracyLog.Forecast(day: tomorrow, highs: [:], lows: [:], appHigh: app.high, appLow: app.low))
                self.log = log
            }
        }
        if let last = defaults.object(forKey: lastRunKey) as? Date, now.timeIntervalSince(last) < 3 * 3600 { return }
        defaults.set(now, forKey: lastRunKey)
        var log = self.log
        let today = AccuracyLog.dayString(now, timeZone: timeZone)

        if !log.forecasts.contains(where: { $0.day == tomorrow && !$0.highs.isEmpty }),
           let rows = try? await ModelComparisonProvider().days(at: location) {
            let next = rows.filter { AccuracyLog.dayString($0.date, timeZone: timeZone) == tomorrow }
            var highs: [String: Double] = [:], lows: [String: Double] = [:]
            for row in next {
                if let h = row.high { highs[row.model.rawValue] = h }
                if let l = row.low { lows[row.model.rawValue] = l }
            }
            if !highs.isEmpty {
                if let i = log.forecasts.firstIndex(where: { $0.day == tomorrow }), log.forecasts[i].highs.isEmpty {
                    log.forecasts[i].highs = highs
                    log.forecasts[i].lows = lows
                } else {
                    log.record(AccuracyLog.Forecast(day: tomorrow, highs: highs, lows: lows))
                }
            }
        }

        // Climate stations post a day's record the next morning or so; try the three oldest open days.
        // A day the climate station still hasn't posted after a full extra day falls back to the
        // local readings, if they covered the night and the day (see LocalRange.usable).
        let ranges = localRanges
        for day in log.unscoredDays(before: today).suffix(3) {
            if let seen = try? await ClimateDailyProvider().observed(day: day, near: location) {
                log.record(seen)
            } else if let local = ranges[day], local.usable(today: today) {
                log.record(AccuracyLog.Observed(day: day, high: local.high, low: local.low, station: local.station))
            }
        }
        self.log = log
    }
}

extension AccuracyTracker {
    /// "How we did yesterday: we said 4° / -2°, it was 5° / -1°", or nil before a day is checked.
    static func howWeDidLine(timeZone: TimeZone, now: Date = Date()) -> String? {
        let today = AccuracyLog.dayString(now, timeZone: timeZone)
        return log.latestAppCheck(today: today).map { AccuracyLog.checkLine($0, today: today) }
    }
}

/// Keeps the Next 2 hours scorecard for the user's current location (see `RainScorecard`).
enum RainScorecardStore {
    private static let key = "rainScorecard"
    private static let defaults = UserDefaults.standard

    static var card: RainScorecard {
        get {
            guard let data = defaults.data(forKey: key),
                  let card = try? JSONDecoder().decode(RainScorecard.self, from: data) else { return RainScorecard() }
            return card
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    @MainActor
    static func record(_ forecast: Forecast, now: Date = Date()) {
        var card = self.card
        card.record(forecast, now: now)
        self.card = card
    }
}

/// How close each model's day-ahead high and low have been to what was recorded.
struct AccuracyView: View {
    @State private var log = AccuracyTracker.log
    @State private var rain = RainScorecardStore.card
    @State private var windowDays: Int = 30

    var body: some View {
        let scores = log.scores(days: windowDays)
        let app = log.appScoreDetail(days: windowDays)
        List {
            rainSection
            Section {
                Picker("Window", selection: $windowDays) {
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                }
                .pickerStyle(.segmented)
                if scores.isEmpty && app == nil {
                    Text("Khan Weather writes down tomorrow's forecast from every model each day, then checks it against Environment Canada's nearest climate station or nearby station readings. Results show here after the first day is checked, usually within two days.")
                        .font(.subheadline.weight(.medium))
                } else {
                    if let app {
                        HStack(spacing: 12) {
                            Image(systemName: "sun.max.fill").foregroundStyle(Brand.gold).frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Khan Weather").font(.subheadline.weight(.heavy))
                                Text("\(app.days)d · \(Int((app.within2C * 100).rounded()))% within 2° · RMSE \(error(app.rmse))")
                                    .font(.caption).foregroundStyle(.white.opacity(0.7))
                            }
                            Spacer(minLength: 4)
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("High ±\(error(app.highError))").font(.caption.weight(.semibold))
                                Text("Low ±\(error(app.lowError))").font(.caption.weight(.semibold))
                            }
                        }
                    }
                    ForEach(Array(scores.enumerated()), id: \.element.id) { rank, score in
                        HStack(spacing: 12) {
                            Text("\(rank + 1)")
                                .font(.headline.weight(.heavy))
                                .foregroundStyle(rank == 0 ? Brand.gold : .white.opacity(0.7))
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(score.model.name).font(.subheadline.weight(.bold))
                                    if rank == 0 {
                                        Text("Best locally")
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Brand.gold.opacity(0.25), in: Capsule())
                                            .foregroundStyle(Brand.gold)
                                    }
                                }
                                Text("\(score.days)d · \(Int((score.within2C * 100).rounded()))% within 2° · RMSE \(error(score.rmse))")
                                    .font(.caption).foregroundStyle(.white.opacity(0.7))
                            }
                            Spacer(minLength: 4)
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("High ±\(error(score.highError))").font(.caption.weight(.semibold))
                                Text("Low ±\(error(score.lowError))").font(.caption.weight(.semibold))
                            }
                        }
                    }
                }
            } header: {
                SkySectionHeader(title: "Model performance & history", systemImage: "target")
            } footer: {
                Text(footer).foregroundStyle(.white.opacity(0.8))
            }
            .glassRow()
        }
        .fontDesign(.rounded)
        .foregroundStyle(.white)
        .skyBackground(.partlyCloudy, isDay: true)
        .navigationTitle("Forecast accuracy")
        .skyTitle("Forecast accuracy")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            log = AccuracyTracker.log
            rain = RainScorecardStore.card
        }
    }

    /// Next 2 hours, graded two hours later against your reports, the home gauges and the radar.
    @ViewBuilder private var rainSection: some View {
        let now = Date()
        let summary = rain.summary(now: now)
        let recent = Array(rain.graded(now: now).prefix(8))
        Section {
            if recent.isEmpty {
                Text("Khan Weather writes down what Next 2 hours says each time it refreshes here, then checks it two hours later against your own reports and the nearby home rain gauges. Results show here once the app has been open again after the first two hours.")
                    .font(.subheadline.weight(.medium))
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(summary.checked == 0 ? "No calls checked yet" : "\(summary.right) of \(summary.checked) calls right")
                        .font(.headline.weight(.heavy))
                        .foregroundStyle(Brand.gold)
                    Text(rainTally(summary)).font(.caption).foregroundStyle(.white.opacity(0.7))
                }
                ForEach(recent, id: \.call.time) { g in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(g.call.time.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                                .font(.subheadline.weight(.bold))
                            Text(g.call.wet ? "Said rain" : "Said dry")
                                .font(.caption).foregroundStyle(.white.opacity(0.7))
                        }
                        Spacer(minLength: 4)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(verdictText(g.verdict)).font(.caption.weight(.semibold))
                                .foregroundStyle(verdictColor(g.verdict))
                            if let reason = g.reason {
                                Text(reason).font(.caption2).foregroundStyle(.white.opacity(0.7))
                            }
                        }
                    }
                }
            }
        } header: {
            SkySectionHeader(title: "Rain calls, next 2 hours", systemImage: "cloud.rain")
        } footer: {
            Text(rainFooter(summary)).foregroundStyle(.white.opacity(0.8))
        }
        .glassRow()
    }

    private func rainTally(_ s: RainScorecard.Summary) -> String {
        var parts: [String] = []
        if s.missedRain > 0 { parts.append("\(s.missedRain) missed rain") }
        if s.falseAlarm > 0 { parts.append("\(s.falseAlarm) false alarm\(s.falseAlarm == 1 ? "" : "s")") }
        if s.unclear > 0 { parts.append("\(s.unclear) with nothing to check against") }
        return parts.isEmpty ? "No misses" : parts.joined(separator: " · ")
    }

    private func rainFooter(_ s: RainScorecard.Summary) -> String {
        let radar = s.radarOnly > 0
            ? " The radar showed rain the ground didn't get on \(s.radarOnly) call\(s.radarOnly == 1 ? "" : "s")."
            : ""
        return "Your own reports count first, then two or more home rain gauges. Only checks while the app is open at your current location, over the last \(RainScorecard.keepDays) days.\(radar)"
    }

    private func verdictText(_ v: RainScorecard.Verdict) -> String {
        switch v {
        case .right: return "Right"
        case .missedRain: return "Missed rain"
        case .falseAlarm: return "False alarm"
        case .unclear: return "Can't tell"
        }
    }

    private func verdictColor(_ v: RainScorecard.Verdict) -> Color {
        switch v {
        case .right: return .green
        case .missedRain, .falseAlarm: return .orange
        case .unclear: return .white.opacity(0.6)
        }
    }

    private var footer: String {
        let station = log.observed.last.map { " Checked against \($0.station)." } ?? ""
        return "Tracks your current location over the last \(AccuracyLog.keepDays) days.\(station) Smaller is better."
    }

    /// An error in the user's temperature unit, one decimal.
    private func error(_ celsius: Double) -> String {
        let fahrenheit = UnitSettings.current.temperature != .celsius
        let value = fahrenheit ? celsius * 9 / 5 : celsius
        return String(format: "%.1f°", value)
    }
}

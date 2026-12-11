import Foundation

/// One home rain gauge's last hour, kept so the Stations list can show each one.
public struct GaugeReading: Codable, Equatable, Sendable {
    /// "Home station in Milton".
    public var name: String
    public var distanceKm: Double
    /// Rain caught in the last hour, mm.
    public var mm: Double
    public var observedAt: Date

    public init(name: String, distanceKm: Double, mm: Double, observedAt: Date) {
        self.name = name
        self.distanceKm = distanceKm
        self.mm = mm
        self.observedAt = observedAt
    }
}

/// A station or airport within `Observation.drizzleReachKm` reporting rain, drizzle or snow.
public struct StationReport: Codable, Equatable, Sendable {
    /// Plain name, the same as in `nearbyWetStations` ("Burlington Pier").
    public var name: String
    public var distanceKm: Double
    public var condition: WeatherCondition
    public var observedAt: Date?

    public init(name: String, distanceKm: Double, condition: WeatherCondition, observedAt: Date? = nil) {
        self.name = name
        self.distanceKm = distanceKm
        self.condition = condition
        self.observedAt = observedAt
    }
}

/// One line in the list behind a box under Next 2 hours (tap Models or Stations).
public struct NowcastSourceRow: Equatable, Sendable, Identifiable {
    public let id: String
    /// "European (ECMWF)", "Home station in Milton", "Burlington Pier".
    public let title: String
    /// "Rain from 4:00 pm", "Dry", "0.4 mm", "Light rain".
    public let value: String
    /// "1.2 mm over the 2 hours", "3 km away, 3:21 pm".
    public let detail: String?
    public let wet: Bool
    /// Says the same as the card's headline (wet or dry), and counts toward it.
    public let agrees: Bool
    /// Counts toward the headline. A rain report over 10 km away doesn't while the gauges here are dry.
    public let counted: Bool
    /// Why it differs from the headline or doesn't count.
    public let note: String?

    public init(id: String, title: String, value: String, detail: String?, wet: Bool, agrees: Bool,
                counted: Bool = true, note: String? = nil) {
        self.id = id
        self.title = title
        self.value = value
        self.detail = detail
        self.wet = wet
        self.agrees = agrees
        self.counted = counted
        self.note = note
    }
}

/// The list behind the Models or Stations box: a summary line, one row per source, and how it's read.
public struct NowcastSourceList: Equatable, Sendable, Identifiable {
    public let title: String
    public let summary: String
    public let rows: [NowcastSourceRow]
    public let footnote: String?
    public var id: String { title }

    public init(title: String, summary: String, rows: [NowcastSourceRow], footnote: String?) {
        self.title = title
        self.summary = summary
        self.rows = rows
        self.footnote = footnote
    }
}

public extension Forecast {
    static let differsNote = "Differs from the line above"

    /// Each model's call for the next two hours and how much rain or snow it has, for the list behind
    /// the Models box. 11 Dec, 8:45 am in Milton: the box said rain while only 4 of 10 models had any;
    /// the list shows which ones. `time` writes a clock time the way the app's setting asks.
    func nowcastModelList(at now: Date = Date(), time: @escaping (Date) -> String) -> NowcastSourceList? {
        let slots = nowcastSlots(at: now)
        guard !slots.isEmpty else { return nil }
        let headlineWet = nowcast(at: now) != nil
        let end = now.addingTimeInterval(Self.nowcastWindow)
        var rows: [NowcastSourceRow] = []
        func call(_ first: Date, _ noun: String) -> String {
            first <= now.addingTimeInterval(5 * 60) ? "\(noun) now" : "\(noun) from \(time(first))"
        }

        // The 15-minute data the Models box itself reads.
        if let ev = nowcastEvidence {
            let wet = (ev.modelFirstWet.map { $0 < end }) ?? false
            rows.append(NowcastSourceRow(
                id: "minutely", title: "15-minute forecast",
                value: wet ? call(ev.modelFirstWet!, ev.modelKind?.noun ?? "Rain") : "Dry",
                detail: "What the Models box shows",
                wet: wet, agrees: wet == headlineWet, note: wet == headlineWet ? nil : Self.differsNote))
        }

        // Each model in the blend, hour by hour over the next two hours.
        let window = hourly.filter { $0.time.addingTimeInterval(3600) > now && $0.time < end }.sorted { $0.time < $1.time }
        var totals: [String: Double] = [:]
        var firstWet: [String: (time: Date, hour: HourlyForecast)] = [:]
        for h in window {
            for (model, mm) in h.modelPrecipitation ?? [:] {
                totals[model, default: 0] += max(0, mm)
                if mm >= ModelBlend.wetHourMm, firstWet[model] == nil { firstWet[model] = (max(h.time, now), h) }
            }
        }
        let models = totals.keys.sorted { a, b in
            let wa = firstWet[a] != nil, wb = firstWet[b] != nil
            if wa != wb { return wa }
            if totals[a]! != totals[b]! { return totals[a]! > totals[b]! }
            return Self.modelName(a) < Self.modelName(b)
        }
        for model in models {
            let total = totals[model] ?? 0
            let first = firstWet[model]
            let noun: String
            switch first?.hour.precipitationKind {
            case .snow?: noun = "Snow"
            case .mixed?: noun = "Rain and snow"
            default: noun = "Rain"
            }
            let wet = first != nil
            rows.append(NowcastSourceRow(
                id: model, title: Self.modelName(model),
                value: first.map { call($0.time, noun) } ?? "Dry",
                detail: total >= 0.05 ? "\(WeatherFormat.precipitationAmount(total)) over the 2 hours" : nil,
                wet: wet, agrees: wet == headlineWet, note: wet == headlineWet ? nil : Self.differsNote))
        }

        let n = models.count
        let wetCount = firstWet.count
        let summary: String
        if n == 0 {
            summary = "Model-by-model rain isn't available here, only the 15-minute forecast."
        } else if wetCount == 0 {
            summary = "None of the \(n) models have rain or snow in the next 2 hours."
        } else {
            summary = "\(wetCount) of \(n) models have rain or snow in the next 2 hours."
        }
        return NowcastSourceList(
            title: "Models", summary: summary, rows: rows,
            footnote: "A model counts as wet from \(WeatherFormat.precipitationAmount(ModelBlend.wetHourMm)) in an hour. Next 2 hours also weighs radar and the rain gauges near you, so it can differ from most models.")
    }

    /// Each rain gauge near you and each station reporting rain, drizzle or snow, for the list behind
    /// the Stations box, with the ones that don't count marked (rain reported over 10 km away while
    /// the gauges here are dry, see `rainReportsHere`).
    func nowcastStationList(at now: Date = Date(), time: @escaping (Date) -> String) -> NowcastSourceList? {
        guard let o = observation, !nowcastSlots(at: now).isEmpty else { return nil }
        let headlineWet = nowcast(at: now) != nil
        let dryHere = o.gaugesSayDry && current.temperature > 1
        var rows: [NowcastSourceRow] = []
        func detail(_ km: Double?, _ at: Date?) -> String? {
            let parts = [km.map { "\(WeatherFormat.roughDistance($0)) away" }, at.map(time)].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        }

        // Rain gauges: Netatmo home stations, or the official station's own gauge.
        var gauges = o.rainGaugeReadings ?? []
        if gauges.isEmpty, (o.rainGauges ?? 0) > 0, let mm = o.rainLastHourMm {
            gauges = [GaugeReading(name: WeatherFormat.plainStationName(o.stationName), distanceKm: o.distanceKm ?? 0,
                                   mm: mm, observedAt: o.observedAt)]
        }
        for (i, g) in gauges.sorted(by: { $0.distanceKm < $1.distanceKm }).enumerated() {
            let wet = g.mm >= 0.1
            rows.append(NowcastSourceRow(
                id: "gauge-\(i)", title: g.name,
                value: wet ? "\(WeatherFormat.precipitationAmount(g.mm)) last hour" : "Dry last hour",
                detail: detail(g.distanceKm, g.observedAt),
                wet: wet, agrees: wet == headlineWet, note: wet == headlineWet ? nil : Self.differsNote))
        }

        // The sky station within 10 km, when it reports rain or snow itself.
        if let c = o.condition, c.isPrecipitation, o.skyIsLocal {
            let name = WeatherFormat.plainStationName(o.skyStationName ?? o.stationName)
            rows.append(NowcastSourceRow(
                id: "sky", title: name, value: o.conditionText ?? c.description,
                detail: detail(o.skyStationName == nil ? o.distanceKm : o.skyDistanceKm, o.observedAt),
                wet: true, agrees: headlineWet, note: headlineWet ? nil : Self.differsNote))
        }

        // Stations and airports farther out reporting rain, drizzle or snow.
        let counting = Set(rainReportsHere)
        for (i, r) in (o.stationReports ?? []).sorted(by: { $0.distanceKm < $1.distanceKm }).enumerated() {
            let drizzle = r.name == o.nearbyDrizzleStation
            let snow = !r.condition.isRainLike
            let counted: Bool
            var note: String?
            if drizzle {
                counted = true
                note = "Counts: drizzle is too light for gauges and radar"
            } else if snow {
                counted = snowAirNow && (o.nearbySnowStations ?? []).contains(r.name)
                if !counted { note = "Not counted: too warm for snow here" }
            } else {
                counted = counting.contains(r.name)
                if !counted {
                    note = dryHere && r.distanceKm > Observation.localRadiusKm
                        ? "Not counted: over \(WeatherFormat.roughDistance(Observation.localRadiusKm)) away, and the gauges here are dry"
                        : "Not counted"
                }
            }
            if counted, !headlineWet, note == nil { note = Self.differsNote }
            rows.append(NowcastSourceRow(
                id: "report-\(i)", title: r.name, value: r.condition.description,
                detail: detail(r.distanceKm, r.observedAt),
                wet: true, agrees: counted && headlineWet, counted: counted, note: note))
        }

        // Each gauge when the home stations sent them one by one; otherwise only the count and the wettest.
        let listed = !(o.rainGaugeReadings ?? []).isEmpty
        let n = listed ? gauges.count : (o.rainGauges ?? 0)
        let peak = gauges.map(\.mm).max() ?? 0
        let wetGauges = gauges.filter { $0.mm >= 0.1 }.count
        let summary: String
        if n == 0 {
            summary = "No rain gauges report near you."
        } else if peak < 0.1 {
            summary = n == 1 ? "The rain gauge near you was dry in the last hour."
                : "All \(n) rain gauges near you were dry in the last hour."
        } else if listed || n == 1 {
            summary = "\(wetGauges) of \(n) rain gauge\(n == 1 ? "" : "s") near you caught rain in the last hour."
        } else {
            summary = "Rain gauges near you caught up to \(WeatherFormat.precipitationAmount(peak)) in the last hour."
        }
        return NowcastSourceList(
            title: "Stations", summary: summary, rows: rows,
            footnote: "Rain gauges within \(WeatherFormat.roughDistance(Observation.localRadiusKm)) decide. While they're dry, rain reported farther away doesn't count, except drizzle, which is too light for gauges and radar to catch.")
    }

    /// "European (ECMWF)" for "ecmwf_ifs025".
    static func modelName(_ raw: String) -> String { WeatherModel(rawValue: raw)?.name ?? raw }

    /// How far ahead Next 2 hours (the 15-minute nowcast) reaches from `now`, in seconds. Heads-ups
    /// planned from the hourly forecast start after it, so they can't contradict "Dry for at least
    /// the next 2 hours" on screen (11 Dec: the hourly forecast had rain the nowcast had set aside).
    func nowcastReach(at now: Date = Date()) -> TimeInterval {
        guard let last = nowcastSlots(at: now).last else { return 0 }
        return max(0, last.time.addingTimeInterval(900).timeIntervalSince(now))
    }

    /// What backs a "rain starting" heads-up, or nil when it rests on too little to send.
    /// Sent when the models and radar agree: most models wet around the start and a radar echo
    /// arriving, or most models wet where there's no radar look-ahead. A national radar's own
    /// extrapolation (ECCC, MET Norway, DWD) or a family report is enough by itself. Radar motion
    /// alone (RainViewer) against most models isn't: 11 Dec, 7:03 am in Milton it put rain 10
    /// minutes away with every model and gauge dry.
    func rainStartBacking(_ nowcast: Nowcast, now: Date = Date()) -> RainStartBacking? {
        guard case .starting(let minutes) = nowcast.change else { return nil }
        let start = now.addingTimeInterval(Double(minutes) * 60)
        let counts = hourly
            .filter { $0.time.addingTimeInterval(3600) > start && $0.time < start.addingTimeInterval(3600) }
            .compactMap { h -> (wet: Int, of: Int)? in
                guard let n = h.modelCount, n >= 3, let w = h.modelsWet else { return nil }
                return (w, n)
            }
        let best = counts.max { Double($0.wet) / Double($0.of) < Double($1.wet) / Double($1.of) }
        let modelsAgree = best.map { Double($0.wet) / Double($0.of) >= Self.modelsWetDrizzleShare }
        let ev = nowcastEvidence
        let echo = radar?.isPrecipitating == true
            || (ev?.radarFirstEcho.map { $0 <= start.addingTimeInterval(30 * 60) } ?? false)
        let national = ev?.radarSource.map { RelayNowcast.nationalRadarSources.contains($0) } ?? false
        let lookAhead = ev?.radarSource != nil
        let report = ev?.reportWet == true

        let backed = report
            || (echo && modelsAgree != false)
            || (echo && national)
            || (!lookAhead && modelsAgree != false)
        guard backed else { return nil }
        return RainStartBacking(modelsWet: best?.wet, modelCount: best?.of, radar: echo, report: report,
                                modelsAgree: modelsAgree == true)
    }
}

/// Why a "rain starting" heads-up was sent, for its last sentence.
public struct RainStartBacking: Equatable, Sendable {
    public var modelsWet: Int?
    public var modelCount: Int?
    public var radar: Bool
    public var report: Bool
    public var modelsAgree: Bool

    /// "7 of 10 models agree, and radar shows it coming." nil when there's nothing to name.
    public var text: String? {
        var parts: [String] = []
        if modelsAgree, let w = modelsWet, let n = modelCount { parts.append("\(w) of \(n) models agree") }
        if radar { parts.append(parts.isEmpty ? "Radar shows it coming" : "radar shows it coming") }
        if report, parts.isEmpty { parts.append("A report nearby says it has started") }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: ", and ") + "."
    }
}

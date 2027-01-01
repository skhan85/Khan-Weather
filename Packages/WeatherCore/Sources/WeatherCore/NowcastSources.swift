import Foundation

/// What each source said about the next two hours before they were merged into `minutely`, so
/// Next 2 hours can show "Radar: Dry · Models: Rain in 40 min · Stations: Drizzle at Pearson".
/// Filled in while the forecast is put together (`applyingRadarNowcast`, `applyingReports`).
public struct NowcastEvidence: Codable, Equatable, Sendable {
    /// The models' own 15-minute data: when it first turns wet (nil: dry for the window).
    public var modelFirstWet: Date?
    public var modelKind: Nowcast.Kind?
    /// The relay's radar extrapolation (ECCC, MET Norway or RainViewer motion): its name and the
    /// first frame with rain or snow over the spot. nil source means no radar answer here.
    public var radarSource: String?
    public var radarFirstEcho: Date?
    /// The newest family report that holds here.
    public var reportText: String?
    public var reportTime: Date?
    public var reportMine: Bool?
    public var reportWet: Bool?
    /// What the relay's second look at a "that's wrong" report found, for the Now card
    /// (`ReportCheck.line`). Only for this phone's own report.
    public var reportCheck: String?
    /// The radar was asked for this spot and nothing came back: no checked reading over the spot
    /// and no extrapolation from the relay. Next 2 hours then shows a "No reading" Radar box, so a
    /// "Dry" headline doesn't look like the radar agreed. 13 Dec, 7:18 am in Milton: neither radar
    /// answered, the card said "Dry for at least the next 2 hours" with no Radar box at all, and
    /// AccuWeather's radar showed rain over the town.
    public var radarNoReading: Bool?

    public init(modelFirstWet: Date? = nil, modelKind: Nowcast.Kind? = nil, radarSource: String? = nil,
                radarFirstEcho: Date? = nil) {
        self.modelFirstWet = modelFirstWet
        self.modelKind = modelKind
        self.radarSource = radarSource
        self.radarFirstEcho = radarFirstEcho
    }

    /// Lightest echo (mm/h, or cm/h of snow) that counts as rain or snow on the chip: the same
    /// floor `applyingRadarNowcast` uses in damp air.
    static let echoFloor = 0.2

    /// From the models' 15-minute slots, before radar, gauges and reports touch them.
    static func models(_ slots: [PrecipitationSlot], from start: Date) -> NowcastEvidence {
        let window = slots.filter { $0.time.addingTimeInterval(900) > start && $0.time < start.addingTimeInterval(Forecast.nowcastWindow) }
            .sorted { $0.time < $1.time }
        guard let i = window.firstIndex(where: \.isWet) else { return NowcastEvidence() }
        let run = window[i...].prefix { $0.isWet }
        return NowcastEvidence(modelFirstWet: window[i].time, modelKind: Nowcast.kind(of: run))
    }

    /// First relay frame at or after `from` with an echo over the spot that reaches the ground by
    /// the same rule `applyingRadarNowcast` uses: in dry air (under 80%) light rain echoes
    /// evaporate on the way down, so rain needs 1 mm/h; in saturated air 0.2 counts; else 0.5.
    static func firstEcho(_ nc: RelayNowcast, from: Date, until: Date, humidity: Double = 100,
                          temperature: Double = 5, snowy: Bool? = nil,
                          snowFloor: Double = Forecast.snowEchoFloor) -> Date? {
        let damp = humidity >= Forecast.dampEchoHumidity
        return nc.slots.filter { $0.epoch >= from.timeIntervalSince1970 - 300 && $0.epoch < until.timeIntervalSince1970 }
            .sorted { $0.epoch < $1.epoch }
            .first { f in
                let snow = (snowy ?? (temperature <= 1)) && f.snow_cmh > 0
                let floor = snow ? snowFloor : humidity < 80 ? 1.0 : damp ? echoFloor : 0.5
                return max(f.rain_mmh, f.snow_cmh, f.precip_mmh) >= floor
            }
            .map { Date(timeIntervalSince1970: $0.epoch) }
    }
}

/// One chip under Next 2 hours: a source and what it says.
public struct NowcastChip: Equatable, Sendable, Identifiable {
    public enum Source: String, Sendable { case radar = "Radar", models = "Models", stations = "Stations", reports = "Reports" }
    public let source: Source
    /// "Dry", "Rain now", "Rain in 40 min", "Drizzle".
    public let value: String
    /// Smaller line: "ECCC radar", "Pearson, 25 km", "You, 5 min ago".
    public let detail: String?
    /// Says rain or snow within the two hours.
    public let wet: Bool
    /// Says the same as the card's headline (wet or dry).
    public let agrees: Bool
    public var id: String { source.rawValue }

    public init(source: Source, value: String, detail: String?, wet: Bool, agrees: Bool) {
        self.source = source
        self.value = value
        self.detail = detail
        self.wet = wet
        self.agrees = agrees
    }
}

public extension Forecast {
    /// "Dry for at least the next 2 hours", or "Dry for the next 45 min" when the 15-minute data
    /// ends sooner. nil when rain or snow is due (then `nowcast()` has the line) or there's no data.
    func dryHeadline(at now: Date = Date()) -> String? {
        let slots = nowcastSlots(at: now)
        guard let last = slots.last, nowcast(at: now) == nil else { return nil }
        let end = last.time.addingTimeInterval(900)
        let minutes = Int(end.timeIntervalSince(now) / 60)
        if minutes >= 115 { return "Dry for at least the next 2 hours" }
        return "Dry for the next \(Nowcast.duration(max(5, minutes / 5 * 5)))"
    }

    /// What radar, the models, nearby stations and family reports each say, in that order.
    /// Sources with nothing to say here (no radar outside its coverage, no stations) are left out.
    func nowcastChips(at now: Date = Date()) -> [NowcastChip] {
        let slots = nowcastSlots(at: now)
        guard !slots.isEmpty else { return [] }
        let headlineWet = nowcast(at: now) != nil
        let end = now.addingTimeInterval(Self.nowcastWindow)
        let ev = nowcastEvidence
        var chips: [NowcastChip] = []
        func add(_ source: NowcastChip.Source, _ value: String, _ detail: String?, wet: Bool) {
            chips.append(NowcastChip(source: source, value: value, detail: detail, wet: wet, agrees: wet == headlineWet))
        }
        func noun(at date: Date) -> String {
            let slot = slots.last { $0.time <= date } ?? slots[0]
            if slot.isWet { return slot.kind == .snow ? "Snow" : slot.kind == .mixed ? "Rain and snow" : "Rain" }
            return current.temperature <= 0 ? "Snow" : "Rain"
        }
        func when(_ date: Date, _ noun: String) -> String {
            date <= now.addingTimeInterval(5 * 60) ? "\(noun) now" : "\(noun) in \(Nowcast.duration(Nowcast.minutes(from: now, to: date)))"
        }

        // Radar: the checked reading over the spot first, then the extrapolation.
        if let radar, radar.isPrecipitating {
            add(.radar, "\(radar.isSnowing ? "Snow" : radar.rainMmPerHour < Self.drizzleRate ? "Light rain" : "Rain") now",
                WeatherFormat.precipitationRate(radar), wet: true)
        } else if let first = ev?.radarFirstEcho, first < end {
            add(.radar, when(max(first, now.addingTimeInterval(6 * 60)), noun(at: first)), ev?.radarSource.map(Self.radarName), wet: true)
        } else if let source = ev?.radarSource {
            add(.radar, "Dry", Self.radarName(source), wet: false)
        } else if radar != nil {
            // Only the reading over the spot came back, dry, with no look-ahead (1 Jan 2027, Milton:
            // no Radar box at all under "Rain starting in about 5 min").
            add(.radar, "Dry", "Over this spot", wet: false)
        } else if ev?.radarNoReading == true {
            // Grey, like a box that disagrees: it says nothing either way.
            chips.append(NowcastChip(source: .radar, value: "No reading", detail: "Radar didn't answer", wet: false, agrees: false))
        }

        // Models: their own 15-minute data before radar and stations.
        if let ev {
            if let first = ev.modelFirstWet, first < end {
                let n = ev.modelKind?.noun ?? "Rain"
                var detail: String? = nil
                if let h = hourly.last(where: { $0.time <= max(first, now) }), let count = h.modelCount, let w = h.modelsWet, count >= 2 {
                    detail = "\(w) of \(count) agree"
                }
                add(.models, when(first, n), detail, wet: true)
            } else if let split = modelsSplit(from: now, until: end) {
                // The blend's 15-minute data stays under the wet line, but some models still have
                // rain in these hours. 23 Dec, 11:14 pm in Milton: the chip said "Dry" while the
                // Canadian high-res model and ECMWF both had light rain and it was drizzling.
                let most = split.wet * 2 >= split.of
                add(.models, most ? "Light rain" : "Mostly dry", "\(split.wet) of \(split.of) show rain", wet: most)
            } else {
                add(.models, "Dry", nil, wet: false)
            }
        }

        // Stations: gauges and nearby reports of rain or drizzle.
        if let o = observation {
            if let name = o.nearbyDrizzleStation {
                add(.stations, "Drizzle", [name, o.nearbyDrizzleKm.map { WeatherFormat.roughDistance($0) }].compactMap { $0 }.joined(separator: ", "), wet: true)
            } else if case let snow = snowReportsHere, let name = snow.first, snowAirNow {
                add(.stations, "Snow", snow.count > 1 ? "\(name) +\(snow.count - 1)" : name, wet: true)
            } else if let name = rainReportsHere.first {
                let more = rainReportsHere.count - 1
                add(.stations, "Rain", more > 0 ? "\(name) +\(more)" : name, wet: true)
            } else if let mm = o.rainLastHourMm, mm >= 0.1, (o.rainGauges ?? 0) > 0 {
                add(.stations, "Rain", "\(WeatherFormat.precipitationAmount(mm)) last hour", wet: true)
            } else if o.condition?.isPrecipitation == true, o.skyIsLocal {
                add(.stations, o.conditionText ?? o.condition?.description ?? "Rain", o.skyStationName.map { WeatherFormat.plainStationName($0) }, wet: true)
            } else if o.gaugesSayDry, current.temperature > 1 {
                let n = o.rainGauges ?? 0
                add(.stations, "Dry", "\(n) rain gauge\(n == 1 ? "" : "s")", wet: false)
            } else {
                // Below freezing the gauges can't catch snow, so they don't make it "Dry".
                add(.stations, "Dry", current.temperature > 1 ? "None reporting rain" : "No snow reported", wet: false)
            }
        }

        // A family report from the last 45 minutes.
        if let text = ev?.reportText, let time = ev?.reportTime {
            let mins = max(0, Int(now.timeIntervalSince(time) / 60))
            let who = ev?.reportMine == true ? "You" : "Nearby"
            add(.reports, text, "\(who), \(mins < 1 ? "just now" : "\(mins) min ago")", wet: ev?.reportWet == true)
        }
        return chips
    }

    /// The hour from now to `until` with the most of the blend's models (at least 3) showing
    /// measurable rain, when at least one does: (models wet, models). nil when every model is dry.
    func modelsSplit(from now: Date, until end: Date) -> (wet: Int, of: Int)? {
        hourly.filter { $0.time.addingTimeInterval(3600) > now && $0.time < end }
            .compactMap { h -> (wet: Int, of: Int)? in
                guard let n = h.modelCount, n >= 3, let w = h.modelsWet, w > 0 else { return nil }
                return (w, n)
            }
            .max { Double($0.wet) / Double($0.of) < Double($1.wet) / Double($1.of) }
    }

    /// Notes that the radar was asked for this spot and gave nothing back (`NowcastEvidence.radarNoReading`).
    /// Call after `applyingRadarNowcast`, once both the radar check and the relay have answered or timed out.
    func markingRadarNoReading(_ noReading: Bool) -> Forecast {
        guard noReading else { return self }
        var copy = self
        var evidence = copy.nowcastEvidence ?? NowcastEvidence()
        evidence.radarNoReading = true
        copy.nowcastEvidence = evidence
        return copy
    }

    /// True when the radar covers `coordinate`, both radar answers are in (or timed out), and neither
    /// gave anything: no checked reading over the spot and no relay extrapolation with frames.
    static func radarGaveNoReading(covered: Bool, checkDone: Bool, relayDone: Bool,
                                   check: RadarNow?, relayHasFrames: Bool) -> Bool {
        covered && checkDone && relayDone && check == nil && !relayHasFrames
    }

    /// "ECCC radar", "MET Norway radar", "Radar motion".
    static func radarName(_ source: String) -> String {
        if source.hasPrefix("ECCC") { return "ECCC radar" }
        if source.hasPrefix("MET Norway") { return "MET Norway radar" }
        if source.localizedCaseInsensitiveContains("rainviewer") || source.localizedCaseInsensitiveContains("motion") { return "Radar motion" }
        if source.localizedCaseInsensitiveContains("xweather") { return "Xweather nowcast" }
        return source
    }
}

public extension WeatherFormat {
    /// "1.2 mm/h", "0.04 in/h", "0.5 cm/h" for a radar reading.
    static func precipitationRate(_ radar: RadarNow, unit: PrecipitationUnit = UnitSettings.current.precipitation) -> String {
        if radar.isSnowing {
            return unit == .inches ? String(format: "%.1f in/h", radar.snowCmPerHour / 2.54) : String(format: "%.1f cm/h", radar.snowCmPerHour)
        }
        return unit == .inches ? String(format: "%.2f in/h", radar.rainMmPerHour / 25.4) : String(format: "%.1f mm/h", radar.rainMmPerHour)
    }

    /// "0.4 mm", "0.02 in".
    static func precipitationAmount(_ mm: Double, unit: PrecipitationUnit = UnitSettings.current.precipitation) -> String {
        unit == .inches ? String(format: "%.2f in", mm / 25.4) : String(format: "%.1f mm", mm)
    }
}

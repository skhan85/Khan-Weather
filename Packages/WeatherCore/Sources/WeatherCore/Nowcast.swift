import Foundation

/// "Rain starting in about 20 min" style summary of the next two hours.
public struct Nowcast: Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case rain, snow, mixed

        public var noun: String {
            switch self {
            case .rain: return "Rain"
            case .snow: return "Snow"
            case .mixed: return "Rain and snow"
            }
        }
    }

    public enum Change: Equatable, Sendable {
        case starting(minutes: Int)
        case stopping(minutes: Int)
        /// Wet now and for the whole window.
        case continuing
        /// Wet right now (e.g. from a nearby station or live radar pixel), with no model or
        /// extrapolation forecast of when it will stop.
        case now
        /// Drizzle now (the Now card says "Drizzle"), with real rain arriving in `minutes`.
        /// 6 Dec, 9:55 pm in Milton: the card said "Drizzle", Next 2 hours "Rain stopping in about
        /// 1 hr 5 min" and a notification "Rain starting in about 50 min" for the same rain.
        case heavier(minutes: Int)
    }

    public var kind: Kind
    public var change: Change
    /// With `.stopping`: minutes from now until it starts again within the two hours, nil when it
    /// stays dry. 23 Dec, 6:10 pm in Milton: "Rain stopping in about 5 min" and "Rain ends around
    /// 6:14 PM, then dry" over bars that were wet again from 7:15, while The Weather Network said
    /// "On and off rain for the next 3 hours".
    public var resumesInMinutes: Int?
    /// With `.starting`: no radar shows it coming, only the models' 15-minute rain. 1 Jan 2027, 3:11 pm
    /// in Milton: "Rain starting in about 5 min" and "Dry until about 3:16 PM" with no radar reading
    /// at all, and it stayed dry. Models know the hour, not the minute, so the line gives no countdown.
    public var unconfirmed: Bool

    public init(kind: Kind, change: Change, resumesInMinutes: Int? = nil, unconfirmed: Bool = false) {
        self.kind = kind
        self.change = change
        self.resumesInMinutes = resumesInMinutes
        self.unconfirmed = unconfirmed
    }

    /// "Rain possible within the hour" for an unconfirmed start.
    var possibleText: String? {
        guard unconfirmed, case .starting(let m) = change else { return nil }
        return "\(kind.noun) possible \(m <= 60 ? "within the hour" : "in the next 2 hours")"
    }

    /// "rain", "snow", "rain and snow" for the middle of a sentence.
    var lowerNoun: String { kind.noun.lowercased() }

    public var text: String {
        if let possibleText { return possibleText }
        switch change {
        case .starting(let m): return "\(kind.noun) starting in about \(Self.duration(m))"
        case .stopping where resumesInMinutes != nil: return "On and off \(lowerNoun) for the next 2 hours"
        case .stopping(let m): return "\(kind.noun) stopping in about \(Self.duration(m))"
        case .continuing: return "\(kind.noun) for at least the next 2 hours"
        case .now: return "\(kind.noun) now"
        case .heavier(let m): return "Drizzle now, rain in about \(Self.duration(m))"
        }
    }

    /// Fits a small widget: "Rain in 25 min", "Snow ends in 1 hr".
    public var shortText: String {
        if unconfirmed, case .starting = change { return "\(kind.noun) possible" }
        switch change {
        case .starting(let m): return "\(kind.noun) in \(Self.duration(m))"
        case .stopping where resumesInMinutes != nil: return "On and off \(lowerNoun)"
        case .stopping(let m): return "\(kind.noun) ends in \(Self.duration(m))"
        case .continuing: return "\(kind.noun) next 2 hr"
        case .now: return "\(kind.noun) now"
        case .heavier(let m): return "Rain in \(Self.duration(m))"
        }
    }

    /// "20 min", "1 hr", "1 hr 15 min".
    static func duration(_ minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        switch (h, m) {
        case (0, _): return "\(m) min"
        case (_, 0): return "\(h) hr"
        default: return "\(h) hr \(m) min"
        }
    }

    static func kind(of slots: some Sequence<PrecipitationSlot>) -> Kind {
        var rain = 0.0, snow = 0.0
        for s in slots { rain += s.rain; snow += s.snowfall }
        switch PrecipitationSlot.kind(rain: rain, snowfall: snow) {
        case .rain: return .rain
        case .snow: return .snow
        case .mixed: return .mixed
        }
    }

    /// Minutes until the change, nil while it rains or snows on through the window.
    public var minutesUntilChange: Int? {
        if unconfirmed, case .starting = change { return nil }
        switch change {
        case .starting(let m), .stopping(let m), .heavier(let m): return m
        case .continuing, .now: return nil
        }
    }

    /// Minutes from `now` to `date`, rounded to 5 and at least 5.
    static func minutes(from now: Date, to date: Date) -> Int {
        let raw = max(0, date.timeIntervalSince(now)) / 60
        return max(5, Int((raw / 5).rounded()) * 5)
    }
}

public extension Forecast {
    static let nowcastWindow: TimeInterval = 2 * 3600

    /// The 15-minute slots of the next two hours that the nowcast reads, with live gauges and
    /// radar folded into the current slot. Empty when the data is missing or stale. The bars on
    /// the main screen draw these, so they always agree with the "Rain starting in" line.
    func nowcastSlots(at now: Date = Date()) -> [PrecipitationSlot] {
        var slots = minutely
            .filter { $0.time.addingTimeInterval(900) > now && $0.time < now.addingTimeInterval(Self.nowcastWindow) }
            .sorted { $0.time < $1.time }
        // The first slot must cover "now", otherwise the data is old and we'd be guessing.
        guard !slots.isEmpty, slots[0].time <= now else { return [] }

        // Bridge live PWS rain gauges and radar directly into the current 15-minute slot.
        // Home gauges aren't heated and miss snow, so they only overrule rain, above freezing
        // (the same rule as `dryIfGaugesSay`). A trace of snow in a rain slot doesn't count as snow:
        // 11 Dec, 8:45 am in Milton, the card said "Light rain" and "Rain stopping in about 30 min"
        // with all 5 gauges dry, because the model's slot carried a trace of snow at 3°.
        let gaugesDry = localGaugesSayDry
        if gaugesDry, slots[0].isMostlyRain {
            slots[0] = PrecipitationSlot(time: slots[0].time, precipitation: 0, rain: 0, snowfall: 0)
        } else if let radar, radar.isPrecipitating, !slots[0].isWet {
            // Only the radar says it's falling now; a gauge's last hour may be rain that has stopped.
            let hourlyRate = max(radar.rainMmPerHour, radar.snowCmPerHour)
            let slotAmount = max(PrecipitationSlot.wetThreshold, hourlyRate / 4.0)
            let rainPart = radar.isRaining
                ? max(radar.isSnowing ? PrecipitationSlot.wetThreshold : slotAmount, radar.rainMmPerHour / 4.0)
                : 0
            let snowPart = radar.isSnowing
                ? max(radar.isRaining ? PrecipitationSlot.wetThreshold : slotAmount, radar.snowCmPerHour / 4.0)
                : 0
            slots[0] = PrecipitationSlot(
                time: slots[0].time,
                precipitation: max(slotAmount, rainPart + snowPart),
                rain: rainPart,
                snowfall: snowPart
            )
        }

        // With the gauges dry, rain in the next hour that only one model's 15-minute data has, while
        // fewer than half the blend's models have rain then, is set aside (8:45 am the same day:
        // "4 of 10 agree", and the second bar kept "Rain stopping in about 30 min" going).
        if gaugesDry {
            for i in slots.indices.dropFirst() where restsOnModelMinority(slots[i], now: now) {
                slots[i] = PrecipitationSlot(time: slots[i].time, precipitation: 0, rain: 0, snowfall: 0)
            }
        }

        // The Now card and this line must agree: when the card says it's raining or snowing now
        // (a nearby station's drizzle, or snow the radar can miss) but the 15-minute data is dry,
        // the current slot gets a light amount, so it reads "Rain stopping in..." rather than
        // "Rain starting in about 55 min" under "Light Rain".
        if !slots[0].isWet, current.condition.isPrecipitation {
            let snow = !current.condition.isRainLike
            // When more is due within the hour, the dry gap before it is filled too: drizzle now and
            // rain in 40 minutes reads "Rain for at least the next 2 hours", not "stopping in 15 min".
            let next = slots.firstIndex(where: \.isWet).flatMap { $0 <= Self.drizzleLeadSlots ? $0 : nil } ?? 1
            for i in 0..<next {
                slots[i] = PrecipitationSlot(time: slots[i].time, precipitation: PrecipitationSlot.wetThreshold,
                                             rain: snow ? 0 : PrecipitationSlot.wetThreshold,
                                             snowfall: snow ? PrecipitationSlot.wetThreshold / 0.7 : 0)
            }
        }

        // Each slot takes the same rain-or-snow call as its hour in the hourly list and on the Now
        // card (the models' vote, `RadarNow.typed`). Open-Meteo's 15-minute data puts a trace of snow
        // into most wet slots near 1°, which drew purple "Mixed" bars and "Rain and snow" in plain rain.
        let kindNow = modelPrecipitationKind(at: now)
        return slots.map { s in
            guard s.isWet, s.rain > 0 || s.snowfall > 0 else { return s }
            let models = modelPrecipitationKind(at: s.time)
            // A Now card that says rain or snow decides the type until the blend's own type changes, so the line can't
            // say "Snow stopping" under "Rain". 1 Jan 2027, 5:52 pm in Milton: card "Rain" at 1° (it
            // was raining), Next 2 hours "Snow stopping in about 1 hr 55 min", because the slots took
            // the wet-bulb rule on a rain-and-snow hour while the card took the blend's rain. A later hour
            // the blend calls differently (rain turning to snow as it cools) keeps its own type.
            if current.condition.isPrecipitation, s.time < now.addingTimeInterval(900) || models == nil || models == kindNow {
                if current.condition.isRainLike {
                    return PrecipitationSlot(time: s.time, precipitation: s.precipitation, rain: max(s.rain, s.precipitation), snowfall: 0)
                }
                return PrecipitationSlot(time: s.time, precipitation: s.precipitation, rain: 0,
                                         snowfall: max(s.snowfall, s.precipitation / 0.7))
            }
            let hour = hourly.last(where: { $0.time <= s.time })
            // The first hour uses the air measured now (as the Now card does); later ones the forecast's.
            let firstHour = s.time < now.addingTimeInterval(3600)
            let temp = firstHour ? current.temperature : (hour?.temperature ?? current.temperature)
            let rh = firstHour ? current.humidity : (hour?.humidity ?? current.humidity)
            let wetBulb = ModelBlend.wetBulbCelsius(temperature: temp, humidity: rh)
            let snowNearby = firstHour && snowReportedNearby
            guard models != nil || wetBulb >= 3 || (snowNearby && wetBulb <= RadarNow.snowWetBulb) else { return s }
            let typed = RadarNow(rainMmPerHour: s.rain, snowCmPerHour: s.snowfall, time: s.time)
                .typed(byTemperature: temp, humidity: rh, models: models, snowNearby: snowNearby)
            guard typed.snowCmPerHour == 0 || typed.rainMmPerHour == 0 else { return s }
            if typed.snowCmPerHour == 0 {
                return PrecipitationSlot(time: s.time, precipitation: s.precipitation, rain: max(s.rain, s.precipitation), snowfall: 0)
            }
            return PrecipitationSlot(time: s.time, precipitation: s.precipitation, rain: 0,
                                     snowfall: max(s.snowfall, s.precipitation / 0.7))
        }
    }

    /// The Now card follows the first 15 minutes of Next 2 hours when those are wet and the card
    /// isn't: 27 Nov, 8:54 am in Milton, the card said "Overcast" (the model's sky) under "Rain for
    /// at least the next 2 hours" while it drizzled. The radar over the spot showed nothing:
    /// drizzle falls from cloud too low for it to see.
    func agreeingNowWithNowcast(at now: Date = Date()) -> Forecast {
        withSteadySkies().nowFollowingNowcast(at: now)
    }

    private func nowFollowingNowcast(at now: Date) -> Forecast {
        guard !current.condition.isPrecipitation, current.condition != .thunderstorm,
              current.condition != .thunderstormHail else { return self }
        let slots = nowcastSlots(at: now)
        guard let first = slots.first, first.isWet else {
            return flurriesRadarCantSee(slots: slots) ?? drizzlingRadarCantSee(slots: slots)
        }
        var copy = self
        let text: String
        switch first.kind {
        case .snow:
            copy.current.condition = .snow
            text = RadarNow.snowDescription(cmPerHour: first.snowfall * 4)
        case .mixed:
            copy.current.condition = current.temperature <= 0 ? .freezingRain : .rain
            text = "Rain and snow"
        case .rain:
            let rate = max(first.rain, first.precipitation) * 4
            copy.current.condition = rate < 0.5 ? .drizzle : .rain
            text = rate < 0.5 ? "Drizzle" : rate < 2.5 ? "Light rain" : rate < 7.6 ? "Moderate rain" : "Heavy rain"
        }
        copy.observation?.conditionText = text
        return copy
    }

    /// Flurries that the radar over the spot doesn't show. 7 Dec, 4:05 pm in Milton: flurrying at 3.8°
    /// in dry air (64-79%), Pearson reporting snow showers, light snow echoes coming and going around
    /// the spot, and the card said "Cloudy". Snow showers are patchy and flurries fall from echoes too
    /// light for the radar to be sure of, so all of these together say it's flurrying:
    /// - snow reported at a station or airport within 40 km in the last 90 minutes that still counts
    ///   here (`snowReportsHere`);
    /// - air that keeps snow frozen here (`RadarNow.isSnow`);
    /// - some cloud, and snow due within the hour or most models with snow falling now.
    func flurriesRadarCantSee(slots: [PrecipitationSlot]) -> Forecast? {
        guard [.overcast, .mostlyCloudy, .partlyCloudy].contains(current.condition),
              let station = snowReportsHere.first, snowAirNow,
              radar?.isPrecipitating != true else { return nil }
        let snowSoon = slots.prefix(Self.drizzleLeadSlots).contains { $0.isWet && $0.kind != .rain }
        guard snowSoon || (modelWetShareNow ?? 0) >= Self.modelsWetDrizzleShare else { return nil }
        var copy = self
        copy.current.condition = .snow
        copy.observation?.conditionText = "Flurries"
        copy.skySource = "snow reported at \(WeatherFormat.plainStationName(station)), with snow showers about (radar can't see light flurries)"
        return copy
    }

    /// Drizzle that neither the radar nor the 15-minute data shows. 27 Nov, 10:36 am in Milton:
    /// drizzling, but the card said "Overcast", "Sky from radar over this spot (dry)", and Next 2
    /// hours "Rain starting in about 40 min". Drizzle falls from cloud below the radar beam, and
    /// the models' 15-minute rain is often a little late. Either of these says it is drizzling:
    /// - an airport or station within 40 km reports drizzle, with damp air and cloud here;
    /// - very damp air under cloud, with rain due within the hour.
    func drizzlingRadarCantSee(slots: [PrecipitationSlot]) -> Forecast {
        guard [.overcast, .mostlyCloudy, .partlyCloudy, .fog].contains(current.condition),
              current.temperature > -3, current.temperature < 15,
              let rh = current.humidity, radar?.isPrecipitating != true else { return self }
        let nearby = observation?.nearbyDrizzleStation
        let rainSoon = slots.prefix(Self.drizzleLeadSlots).contains { $0.isWet && $0.kind == .rain }
            && rainDueIsBacked(slots: slots)
        let wet = rainReportsHere
        // 1 Jan 2027, 3:11 pm in Milton: Campbellville (8 km) reported rain, 7 of 10 models had rain
        // now, Next 2 hours had rain 5 minutes out, and the card said "Overcast" because the home
        // stations read 87%, under the 90% one report needed. Pearson, Waterloo, Hamilton and Toronto
        // Island all reported light rain at 80-85%: rain falling into air this damp reaches the ground.
        // A report within 10 km with rain due this hour counts like two farther ones.
        let wetReportIsLocal = (observation?.nearbyWetKm ?? .infinity) <= Observation.localRadiusKm
        let source: String
        // Hamilton and Pearson are 25-35 km from Milton, so their drizzle alone isn't proof: it also
        // needs damp air and cloud cover here.
        if let nearby, rh >= Self.drizzleHumidity, current.condition != .partlyCloudy {
            let km = observation?.nearbyDrizzleKm.map { ", \(WeatherFormat.roughDistance($0)) away" } ?? ""
            source = "drizzle reported at \(nearby)\(km) (radar can't see drizzle)"
        } else if wet.count >= Self.widespreadWetReports,
                  (modelWetShareNow ?? 0) >= Self.modelsWetDrizzleShare, current.temperature > 1,
                  rh >= (wet.count >= 2 || (rainSoon && wetReportIsLocal) ? Self.regionalWetHumidity : Self.damperDrizzleHumidity),
                  current.condition != .partlyCloudy {
            source = "light rain reported at \(wet.prefix(2).joined(separator: " and ")) (radar can't see it here)"
        } else if rainSoon, rh >= Self.damperDrizzleHumidity, current.condition != .partlyCloudy {
            source = "damp air with rain due within the hour (radar can't see drizzle)"
        } else if let share = modelWetShareNow, share >= Self.modelsWetDrizzleShare,
                  current.temperature > 1, rh >= Self.damperDrizzleHumidity, current.condition != .partlyCloudy {
            source = "most forecast models have light rain falling now (radar can't see drizzle)"
        } else {
            return self
        }
        var copy = self
        let freezing = current.temperature <= 0
        copy.current.condition = freezing ? .freezingDrizzle : .drizzle
        copy.observation?.conditionText = freezing ? "Freezing drizzle" : "Drizzle"
        copy.skySource = source
        return copy
    }

    /// Whether rain "due within the hour" rests on more than a radar guess. 11 Dec, 7:03 am in Milton:
    /// RainViewer's radar motion put light rain 10 minutes away, every model and all 5 rain gauges
    /// were dry, and the card said "Drizzle" from "damp air with rain due within the hour". It wasn't
    /// drizzling (the light echo nearby was barely reaching the ground). Radar motion (RainViewer) and
    /// Xweather's minutely forecast move echoes along; they can't tell drizzle is falling here now.
    /// The models' own 15-minute rain, or a national radar's extrapolation, can back the clue.
    /// With no note of the sources (the widget without the relay), the slots are the models' own.
    func rainDueIsBacked(slots: [PrecipitationSlot]) -> Bool {
        guard let ev = nowcastEvidence, let start = slots.first?.time else { return true }
        let end = start.addingTimeInterval(Double(Self.drizzleLeadSlots) * 900)
        if let m = ev.modelFirstWet, m < end, ev.modelKind != .snow { return true }
        if let src = ev.radarSource, RelayNowcast.nationalRadarSources.contains(src),
           let e = ev.radarFirstEcho, e < end { return true }
        // A family report or a gauge that put the rain into the slots isn't a radar guess either.
        if ev.reportWet == true { return true }
        return ev.radarSource == nil
    }

    /// Share of the blend's models (at least 3) with measurable rain (0.2 mm) in the hour holding now.
    var modelWetShareNow: Double? { modelWetShare(at: current.time) }

    /// Share of the blend's models (at least 3) with measurable rain (0.2 mm) in the hour holding `time`.
    func modelWetShare(at time: Date) -> Double? {
        guard let h = hourly.last(where: { $0.time <= time }),
              time.timeIntervalSince(h.time) < 3600,
              let n = h.modelCount, n >= 3, let w = h.modelsWet else { return nil }
        return Double(w) / Double(n)
    }

    /// Home rain gauges here caught nothing in the last hour, it's above freezing (the gauges aren't
    /// heated and miss snow), and the radar over the spot shows nothing falling.
    var localGaugesSayDry: Bool {
        observation?.gaugesSayDry == true && current.temperature > 1 && radar?.isPrecipitating != true
    }

    /// Stations and airports reporting rain that still say something about here. Light rain at a
    /// station 20 km off doesn't outweigh home gauges here that caught nothing in the last hour:
    /// 11 Dec, 8:46 am in Milton, Burlington Pier (about 23 km, on the lake), Hamilton and Pearson
    /// reported light rain, the Stations chip flipped from "Dry, 5 rain gauges" to "Rain", and it
    /// wasn't raining here. A report within `Observation.localRadiusKm` still counts.
    var rainReportsHere: [String] {
        guard let o = observation, let wet = o.nearbyWetStations, !wet.isEmpty else { return [] }
        if o.gaugesSayDry, current.temperature > 1,
           (o.nearbyWetKm ?? .infinity) > Observation.localRadiusKm { return [] }
        return wet
    }

    /// Stations and airports reporting snow that still say something about here. 25 Dec, 7:41 am in
    /// Milton: Pearson (about 30 km) had a snow shower and Burlington Pier reported snow, a 0.2 cm/h
    /// echo crossed the spot, and the card said "Flurries" and "Snow now". The sky was dry: every
    /// model had nothing this hour and the air here was at 66-73%, so the echo was evaporating on the
    /// way down. Past `Observation.localRadiusKm`, a snow report counts only when the air here is
    /// damp or some of the models have snow falling now. A report within that radius still counts.
    var snowReportsHere: [String] {
        guard let o = observation, let snow = o.nearbySnowStations, !snow.isEmpty else { return [] }
        let km = (o.stationReports ?? []).filter { snow.contains($0.name) }.map(\.distanceKm).min()
        if let km, km <= Observation.localRadiusKm { return snow }
        if (current.humidity ?? 100) < Self.distantSnowHumidity, let share = modelWetShareNow, share == 0 { return [] }
        return snow
    }

    /// Below this humidity (%), with every model dry, snow reported farther than
    /// `Observation.localRadiusKm` away is a passing shower somewhere else.
    static let distantSnowHumidity: Double = 80

    /// A wet slot in the next hour that rests only on the models' own 15-minute rain (one model)
    /// while fewer than half the blend's models have rain in that hour: no radar echo reaches it and
    /// no report says it's wet.
    func restsOnModelMinority(_ s: PrecipitationSlot, now: Date) -> Bool {
        guard s.isWet, s.isMostlyRain, s.time < now.addingTimeInterval(3600),
              let share = modelWetShare(at: s.time), share < Self.modelsWetDrizzleShare else { return false }
        if let echo = nowcastEvidence?.radarFirstEcho, echo < s.time.addingTimeInterval(900) { return false }
        return nowcastEvidence?.reportWet != true
    }

    /// Stations or airports within 40 km reporting rain that say it drizzles here, in damp air under
    /// cloud, when most models also have rain now. Over a year at 20 cities, a neighbour's rain with
    /// most models wet meant rain here ~80% of the time at any distance; with fewer than half the
    /// models wet, only ~50% (tools/score_drizzle.py). 11 Dec, 9:05 am in Milton: Burlington Pier
    /// (24 km) and two more reported rain, 4 of 10 models wet, home gauges dry: card "Drizzle", dry out.
    static let widespreadWetReports = 1
    /// Share of models wet now that, in damp air under cloud, says it's drizzling.
    static let modelsWetDrizzleShare = 0.5

    /// Rain this many 15-minute slots away (an hour) counts as "due" for drizzle.
    static let drizzleLeadSlots = 4
    /// Without a nearby drizzle report, the air must be at least this damp (%).
    static let damperDrizzleHumidity: Double = 90
    /// When two or more nearby stations report rain, slightly lower surface RH (e.g. home sensors reading 86-89%) still counts.
    static let regionalWetHumidity: Double = 86

    /// Below this many mm an hour, rain is drizzle (the Now card's own line).
    static let drizzleRate = 0.5

    /// When rain or snow starts within a wet 15-minute slot: the radar's 6-minute frame when its
    /// first echo falls inside the slot, otherwise the slot's start. "Rain starting in about 40 min"
    /// rather than 45 when the echo reaches the spot at :40.
    func startTime(of slot: PrecipitationSlot, after now: Date) -> Date {
        if let echo = nowcastEvidence?.radarFirstEcho, echo >= slot.time, echo < slot.time.addingTimeInterval(900), echo > now {
            return echo
        }
        return slot.time
    }

    /// What precipitation is doing over the next two hours, or nil when it stays dry
    /// (or the 15-minute data is missing or stale).
    func nowcast(at now: Date = Date()) -> Nowcast? {
        let slots = nowcastSlots(at: now)
        guard !slots.isEmpty else { return nil }
        let first = slots[0]

        if first.isWet {
            let run = slots.prefix { $0.isWet }
            let kind = Nowcast.kind(of: run)
            // Drizzle on the card with rain on its way: say so, rather than "Rain stopping in..."
            // (the end of the rain that hasn't come yet) under a card that says "Drizzle".
            if kind == .rain, current.condition == .drizzle, first.hourlyRate < Self.drizzleRate,
               let heavier = run.dropFirst().first(where: { $0.hourlyRate >= Self.drizzleRate }) {
                return Nowcast(kind: .rain, change: .heavier(minutes: Nowcast.minutes(from: now, to: heavier.time)))
            }
            // When `slots[0]` was only filled from a live station/radar condition and neither the
            // models nor radar extrapolation have any precipitation after it, don't invent a
            // stopping time at the end of the current 15-minute clock bucket.
            let rawFirstWet = minutely
                .filter { $0.time.addingTimeInterval(900) > now && $0.time < now.addingTimeInterval(Self.nowcastWindow) }
                .sorted { $0.time < $1.time }
                .first?.isWet ?? false
            if !rawFirstWet, slots.dropFirst().allSatisfy({ !$0.isWet }) {
                return Nowcast(kind: kind, change: .now)
            }
            if let dryIndex = slots.firstIndex(where: { !$0.isWet }) {
                // Wet again later in the two hours: "On and off rain", with the dry break's times.
                let back = slots[dryIndex...].first(where: \.isWet)
                return Nowcast(kind: kind, change: .stopping(minutes: Nowcast.minutes(from: now, to: slots[dryIndex].time)),
                               resumesInMinutes: back.map { Nowcast.minutes(from: now, to: $0.time) })
            }
            return Nowcast(kind: kind, change: .continuing)
        }
        guard let start = slots.firstIndex(where: { $0.isWet }) else { return nil }
        let run = slots[start...].prefix { $0.isWet }
        // Radar that shows nothing coming (or didn't answer) leaves only the models' timing.
        let unconfirmed = nowcastEvidence.map { $0.radarFirstEcho == nil && $0.reportWet != true } ?? false
        return Nowcast(kind: Nowcast.kind(of: run),
                       change: .starting(minutes: Nowcast.minutes(from: now, to: startTime(of: slots[start], after: now))),
                       unconfirmed: unconfirmed)
    }
}

public extension WeatherFormat {
    /// "3 mm", "2 cm", or "2 cm, 3 mm" for a day's totals; nil when there's less than 0.5 of either.
    static func precipitationTotals(rainMm: Double?, snowCm: Double?,
                                    snowRange: (lo: Double, hi: Double)? = nil,
                                    unit: PrecipitationUnit = UnitSettings.current.precipitation) -> String? {
        if unit == .inches {
            // 0.1 in is about 2.5 mm of rain or 0.25 cm of snow; smaller totals round away.
            var parts: [String] = []
            if let r = snowRange, let snowCm, snowCm >= 0.5 {
                let lo = max(0.1, (r.lo / 2.54 * 10).rounded() / 10), hi = (r.hi / 2.54 * 10).rounded() / 10
                parts.append(hi - lo >= 0.4 ? String(format: "%.1f–%.1f in snow", lo, hi) : inches(snowCm / 2.54) + " snow")
            } else if let snowCm, snowCm >= 0.5 { parts.append(inches(snowCm / 2.54) + " snow") }
            if let rainMm, rainMm >= 0.5 { parts.append(inches(rainMm / 25.4)) }
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        }
        var parts: [String] = []
        if let r = snowRange, let snowCm, snowCm >= 0.5 {
            let lo = max(0, Int(r.lo.rounded())), hi = max(1, Int(r.hi.rounded()))
            parts.append(lo == 0 ? "up to \(hi) cm" : "\(lo)–\(hi) cm")
        } else if let snowCm, snowCm >= 0.5 { parts.append("\(max(1, Int(snowCm.rounded()))) cm") }
        if let rainMm, rainMm >= 0.5 { parts.append("\(max(1, Int(rainMm.rounded()))) mm") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// "0.1 in", "1.4 in"; at least 0.1.
    private static func inches(_ value: Double) -> String {
        String(format: "%.1f in", max(0.1, (value * 10).rounded() / 10))
    }
}

/// When a "rain starting soon" notification is worth sending.
public enum RainHeadsUp {
    /// iOS may wait up to an hour between background checks, so look a bit further ahead than "now".
    public static let lookAhead = 60
    /// One heads-up per wet spell: stay quiet this long after the last one.
    public static let quietPeriod: TimeInterval = 3 * 3600

    /// How long a Now card that said rain, drizzle or snow keeps "starting soon" heads-ups away.
    public static let shownWetHolds: TimeInterval = 45 * 60

    /// The nowcast to announce, or nil when it's dry, already wet, too far off, or we just told them.
    /// `shownWet`: the app or widget showed rain, drizzle or snow falling here within
    /// `shownWetHolds`. A background check can miss what the screen saw (6 Dec, 9:55 pm in Milton:
    /// the screen's drizzle came from stations the background check didn't read, so it sent "Rain
    /// starting in about 50 min" under a card that said "Drizzle").
    public static func shouldNotify(_ nowcast: Nowcast?, lastNotified: Date?,
                                    quietPeriod: TimeInterval = quietPeriod, now: Date = Date(),
                                    shownWet: Bool = false) -> Nowcast? {
        guard !shownWet, let nowcast, case .starting(let minutes) = nowcast.change, minutes <= lookAhead else { return nil }
        if let lastNotified, now.timeIntervalSince(lastNotified) < quietPeriod { return nil }
        return nowcast
    }

    /// Up to `maxCount` distinct upcoming wet windows between `from` and `within` hours ahead,
    /// separated by at least `gap` dry time so multi-day or split storms schedule cleanly.
    public static func upcomingWetWindows(_ hourly: [HourlyForecast], now: Date = Date(),
                                          from: TimeInterval = 0, within hours: Int = 24,
                                          gap: TimeInterval = 2 * 3600, maxCount: Int = 3) -> [(time: Date, snow: Bool)] {
        func wet(_ h: HourlyForecast) -> Bool {
            let amount = (h.precipitation ?? 0) >= 0.3 || (h.rain ?? 0) >= 0.3 || (h.snowfall ?? 0) >= 0.3
            guard amount else { return false }
            if let n = h.modelCount, n > 0, let w = h.modelsWet { return Double(w) / Double(n) >= 0.6 }
            return (h.precipitationProbability ?? 100) >= 60
        }
        let sorted = hourly.sorted { $0.time < $1.time }
        let startAfter = now.addingTimeInterval(from)
        let end = now.addingTimeInterval(Double(hours) * 3600)
        var result: [(time: Date, snow: Bool)] = []
        var wasWet = false
        var lastDryAt: Date? = now
        if let current = sorted.last(where: { $0.time <= now }), current.time.addingTimeInterval(3600) > now {
            wasWet = wet(current)
            if wasWet { lastDryAt = nil }
        }
        for h in sorted where h.time > now && h.time <= end {
            let isWet = wet(h)
            if isWet {
                let enoughDryGap = lastDryAt.map { h.time.timeIntervalSince($0) >= gap } ?? false
                if !wasWet && h.time > startAfter && (result.isEmpty || enoughDryGap) {
                    result.append((h.time, (h.snowfall ?? 0) > 0 && (h.rain ?? 0) < 0.3))
                    if result.count >= maxCount { break }
                }
                wasWet = true
                lastDryAt = nil
            } else {
                if wasWet || lastDryAt == nil { lastDryAt = h.time }
                wasWet = false
            }
        }
        return result
    }

    /// The first hour, between `from` and `within` hours ahead, when rain or snow is forecast and most
    /// models agree (at least 60 %, or no model counts to go on), as long as it isn't wet now.
    /// Lets the app schedule a heads-up ahead of time, since iOS may not wake it again before then.
    public static func upcomingWetHour(_ hourly: [HourlyForecast], now: Date = Date(),
                                       from: TimeInterval = 0, within hours: Int = 6) -> (time: Date, snow: Bool)? {
        upcomingWetWindows(hourly, now: now, from: from, within: hours, maxCount: 1).first
    }

    /// "Rain starting in about 25 min" plus the time, e.g. "around 3:40 PM", and what backs it
    /// ("7 of 10 models agree, and radar shows it coming.").
    public static func body(_ nowcast: Nowcast, at now: Date = Date(), timeZone: TimeZone, why: String? = nil) -> String {
        guard case .starting(let minutes) = nowcast.change, !nowcast.unconfirmed else {
            return nowcast.text + "." + (nowcast.unconfirmed ? (why.map { " " + $0 } ?? "") : "")
        }
        let start = now.addingTimeInterval(Double(minutes) * 60)
        let f = DateFormatter()
        f.timeZone = timeZone
        f.timeStyle = .short
        f.dateStyle = .none
        return "\(nowcast.text), around \(f.string(from: start))." + (why.map { " " + $0 } ?? "")
    }

    /// Rain starting later than `lookAhead` but within Next 2 hours, with backing: the time to send
    /// its heads-up (20 minutes before), so it comes on time even if no background check runs then.
    public static func plannedSoon(_ nowcast: Nowcast?, now: Date = Date()) -> (fireAt: Date, start: Date)? {
        guard let nowcast, !nowcast.unconfirmed, case .starting(let minutes) = nowcast.change, minutes > lookAhead else { return nil }
        let start = now.addingTimeInterval(Double(minutes) * 60)
        return (start.addingTimeInterval(-20 * 60), start)
    }
}

/// Daily morning forecast briefing scheduled ahead for the next 7:30 AM local window.
public enum MorningBriefing {
    public struct Message: Equatable, Sendable {
        public let title: String
        public let body: String
        public let dayKey: String
        public let fireAt: Date
    }

    public static func next(_ forecast: Forecast, hour: Int = 7, minute: Int = 30, now: Date = Date()) -> Message? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = forecast.timeZone
        guard let todayTarget = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) else { return nil }
        let fireAt = todayTarget > now.addingTimeInterval(60)
            ? todayTarget
            : calendar.date(byAdding: .day, value: 1, to: todayTarget)
        guard let fireAt,
              let day = forecast.daily.first(where: { calendar.isDate($0.date, inSameDayAs: fireAt) }) else { return nil }
        let dayKey = AccuracyLog.dayString(fireAt, timeZone: forecast.timeZone)
        let title = "Today: \(day.summary ?? day.condition.description) · \(WeatherFormat.temperature(day.high)) / \(WeatherFormat.temperature(day.low))"
        var notes: [String] = []
        if let prevDayDate = calendar.date(byAdding: .day, value: -1, to: day.date),
           let prevDay = forecast.daily.first(where: { calendar.isDate($0.date, inSameDayAs: prevDayDate) }) {
            let delta = day.high - prevDay.high
            if abs(delta) >= 3 {
                let scale = UnitSettings.current.temperature == .fahrenheit ? 1.8 : 1.0
                let shown = Int((abs(delta) * scale).rounded())
                if shown > 0 {
                    notes.append("\(shown)° \(delta > 0 ? "warmer" : "colder") than yesterday")
                }
            }
        } else if let delta = forecast.changeSinceYesterday(at: fireAt), abs(delta) >= 3 {
            let scale = UnitSettings.current.temperature == .fahrenheit ? 1.8 : 1.0
            let shown = Int((abs(delta) * scale).rounded())
            if shown > 0 {
                notes.append("\(shown)° \(delta > 0 ? "warmer" : "colder") than yesterday")
            }
        }
        if let pop = day.precipitationProbability, pop >= 20 {
            let rounded = Int((pop / 10).rounded()) * 10
            notes.append("\(rounded)% chance of \(day.precipitationKind.noun)")
        } else {
            notes.append("Dry day expected")
        }
        if let gust = day.windGustsMax, gust >= 45 {
            notes.append("gusts to \(WeatherFormat.wind(gust))")
        }
        if day.low <= 0 {
            notes.append("freezing tonight")
        } else if let uv = day.uvIndexMax, uv >= 6 {
            notes.append("high UV (\(Int(uv.rounded())))")
        }
        return Message(title: title, body: notes.joined(separator: " · ").prefix(1).uppercased() + notes.joined(separator: " · ").dropFirst() + ".",
                       dayKey: dayKey, fireAt: fireAt)
    }
}

extension PrecipitationSlot {
    /// Rain in mm an hour at this slot's pace (the Now card's drizzle/light/moderate/heavy scale).
    var hourlyRate: Double { max(rain, precipitation) * 4 }

    /// Rain makes up most of the slot (snow as water, 1 cm to 0.7 mm, no more than the rain). Open-Meteo
    /// puts a trace of snow into wet slots near freezing; that doesn't make it snow that dry home
    /// gauges could have missed.
    var isMostlyRain: Bool { snowfall * 0.7 <= rain }
}

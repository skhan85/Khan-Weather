import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct RelayHazards: Codable, Equatable, Sendable {
    public struct Lightning: Codable, Equatable, Sendable {
        public let count: Int
        public let distance_km: Double?
        public let bearing: String?
        public let observed: Double?
    }
    public struct Hail: Codable, Equatable, Sendable {
        public let distance_km: Double?
        public let bearing: String?
        public let max_size_mm: Double?
        public let severe: Bool?
    }
    public struct Road: Codable, Equatable, Sendable {
        public let surface: String?
        public let temp_c: Double?
        public let ice_mm: Double?
        public let snow_mm: Double?
        public let water_mm: Double?
    }

    public let generated: Double?
    public let lightning: Lightning?
    public let hail: Hail?
    public let road: Road?

    public struct Banner: Equatable, Sendable, Identifiable {
        public let id: String
        public let icon: String
        public let text: String
    }

    public var banners: [Banner] {
        var out: [Banner] = []
        if let l = lightning, l.count > 0 {
            let dist = l.distance_km.map { WeatherFormat.roughDistance($0) } ?? "nearby"
            let dir = l.bearing.map { " \($0)" } ?? ""
            out.append(Banner(id: "lightning", icon: "bolt.fill",
                              text: "Lightning \(dist)\(dir) (\(l.count) recent strike\(l.count == 1 ? "" : "s"))."))
        }
        if let h = hail {
            let dist = h.distance_km.map { WeatherFormat.roughDistance($0) } ?? "nearby"
            let dir = h.bearing.map { " \($0)" } ?? ""
            let size = (h.max_size_mm ?? 0) > 0 ? " (up to \(Int(h.max_size_mm!.rounded())) mm)" : ""
            out.append(Banner(id: "hail", icon: "cloud.hail.fill",
                              text: "Hail threat \(dist)\(dir)\(size)."))
        }
        if let r = road {
            let ice = r.ice_mm ?? 0
            let snow = r.snow_mm ?? 0
            let surf = (r.surface ?? "").lowercased()
            let wintry = ice >= 0.1 || snow >= 1.0 || surf.contains("ice") || surf.contains("snow") || surf.contains("slush") || surf.contains("freez")
            if wintry {
                let label = r.surface?.capitalized ?? "Wintry roads"
                let detail = ice >= 0.1 ? String(format: " (%.1f mm ice)", ice)
                    : (snow >= 1.0 ? String(format: " (%.0f mm snow)", snow) : "")
                out.append(Banner(id: "road", icon: "car.fill", text: "Roads: \(label)\(detail)."))
            }
        }
        return out
    }
}

public struct RelayConsensus: Codable, Equatable, Sendable {
    public struct Source: Codable, Equatable, Sendable, Identifiable {
        public let provider: String
        public let temperature: Double
        public let feels_like: Double?
        public let humidity: Double?
        public let wind_kmh: Double?
        public let high: Double?
        public let low: Double?
        public let condition: String?
        public var id: String { provider }
    }
    public let generated: Double?
    public let sources: [Source]
    public let mean_temperature: Double?
}

public struct RelayNowcast: Codable, Equatable, Sendable {
    public struct Slot: Codable, Equatable, Sendable {
        public let time: String
        public let epoch: Double
        public let precip_mmh: Double
        public let rain_mmh: Double
        public let snow_cmh: Double
    }
    public let generated: Double?
    public let source: String?
    public let step_minutes: Int?
    public let slots: [Slot]

    /// Sources that are a national weather service's own radar extrapolation.
    public static let nationalRadarSources: Set<String> = ["ECCC Radar 1km", "MET Norway Radar", "DWD Radar 1km"]

    /// Any rain or snow in the slots.
    public var hasEcho: Bool { slots.contains { max($0.rain_mmh, $0.snow_cmh, $0.precip_mmh) > 0 } }

    /// When the app's own RainViewer radar-motion nowcast may stand in for this one: only where there
    /// is no national radar answer. A clean national radar is an answer ("dry"), not a gap: 3 Dec,
    /// 9:21 pm in Milton, ECCC's radar, every gauge and all models were dry, but RainViewer's
    /// picture put two light-rain blips in Next 2 hours ("Rain starting in about 40 min") under a
    /// dry hourly list, and the widget (which never runs radar motion) said nothing.
    public static func motionMayReplace(_ nc: RelayNowcast?) -> Bool {
        guard let nc else { return true }
        if nc.hasEcho { return false }
        return !(nc.source.map(nationalRadarSources.contains) ?? false) || nc.slots.isEmpty
    }
}

public struct RelayGoogleHourly: Codable, Equatable, Sendable {
    public struct Hour: Codable, Equatable, Sendable {
        public let epoch: Double
        public let temp: Double
        public let feels_like: Double?
        public let dew_point: Double?
        public let wind_kmh: Double?
        public let gust_kmh: Double?
        public let pop: Double?
        public let precip_mm: Double?
        public let snow_mm: Double?
    }
    public let generated: Double?
    public let provider: String?
    public let hours: [Hour]
}

public struct RelayMosmixHourly: Codable, Equatable, Sendable {
    public struct Hour: Codable, Equatable, Sendable {
        public let epoch: Double
        public let temp: Double
        public let dew_point: Double?
        public let wind_kmh: Double?
        public let gust_kmh: Double?
        public let precip_mm: Double?
    }
    public let station_id: String?
    public let station_name: String?
    public let distance_km: Double?
    public let generated: Double?
    public let hours: [Hour]
}

public extension Forecast {
    private struct SupplementHour {
        let epoch: Double
        let temp: Double
        let dewPoint: Double?
        let windKmh: Double?
        let pop: Double?
        let precipMm: Double?
    }

    /// Blends DWD MOSMIX calibrated station hourly temperatures (up to `ModelBlend.mosmixWeight`,
    /// tapering linearly to zero at 25 km) into `hourly`.
    func applyingMosmixHourly(_ mx: RelayMosmixHourly?) -> Forecast {
        guard let mx, !mx.hours.isEmpty else { return self }
        let dist = mx.distance_km ?? 0
        let weight = ModelBlend.mosmixWeight * max(0, 1 - dist / 25.0)
        guard weight > 0.005 else { return self }
        let items = mx.hours.map { SupplementHour(epoch: $0.epoch, temp: $0.temp, dewPoint: $0.dew_point, windKmh: $0.wind_kmh, pop: nil, precipMm: $0.precip_mm) }
        return applyingHourlySupplement(items, weight: weight, horizonHours: ModelBlend.mosmixHorizonHours)
    }

    /// Blends Google Weather's hourly forecast (`ModelBlend.googleWeight` over `ModelBlend.googleHorizonHours`,
    /// plus its precipitation probability and amount) into `hourly` and updates daily high/low and feels-like.
    func applyingGoogleHourly(_ gh: RelayGoogleHourly?) -> Forecast {
        guard let gh, !gh.hours.isEmpty else { return self }
        let items = gh.hours.map { SupplementHour(epoch: $0.epoch, temp: $0.temp, dewPoint: $0.dew_point, windKmh: $0.wind_kmh, pop: $0.pop, precipMm: $0.precip_mm) }
        return applyingHourlySupplement(items, weight: ModelBlend.googleWeight, horizonHours: ModelBlend.googleHorizonHours, popWeight: 0.25)
    }

    /// Temperature-only hourly supplement ((epoch, °C) pairs), as used for NOAA's station forecasts.
    internal func applyingSupplement(_ pairs: [(Double, Double)], weight: Double, horizonHours: Double) -> Forecast {
        applyingHourlySupplement(pairs.map { SupplementHour(epoch: $0.0, temp: $0.1, dewPoint: nil, windKmh: nil, pop: nil, precipMm: nil) },
                                 weight: weight, horizonHours: horizonHours)
    }

    private func applyingHourlySupplement(_ items: [SupplementHour], weight: Double, horizonHours: Double, popWeight: Double = 0) -> Forecast {
        guard !items.isEmpty, !hourly.isEmpty, weight > 0 else { return self }
        var byHour: [Int: SupplementHour] = [:]
        for g in items {
            let k = Int((g.epoch / 3600).rounded()) * 3600
            byHour[k] = g
        }
        var copy = self
        let baseWeight = 1 - weight
        let cutoff = current.time.addingTimeInterval(horizonHours * 3600)
        var changed = false
        var touchedHours = Set<Int>()
        copy.hourly = hourly.map { hour in
            guard hour.time <= cutoff else { return hour }
            let k = Int((hour.time.timeIntervalSince1970 / 3600).rounded()) * 3600
            guard let g = byHour[k] else { return hour }
            var h = hour
            h.temperature = baseWeight * h.temperature + weight * g.temp
            if let dp = h.dewPoint, let gdp = g.dewPoint {
                h.dewPoint = min(h.temperature, baseWeight * dp + weight * gdp)
            }
            if let w = h.windSpeed, let gw = g.windKmh {
                h.windSpeed = max(0, baseWeight * w + weight * gw)
            }
            if popWeight > 0, let gp = g.pop, gp.isFinite {
                let pBase = h.precipitationProbability ?? gp
                h.precipitationProbability = min(100, max(0, ((1 - popWeight) * pBase + popWeight * gp).rounded()))
            }
            if let gmm = g.precipMm, gmm.isFinite, gmm >= 0 {
                let pBase = h.precipitation ?? 0
                let blendedMm = max(0, baseWeight * pBase + weight * gmm)
                h.precipitation = blendedMm
                if (h.snowfall ?? 0) <= 0 && h.temperature > 1 {
                    h.rain = blendedMm
                } else if pBase > 0 {
                    let ratio = blendedMm / pBase
                    h.rain = h.rain.map { max(0, $0 * ratio) }
                    h.snowfall = h.snowfall.map { max(0, $0 * ratio) }
                }
            }
            if popWeight > 0 || g.precipMm != nil {
                h.promoteLikelyPrecipitation()
            }
            touchedHours.insert(Int(hour.time.timeIntervalSince1970))
            changed = true
            return h
        }
        guard changed else { return self }
        let hiAllow = extremesIncludePeak == true ? ModelBlend.highAllowance : 0
        let loAllow = extremesIncludePeak == true ? ModelBlend.lowAllowance : 0
        copy.daily = copy.daily.map { day in
            let hrs = copy.hours(on: day)
            guard hrs.count >= 18 else { return day }
            let touched = hrs.filter { touchedHours.contains(Int($0.time.timeIntervalSince1970)) }.count
            guard touched > 0 else { return day }
            let omShare = 1 - weight * (Double(touched) / Double(hrs.count))
            var d = day
            d.phaseHighLift = day.phaseHighLift.map { $0 * omShare }
            d.phaseLowDrop = day.phaseLowDrop.map { $0 * omShare }
            d.high = hrs.map(\.temperature).max()! + (d.phaseHighLift ?? 0) + hiAllow
            d.low = hrs.map(\.temperature).min()! - (d.phaseLowDrop ?? 0) - loAllow
            return d
        }
        if current.time <= cutoff,
           let gNow = Self.interpolatedSupplement(items, at: current.time) {
            copy.current.temperature = baseWeight * copy.current.temperature + weight * gNow.temperature
            if let w = copy.current.windSpeed, let gw = gNow.wind {
                copy.current.windSpeed = max(0, baseWeight * w + weight * gw)
            }
        }
        return copy.withStandardFeelsLike()
    }

    private static func interpolatedSupplement(_ hours: [SupplementHour], at time: Date) -> (temperature: Double, wind: Double?)? {
        let sorted = hours.sorted { $0.epoch < $1.epoch }
        guard let first = sorted.first, let last = sorted.last else { return nil }
        let target = time.timeIntervalSince1970
        guard target >= first.epoch - 1800, target <= last.epoch + 1800 else { return nil }
        if target <= first.epoch { return (first.temp, first.windKmh) }
        if target >= last.epoch { return (last.temp, last.windKmh) }
        guard let afterIdx = sorted.firstIndex(where: { $0.epoch >= target }), afterIdx > 0 else {
            return (first.temp, first.windKmh)
        }
        let a = sorted[afterIdx - 1], b = sorted[afterIdx]
        let span = b.epoch - a.epoch
        let f = span > 0 ? (target - a.epoch) / span : 0
        let t = a.temp + (b.temp - a.temp) * f
        let w = a.windKmh.flatMap { wa in b.windKmh.map { wb in wa + (wb - wa) * f } } ?? a.windKmh ?? b.windKmh
        return (t, w)
    }

    /// The weakest extrapolated snow echo (cm/h) that counts as snow on its way.
    static let snowEchoFloor: Double = 0.2

    /// Minimum snow echo rate (cm/h) expected to reach the ground rather than sublimate as virga.
    /// In sub-saturated air (< 80% RH) with dry models and no nearby snow reports, weak echoes
    /// (< 0.5 cm/h) evaporate before reaching the surface.
    static func snowEchoMinRate(humidity: Double?, condition: WeatherCondition,
                                snowNearby: Bool, modelsWet: Bool,
                                radarSnowingNow: Bool = false) -> Double {
        if snowNearby { return snowEchoFloor }
        let rh = humidity ?? 100
        if rh < 55 { return 0.50 }
        if condition == .clear && rh < 75 && !radarSnowingNow { return 0.50 }
        if rh < 80 && !modelsWet { return 0.50 }
        return snowEchoFloor
    }

    /// Rain or snow falling now would be snow (`RadarNow.isSnow`, without the models' vote).
    var snowAirNow: Bool {
        RadarNow.isSnow(temperature: current.temperature, humidity: current.humidity,
                        models: modelPrecipitationKind(at: current.time), snowNearby: snowReportedNearby)
    }

    /// Merges 6-minute radar extrapolation from the relay into 15-minute `minutely` slots.
    /// `radarNow` is the checked reading over the spot (`ECCCRadarProvider.now`). When it is dry but the
    /// relay's extrapolation says it's coming down right now, the relay is carrying an echo the check threw
    /// out (one bright pixel), and is ignored.
    func applyingRadarNowcast(_ nc: RelayNowcast?, radarNow: RadarNow? = nil, now: Date = Date()) -> Forecast {
        // Note what the models and the radar each say before they're merged (chips under Next 2 hours).
        var noted = self
        var evidence = NowcastEvidence.models(minutely, from: now)
        let windowEnd = now.addingTimeInterval(Self.nowcastWindow)
        if let nc, !nc.slots.isEmpty {
            evidence.radarSource = nc.source ?? "Radar"
            let snowHere = !snowReportsHere.isEmpty
            let snowConfirmed = snowHere || (modelWetShareNow ?? 0) >= Self.modelsWetDrizzleShare || evidence.modelFirstWet != nil
            let snowFloor = Self.snowEchoMinRate(humidity: current.humidity, condition: current.condition,
                                                 snowNearby: snowHere, modelsWet: snowConfirmed,
                                                 radarSnowingNow: radarNow?.isSnowing == true)
            evidence.radarFirstEcho = NowcastEvidence.firstEcho(nc, from: now, until: windowEnd, humidity: current.humidity ?? 100, temperature: current.temperature, snowy: snowAirNow, snowFloor: snowFloor)
        }
        noted.nowcastEvidence = evidence
        guard let nc, !nc.slots.isEmpty, !minutely.isEmpty else { return noted }
        if let radarNow, !radarNow.isPrecipitating {
            let t = radarNow.time.timeIntervalSince1970
            let atFrame = nc.slots.filter { abs($0.epoch - t) <= 600 }
            if atFrame.contains(where: { max($0.rain_mmh, $0.snow_cmh, $0.precip_mmh) >= 0.5 }) {
                // The checked reading over the spot is dry: the extrapolation's echo now is one the
                // check threw out, so the chip only counts its echoes from 10 minutes on.
                noted.nowcastEvidence?.radarFirstEcho = NowcastEvidence.firstEcho(nc, from: now.addingTimeInterval(600), until: windowEnd, humidity: current.humidity ?? 100, temperature: current.temperature, snowy: snowAirNow)
                return noted
            }
        }
        var copy = noted
        let temp = current.temperature
        let rh = current.humidity ?? 100
        let startEpoch = minutely[0].time.timeIntervalSince1970
        let nearRadarClean = nc.slots.filter { $0.epoch >= startEpoch - 360 && $0.epoch < startEpoch + 2700 }
            .allSatisfy { $0.precip_mmh <= 0 }
        // A clean radar alone vetoes the models' light rain only when nothing on the ground says it's
        // wet and the air isn't damp: drizzle falls below the radar beam (27 Nov, Milton), so a dry
        // radar in saturated air, or with a nearby gauge or station reporting rain, proves nothing.
        let groundWet = (observation?.rainLastHourMm ?? 0) >= 0.1
            || !(observation?.nearbyWetStations ?? []).isEmpty
            || observation?.nearbyDrizzleStation != nil
        let radarSaysDry = nc.source.map(RelayNowcast.nationalRadarSources.contains) == true
            && !groundWet && rh < Self.dampEchoHumidity
        let snowHere = !snowReportsHere.isEmpty
        let dryVeto = (observation?.gaugesSayDry == true || radarSaysDry) && temp > 1 && nearRadarClean
        let snowDryVeto = nc.source.map(RelayNowcast.nationalRadarSources.contains) == true
            && snowReportsHere.isEmpty && nearRadarClean
        copy.minutely = minutely.map { slot in
            let start = slot.time.timeIntervalSince1970
            let end = start + 900
            if (dryVeto && start < startEpoch + 2700 && slot.isMostlyRain && slot.precipitation < 0.5)
                || (snowDryVeto && start < startEpoch + 2700 && !slot.isMostlyRain && slot.snowfall < 0.25 && slot.precipitation < 0.5) {
                return PrecipitationSlot(time: slot.time, precipitation: 0, rain: 0, snowfall: 0)
            }
            let matching = nc.slots.filter { $0.epoch >= start && $0.epoch < end }
            guard !matching.isEmpty else { return slot }
            // Same rain-or-snow call as the Now card (`RadarNow.typed`): the relay's rain and snow
            // values are the same echo read both ways, so only one of them is kept.
            let typed = RadarNow(rainMmPerHour: matching.map(\.rain_mmh).max() ?? 0,
                                 snowCmPerHour: matching.map(\.snow_cmh).max() ?? 0, time: slot.time)
                .typed(byTemperature: temp, humidity: current.humidity, models: modelPrecipitationKind(at: slot.time),
                       snowNearby: snowReportedNearby)
            let rainRate = typed.rainMmPerHour
            let snowRate = typed.snowCmPerHour
            let peakRate = max(rainRate, snowRate)
            // Light echoes count in saturated air, where they're drizzle reaching the ground
            // (`Forecast.dampEchoHumidity`), and not in dry air, where they evaporate on the way.
            // Confirmed multi-frame snow echoes (flurries) reach the ground down to 55% RH unless
            // skies are clear and the live radar check isn't snowing, or snow is reported nearby.
            let minRate: Double
            if snowRate > 0 {
                let modelsWet = (modelWetShare(at: slot.time) ?? 0) >= Self.modelsWetDrizzleShare || evidence.modelFirstWet != nil
                minRate = Self.snowEchoMinRate(humidity: current.humidity, condition: current.condition,
                                               snowNearby: snowHere, modelsWet: modelsWet,
                                               radarSnowingNow: radarNow?.isSnowing == true)
            } else {
                minRate = rh < 80 ? 1.0 : rh >= Forecast.dampEchoHumidity ? 0.2 : 0.50
            }
            guard peakRate >= minRate else { return slot }
            let rain = rainRate >= minRate ? max(slot.rain, max(PrecipitationSlot.wetThreshold, rainRate / 4.0)) : slot.rain
            let snow = snowRate >= minRate ? max(slot.snowfall, max(PrecipitationSlot.wetThreshold, snowRate / 4.0)) : slot.snowfall
            let total = max(slot.precipitation, rain + snow)
            return PrecipitationSlot(time: slot.time, precipitation: total, rain: rain, snowfall: snow)
        }
        return copy
    }
    /// Ensures daily rain chance stays consistent with ensemble model peaks and precipitation totals.
    func calibratingEnsemblePop() -> Forecast {
        var copy = self
        // What the relay learned here: how often it really rained when the chance said it might
        // (1 unless proven on the last 14 days). Applied to hourly and daily alike, before the rest.
        let learned = ModelBlend.learnedPopFactor(for: location)
        let scaled: (Double?) -> Double? = { p in p.map { min(100, ($0 * learned).rounded()) } }
        let scaledDaily = learned == 1 ? daily : daily.map { d in
            var d = d
            d.precipitationProbability = scaled(d.precipitationProbability)
            return d
        }
        copy.hourly = hourly.map { h in
            var out = h
            if learned != 1 { out.precipitationProbability = scaled(out.precipitationProbability) }
            if let n = h.modelCount, n == 3, let w = h.modelsWet, let raw = out.precipitationProbability {
                let ens = (Double(w) / Double(n)) * 100.0
                out.precipitationProbability = (0.6 * raw + 0.4 * ens).rounded()
            }
            out.promoteLikelyPrecipitation()
            return out
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        copy.daily = scaledDaily.map { d in
            var out = d
            let dayHours = copy.hourly.filter { cal.isDate($0.time, inSameDayAs: d.date) }
            if dayHours.count >= 6, let ensMax = dayHours.compactMap(\.precipitationProbability).max(),
               let raw = d.precipitationProbability {
                out.precipitationProbability = (0.5 * raw + 0.5 * ensMax).rounded()
            }
            let totalMm = (out.rainSum ?? 0) + (out.snowfallSum ?? 0)
            if totalMm >= 10, let p = out.precipitationProbability {
                out.precipitationProbability = max(p, 65)
            } else if totalMm >= 5, out.condition.isPrecipitation, let p = out.precipitationProbability {
                out.precipitationProbability = max(p, 50)
            } else if totalMm >= 1, out.condition.isPrecipitation, let p = out.precipitationProbability {
                out.precipitationProbability = max(p, 40)
            } else if totalMm < 0.5, !out.condition.isPrecipitation, let p = out.precipitationProbability, p > 25 {
                out.precipitationProbability = 25
            }
            if (out.precipitationProbability ?? 0) < 30, totalMm < 1.0, out.condition.isPrecipitation {
                out.condition = .overcast
                out.summary = nil
            }
            return out
        }
        // Then the ensembles' share goes into the hourly chance (ModelBlend.ensembleChance). It
        // comes after the days on purpose: the days' chance scored worse with it.
        copy.hourly = copy.hourly.map { h in
            guard let share = h.ensembleWetShare, let w = h.ensembleWeight else { return h }
            var out = h
            out.precipitationProbability = ModelBlend.ensembleChance(h.precipitationProbability, share: share, weight: w)
            out.ensembleWetShare = nil
            out.ensembleWeight = nil
            out.promoteLikelyPrecipitation()
            return out
        }
        return copy
    }
}


public struct RelayExtrasProvider: Sendable {
    public static let defaultHost = URL(string: "https://weather-relay.khanofmilton.ca")!
    private let host: URL
    /// The same host, for the condition reports in ConditionReports.swift.
    var reportsHost: URL { host }

    public init(host: URL = defaultHost) {
        self.host = host
    }

    public func hazards(near c: Coordinate, storms: Bool, cold: Bool) async -> RelayHazards? {
        guard storms || cold else { return nil }
        var parts = URLComponents(url: host.appendingPathComponent("v1/hazards"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "lat", value: String(format: "%.4f", c.latitude)),
            URLQueryItem(name: "lon", value: String(format: "%.4f", c.longitude)),
            URLQueryItem(name: "storms", value: storms ? "1" : "0"),
            URLQueryItem(name: "cold", value: cold ? "1" : "0"),
        ]
        guard let url = parts.url, let (data, resp) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8)),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(RelayHazards.self, from: data)
    }

    public func consensus(near c: Coordinate) async -> RelayConsensus? {
        var parts = URLComponents(url: host.appendingPathComponent("v1/consensus"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "lat", value: String(format: "%.4f", c.latitude)),
            URLQueryItem(name: "lon", value: String(format: "%.4f", c.longitude)),
        ]
        guard let url = parts.url, let (data, resp) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8)),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(RelayConsensus.self, from: data)
    }

    public func stations(near c: Coordinate) async -> [NetatmoStation] {
        var parts = URLComponents(url: host.appendingPathComponent("v1/netatmo"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "lat", value: String(format: "%.4f", c.latitude)),
            URLQueryItem(name: "lon", value: String(format: "%.4f", c.longitude)),
        ]
        struct R: Decodable { let stations: [NetatmoStation] }
        guard let url = parts.url, let (data, resp) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8)),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(R.self, from: data) else { return [] }
        return decoded.stations
    }
    /// The next 90 minutes or so of radar: Environment Canada's extrapolation from the relay, or,
    /// where there is no national radar (outside ECCC's and MET Norway's, or the relay is down), the
    /// app's own radar-motion nowcast from RainViewer (`RadarMotion`) when `allowRadarMotion` is true.
    public func nowcast(near c: Coordinate, cold: Bool = false, allowRadarMotion: Bool = true) async -> RelayNowcast? {
        let relay = await relayNowcast(near: c, cold: cold)
        if !allowRadarMotion { return relay }
        guard RelayNowcast.motionMayReplace(relay) else { return relay }
        if let motion = await RadarMotion.nowcast(near: c),
           motion.slots.contains(where: { $0.rain_mmh > 0 }) { return motion }
        return relay
    }

    func relayNowcast(near c: Coordinate, cold: Bool) async -> RelayNowcast? {
        var parts = URLComponents(url: host.appendingPathComponent("v1/nowcast"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "lat", value: String(format: "%.4f", c.latitude)),
            URLQueryItem(name: "lon", value: String(format: "%.4f", c.longitude)),
            URLQueryItem(name: "cold", value: cold ? "1" : "0"),
        ]
        guard let url = parts.url, let (data, resp) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8)),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(RelayNowcast.self, from: data)
    }
    /// What the relay has learned about the forecast at this place (and tells it the place is in
    /// use, so it keeps learning it). Registered with `ModelBlend.setLearned`; nil when unreachable.
    @discardableResult
    public func learned(near c: Coordinate) async -> LearnedCorrections? {
        var parts = URLComponents(url: host.appendingPathComponent("v1/learned"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "lat", value: String(format: "%.2f", c.latitude)),
            URLQueryItem(name: "lon", value: String(format: "%.2f", c.longitude)),
        ]
        guard let url = parts.url, let (data, resp) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 6)),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(LearnedCorrections.self, from: data) else { return nil }
        ModelBlend.setLearned(decoded, for: c)
        return decoded
    }

    /// The relay's regional weights and diurnal bias for the spot, and what it learned there
    /// (`learned(near:)`), fetched together so every screen, the widget and notifications get both.
    public func regionalWeights(near c: Coordinate) async -> [String: Double]? {
        async let learnedHere = learned(near: c)
        let weights = await regionalWeightsOnly(near: c)
        _ = await learnedHere
        return weights
    }

    private func regionalWeightsOnly(near c: Coordinate) async -> [String: Double]? {
        var parts = URLComponents(url: host.appendingPathComponent("v1/weights"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "lat", value: String(format: "%.2f", c.latitude)),
            URLQueryItem(name: "lon", value: String(format: "%.2f", c.longitude)),
        ]
        struct R: Decodable {
            let weights: [String: Double]?
            let weights_d1: [String: Double]?
            let weights_d3: [String: Double]?
            let diurnal_bias_3h: [Double]?
            let elevation: Double?
        }
        guard let url = parts.url, let (data, resp) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8)),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(R.self, from: data) else { return nil }
        if let elev = decoded.elevation {
            ModelBlend.setTargetElevation(elev, for: c)
        }
        if let w = decoded.weights, !w.isEmpty {
            ModelBlend.setRegionalWeights(w, day1: decoded.weights_d1, day3: decoded.weights_d3, for: c)
        }
        if let bias = decoded.diurnal_bias_3h, bias.count == 8 {
            ModelBlend.setDiurnalBias(bias, for: c)
        }
        return decoded.weights
    }
    public func googleHourly(near c: Coordinate) async -> RelayGoogleHourly? {
        var parts = URLComponents(url: host.appendingPathComponent("v1/google-hourly"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "lat", value: String(format: "%.4f", c.latitude)),
            URLQueryItem(name: "lon", value: String(format: "%.4f", c.longitude)),
        ]
        guard let url = parts.url, let (data, resp) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 6)),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(RelayGoogleHourly.self, from: data)
    }
    public func mosmixHourly(near c: Coordinate) async -> RelayMosmixHourly? {
        var parts = URLComponents(url: host.appendingPathComponent("v1/mosmix"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "lat", value: String(format: "%.4f", c.latitude)),
            URLQueryItem(name: "lon", value: String(format: "%.4f", c.longitude)),
        ]
        guard let url = parts.url, let (data, resp) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 5)),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(RelayMosmixHourly.self, from: data)
    }

    /// Combined response from `/v1/bundle`, fetching weights, learned corrections, nowcast,
    /// Google/MOSMIX hourly supplements, and nearby family reports in a single round trip.
    public struct RelayBundle: Sendable {
        public var weights: [String: Double]?
        public var learned: LearnedCorrections?
        public var nowcast: RelayNowcast?
        public var googleHourly: RelayGoogleHourly?
        public var mosmixHourly: RelayMosmixHourly?
        public var reports: [ConditionReport]?

        public init(weights: [String: Double]? = nil, learned: LearnedCorrections? = nil, nowcast: RelayNowcast? = nil,
                    googleHourly: RelayGoogleHourly? = nil, mosmixHourly: RelayMosmixHourly? = nil,
                    reports: [ConditionReport]? = nil) {
            self.weights = weights
            self.learned = learned
            self.nowcast = nowcast
            self.googleHourly = googleHourly
            self.mosmixHourly = mosmixHourly
            self.reports = reports
        }
    }

    /// Everything the relay adds for a spot. One `/v1/bundle` call when the relay has it; any part
    /// that call doesn't bring back readable (or the whole call, if it fails or is slow) is asked for
    /// from its own endpoint instead, so one bad or missing part never costs the others. The app's
    /// radar-motion nowcast gets its own short limit, so a slow RainViewer can't hold up the rest.
    /// Each stage is capped so the whole thing fits the callers' 6 s.
    public func bundle(near c: Coordinate, cold: Bool = false, allowRadarMotion: Bool = true) async -> RelayBundle? {
        let fetched = await Deadline.run(Self.bundleSeconds) { await self.bundleCall(near: c, cold: cold) }
        var out = fetched?.bundle ?? RelayBundle()
        let failed = fetched?.failed ?? Set(BundlePart.allCases)
        // Parts to ask for one by one, alongside the radar-motion check.
        async let weights: [String: Double]?? = failed.contains(.weights)
            ? Deadline.run(Self.partSeconds) { await self.regionalWeights(near: c) } : nil
        async let nowcast: RelayNowcast?? = failed.contains(.nowcast)
            ? Deadline.run(Self.partSeconds) { await self.relayNowcast(near: c, cold: cold) } : nil
        async let google: RelayGoogleHourly?? = failed.contains(.google)
            ? Deadline.run(Self.partSeconds) { await self.googleHourly(near: c) } : nil
        async let mosmix: RelayMosmixHourly?? = failed.contains(.mosmix)
            ? Deadline.run(Self.partSeconds) { await self.mosmixHourly(near: c) } : nil
        async let reports: [ConditionReport]?? = failed.contains(.reports)
            ? Deadline.run(Self.partSeconds) { await self.reports(near: c) } : nil
        // RainViewer motion only fills in where there's no national radar answer (a clean ECCC
        // nowcast is "dry", not a gap): RelayNowcast.motionMayReplace.
        let motionWanted = allowRadarMotion && (failed.contains(.nowcast) || RelayNowcast.motionMayReplace(out.nowcast))
        async let motion: RelayNowcast?? = motionWanted
            ? Deadline.run(Self.partSeconds) { await RadarMotion.nowcast(near: c) } : nil
        if let w = await weights { out.weights = w }
        if let n = await nowcast { out.nowcast = n }
        if let g = await google { out.googleHourly = g }
        if let m = await mosmix { out.mosmixHourly = m }
        if let r = await reports { out.reports = r }
        if RelayNowcast.motionMayReplace(out.nowcast), let m = await motion ?? nil, m.slots.contains(where: { $0.rain_mmh > 0 }) {
            out.nowcast = m
        }
        if out.weights == nil, out.nowcast == nil, out.googleHourly == nil, out.mosmixHourly == nil,
           out.reports == nil, out.learned == nil {
            return nil
        }
        return out
    }

    static let bundleSeconds: Double = 3
    static let partSeconds: Double = 2.5

    enum BundlePart: CaseIterable, Sendable { case weights, nowcast, google, mosmix, reports }

    /// The `/v1/bundle` call. Each part is read on its own: a part the relay sent but the app can't
    /// read is listed in `failed` (a part the relay left out or sent as null is just absent).
    func bundleCall(near c: Coordinate, cold: Bool) async -> (bundle: RelayBundle, failed: Set<BundlePart>)? {
        var parts = URLComponents(url: host.appendingPathComponent("v1/bundle"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "lat", value: String(format: "%.4f", c.latitude)),
            URLQueryItem(name: "lon", value: String(format: "%.4f", c.longitude)),
            URLQueryItem(name: "cold", value: cold ? "1" : "0"),
            URLQueryItem(name: "netatmo", value: "0"),
        ]
        guard let url = parts.url,
              let (data, resp) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: Self.bundleSeconds)),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return Self.parseBundle(data, near: c)
    }

    static func parseBundle(_ data: Data, near c: Coordinate) -> (bundle: RelayBundle, failed: Set<BundlePart>)? {
        struct WeightsWire: Decodable {
            let weights: [String: Double]?
            let weights_d1: [String: Double]?
            let weights_d3: [String: Double]?
            let diurnal_bias_3h: [Double]?
            let elevation: Double?
        }
        struct ReportsWire: Decodable { let reports: [ReportWire] }
        /// Holds any JSON value so each part can be decoded (or fail) separately.
        struct Raw: Decodable {
            let parts: [String: AnyPart]
            init(from decoder: Decoder) throws {
                let box = try decoder.container(keyedBy: AnyKey.self)
                var p: [String: AnyPart] = [:]
                for k in box.allKeys { p[k.stringValue] = try? box.decode(AnyPart.self, forKey: k) }
                parts = p
            }
        }
        guard let raw = try? JSONDecoder().decode(Raw.self, from: data) else { return nil }
        var failed = Set<BundlePart>()
        func part<T: Decodable>(_ key: String, _ type: T.Type, _ which: BundlePart?) -> T? {
            guard let value = raw.parts[key], !value.isNull else { return nil }
            if let v = value.decode(T.self) { return v }
            if let which { failed.insert(which) }
            return nil
        }
        var out = RelayBundle()
        if let w = part("weights", WeightsWire.self, .weights) {
            if let elev = w.elevation { ModelBlend.setTargetElevation(elev, for: c) }
            if let reg = w.weights, !reg.isEmpty {
                ModelBlend.setRegionalWeights(reg, day1: w.weights_d1, day3: w.weights_d3, for: c)
            }
            if let bias = w.diurnal_bias_3h, bias.count == 8 { ModelBlend.setDiurnalBias(bias, for: c) }
            out.weights = w.weights
        }
        if let lrn = part("learned", LearnedCorrections.self, nil) {
            ModelBlend.setLearned(lrn, for: c)
            out.learned = lrn
        }
        Task.detached(priority: .utility) { ModelBlend.saveCachedState() }
        out.nowcast = part("nowcast", RelayNowcast.self, .nowcast)
        out.googleHourly = part("google_hourly", RelayGoogleHourly.self, .google)
        out.mosmixHourly = part("mosmix", RelayMosmixHourly.self, .mosmix)
        out.reports = part("reports", ReportsWire.self, .reports)?.reports.compactMap(\.report)
        return (out, failed)
    }
}

/// A coding key for any name (reading `/v1/bundle` part by part).
struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

/// One part of a JSON object kept as raw JSON, decoded later into its own type (or not).
struct AnyPart: Decodable {
    let json: Data
    var isNull: Bool { json == Data("null".utf8) }

    init(from decoder: Decoder) throws {
        json = try JSONSerialization.data(withJSONObject: try JSONValue(from: decoder).foundation,
                                          options: [.fragmentsAllowed])
    }

    func decode<T: Decodable>(_ type: T.Type) -> T? { try? JSONDecoder().decode(T.self, from: json) }
}

/// Minimal JSON tree, to carry a part through as raw JSON.
indirect enum JSONValue: Decodable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        if let box = try? decoder.container(keyedBy: AnyKey.self) {
            var o: [String: JSONValue] = [:]
            for k in box.allKeys { o[k.stringValue] = try box.decode(JSONValue.self, forKey: k) }
            self = .object(o)
            return
        }
        if var list = try? decoder.unkeyedContainer() {
            var a: [JSONValue] = []
            while !list.isAtEnd { a.append(try list.decode(JSONValue.self)) }
            self = .array(a)
            return
        }
        let one = try decoder.singleValueContainer()
        if one.decodeNil() { self = .null }
        else if let b = try? one.decode(Bool.self) { self = .bool(b) }
        else if let n = try? one.decode(Double.self) { self = .number(n) }
        else { self = .string(try one.decode(String.self)) }
    }

    var foundation: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let n): return n
        case .string(let s): return s
        case .array(let a): return a.map(\.foundation)
        case .object(let o): return o.mapValues(\.foundation)
        }
    }
}

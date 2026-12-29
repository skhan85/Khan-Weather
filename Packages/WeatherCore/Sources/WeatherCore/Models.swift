import Foundation

/// A point on Earth. Rounded to 4 decimals (about 11 m) before it is sent to any provider.
public struct Coordinate: Hashable, Codable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Used when location access is denied or not yet available.
    public static let fallback = Coordinate(latitude: 43.6532, longitude: -79.3832) // Toronto

    var rounded: Coordinate {
        Coordinate(latitude: (latitude * 10_000).rounded() / 10_000,
                   longitude: (longitude * 10_000).rounded() / 10_000)
    }
}

/// Which formula the provider used for "feels like", so the UI can label it.
public enum FeelsLikeKind: String, Codable, Sendable {
    case apparent   // Open-Meteo, WeatherKit-style apparent temperature
    case humidex    // Environment Canada, summer
    case windChill  // Environment Canada, winter
}

public struct CurrentConditions: Equatable, Codable, Sendable {
    public var time: Date
    public var temperature: Double
    public var feelsLike: Double
    public var feelsLikeKind: FeelsLikeKind
    public var humidity: Double?
    public var windSpeed: Double?       // km/h
    public var windDirection: Double?   // degrees
    public var precipitation: Double?   // mm
    public var condition: WeatherCondition
    public var isDay: Bool
    /// Sea-level pressure, hPa.
    public var pressure: Double?
    public var windGusts: Double?       // km/h

    public init(time: Date, temperature: Double, feelsLike: Double, feelsLikeKind: FeelsLikeKind,
                humidity: Double? = nil, windSpeed: Double? = nil, windDirection: Double? = nil,
                precipitation: Double? = nil, condition: WeatherCondition, isDay: Bool,
                pressure: Double? = nil, windGusts: Double? = nil) {
        self.pressure = pressure
        self.windGusts = windGusts
        self.time = time
        self.temperature = temperature
        self.feelsLike = feelsLike
        self.feelsLikeKind = feelsLikeKind
        self.humidity = humidity
        self.windSpeed = windSpeed
        self.windDirection = windDirection
        self.precipitation = precipitation
        self.condition = condition
        self.isDay = isDay
    }
}

public struct HourlyForecast: Equatable, Codable, Sendable, Identifiable {
    public var time: Date
    public var temperature: Double
    public var feelsLike: Double?
    public var precipitationProbability: Double?
    /// Precipitation in the hour, mm.
    public var precipitation: Double?
    public var condition: WeatherCondition
    /// False between sunset and sunrise, so clear hours show a moon instead of a sun.
    public var isDay: Bool
    // Detail fields, shown when the hour is tapped. All optional.
    public var humidity: Double?
    public var dewPoint: Double?
    /// km/h
    public var windSpeed: Double?
    /// km/h
    public var windGusts: Double?
    /// Degrees the wind comes from.
    public var windDirection: Double?
    public var uvIndex: Double?
    /// mm
    public var rain: Double?
    /// cm
    public var snowfall: Double?
    /// metres
    public var visibility: Double?
    /// Sea-level pressure, hPa.
    public var pressure: Double?
    // How the models in the blend see this hour (where the blend is used, see BlendRegion).
    /// Coldest and warmest model temperature, °C.
    public var modelLow: Double?
    public var modelHigh: Double?
    /// Models with a value, and how many of them have at least 0.2 mm or are at or below 0 °C.
    public var modelCount: Int?
    public var modelsWet: Int?
    public var modelsFreezing: Int?
    /// Each blend model's precipitation this hour (mm), by its Open-Meteo name, for the list behind
    /// the Models box under Next 2 hours.
    public var modelPrecipitation: [String: Double]?
    /// Each blend model's temperature this hour (°C), by its Open-Meteo name.
    public var modelTemperatures: [String: Double]?
    /// Share of ensemble runs wet this hour (0-100) and how much of it to mix into the chance of
    /// rain (ModelBlend.ensembleChance). Set by `applying`, used and cleared by
    /// `calibratingEnsemblePop` after the daily chances are made, so days keep today's recipe.
    public var ensembleWetShare: Double?
    public var ensembleWeight: Double?
    public var id: Date { time }

    /// What a precipitation chance for this hour would be.
    public var precipitationKind: PrecipitationKind {
        PrecipitationKind.guess(rain: rain, snow: snowfall, condition: condition,
                                low: temperature, high: temperature)
    }

    /// True when both rain and snow are expected in meaningful amounts this hour.
    public var isMixedPrecipitation: Bool {
        condition.isPrecipitation && (rain ?? 0) >= 0.2 && (snowfall ?? 0) >= 0.2
    }

    /// Makes this hour's rain and snow match `type`: pure rain/snow moves all water to one side;
    /// `.mixed` splits water between rain (mm) and snow (cm) according to `snowShare`. Freezing rain stays alone.
    mutating func setPrecipitationType(_ type: PrecipitationKind, snowShare: Double? = nil) {
        guard condition != .freezingRain, condition != .freezingDrizzle else { return }
        let water = max(precipitation ?? 0, (rain ?? 0) + (snowfall ?? 0) * 0.7)
        if type == .mixed {
            let share = min(0.8, max(0.2, snowShare ?? 0.5))
            condition = condition.converted(to: share >= 0.5 ? .snow : .rain)
            guard water > 0 else { return }
            snowfall = (water * share) / 0.7
            rain = water * (1 - share)
            return
        }
        condition = condition.converted(to: type)
        guard water > 0 else { return }
        if type == .snow { snowfall = water / 0.7; rain = 0 } else { rain = water; snowfall = 0 }
    }

    /// Upgrades dry sky conditions (e.g. Open-Meteo `overcast`) when ensemble precipitation is likely,
    /// so an hour with a 50%+ waterdrop/snowflake doesn't display a plain cloud icon.
    public mutating func promoteLikelyPrecipitation(snowShare: Double? = nil) {
        guard !condition.isWetOrStorm else { return }
        let pop = precipitationProbability ?? 0
        let precip = max(precipitation ?? 0, (rain ?? 0) + (snowfall ?? 0) * 0.7)
        guard pop >= 50 || (precip >= 0.2 && pop >= 35) else { return }
        switch precipitationKind {
        case .snow: condition = .snow
        case .rain: condition = .rain
        case .mixed:
            let share = snowShare ?? (temperature <= 1.5 ? 0.5 : 0.0)
            condition = share >= 0.5 ? .snow : .rain
        }
    }

    public init(time: Date, temperature: Double, feelsLike: Double? = nil,
                precipitationProbability: Double? = nil, precipitation: Double? = nil,
                condition: WeatherCondition, isDay: Bool = true) {
        self.precipitation = precipitation
        self.time = time
        self.temperature = temperature
        self.feelsLike = feelsLike
        self.precipitationProbability = precipitationProbability
        self.condition = condition
        self.isDay = isDay
    }
}

public struct DailyForecast: Equatable, Codable, Sendable, Identifiable {
    public var date: Date
    public var high: Double
    public var low: Double
    public var feelsLikeHigh: Double?
    public var feelsLikeLow: Double?
    public var precipitationProbability: Double?
    public var condition: WeatherCondition
    /// Total rain and showers for the day, in mm.
    public var rainSum: Double?
    /// Total snowfall for the day, in cm.
    public var snowfallSum: Double?
    /// "Rain then snow" and the like, when one word doesn't cover the day.
    public var summary: String?
    // Detail fields, shown when the day is tapped. All optional.
    public var sunrise: Date?
    public var sunset: Date?
    public var uvIndexMax: Double?
    /// km/h
    public var windSpeedMax: Double?
    /// km/h
    public var windGustsMax: Double?
    public var windDirectionDominant: Double?
    public var precipitationHours: Double?
    /// How far apart the blended models are over the day, on average, °C. nil without a blend.
    public var modelSpread: Double?
    /// Extra peak lift / half-trough drop carried so Google-blended days can keep multi-model timing spread.
    public var phaseHighLift: Double? = nil
    public var phaseLowDrop: Double? = nil
    /// How far below and above the shown high (and low) the models' own highs (lows) reach, °C,
    /// from `ModelBlend.likelySpread`. nil without a blend.
    public var highRangeDown: Double? = nil
    public var highRangeUp: Double? = nil
    public var lowRangeDown: Double? = nil
    public var lowRangeUp: Double? = nil
    public var id: Date { date }

    /// The likely high, `high` widened by the models' spread: (lowest, highest) in °C.
    public var likelyHigh: (lo: Double, hi: Double)? {
        guard let a = highRangeDown, let b = highRangeUp else { return nil }
        return (high - a, high + b)
    }

    /// The likely low, the same way.
    public var likelyLow: (lo: Double, hi: Double)? {
        guard let a = lowRangeDown, let b = lowRangeUp else { return nil }
        return (low - a, low + b)
    }

    /// "High 3° to 6°, low -2° to 0°": the parts whose ends differ by at least 2° as shown (a
    /// range of 1° says nothing the number doesn't), or nil.
    public func likelyRangeText(unit: TemperatureUnit = UnitSettings.current.temperature) -> String? {
        func part(_ name: String, _ r: (lo: Double, hi: Double)?) -> String? {
            guard let r else { return nil }
            let a = Int(unit.convert(r.lo).rounded()), b = Int(unit.convert(r.hi).rounded())
            guard b - a >= 2 else { return nil }
            return "\(name) \(WeatherFormat.temperature(r.lo, unit: unit)) to \(WeatherFormat.temperature(r.hi, unit: unit))"
        }
        let parts = [part("high", likelyHigh), part("low", likelyLow)].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        let text = parts.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// Sure when the models are within about 2°, unsure past about 4°.
    public var confidence: ForecastConfidence? {
        guard let modelSpread else { return nil }
        if modelSpread <= 2.5 { return .sure }
        if modelSpread <= 4.5 { return .fair }
        return .unsure
    }

    /// What the day's precipitation chance is a chance of.
    public var precipitationKind: PrecipitationKind {
        PrecipitationKind.guess(rain: rainSum, snow: snowfallSum, condition: condition, low: low, high: high)
    }

    /// True when the day brings both rain and snow.
    public var isMixedPrecipitation: Bool {
        condition.isPrecipitation && (((rainSum ?? 0) >= 0.2 && (snowfallSum ?? 0) >= 0.2) || summary != nil)
    }

    public init(date: Date, high: Double, low: Double, feelsLikeHigh: Double? = nil, feelsLikeLow: Double? = nil,
                precipitationProbability: Double? = nil, condition: WeatherCondition,
                rainSum: Double? = nil, snowfallSum: Double? = nil) {
        self.date = date
        self.high = high
        self.low = low
        self.feelsLikeHigh = feelsLikeHigh
        self.feelsLikeLow = feelsLikeLow
        self.precipitationProbability = precipitationProbability
        self.condition = condition
        self.rainSum = rainSum
        self.snowfallSum = snowfallSum
    }
}

/// Snow and the water it melts to. The app counts 0.7 mm of water per cm of snow (about 14:1),
/// what Great Lakes airports measured on snow days at or below 0 °C (13.8:1 over 360 days,
/// tools/score_snow_ratio.py). Open-Meteo's snowfall is 7:1 (0.7 cm per mm of water), half that,
/// so its centimetres are converted when they come in. The models' rain-or-snow vote still reads
/// their own snowfall.
public enum SnowWater {
    public static let mmPerCm = 0.7
    /// Open-Meteo snowfall (cm at 7:1) as the app's snow (cm at 14:1).
    public static func fromOpenMeteo(_ cm: Double) -> Double { cm / 0.7 / mmPerCm }
    public static func fromOpenMeteo(_ cm: Double?) -> Double? { cm.map { fromOpenMeteo($0) } }
}

/// Fifteen minutes of precipitation from the short-range forecast, used for "rain starting in 20 min".
public struct PrecipitationSlot: Equatable, Codable, Sendable {
    /// Start of the 15-minute period.
    public var time: Date
    /// Total precipitation in mm (water equivalent).
    public var precipitation: Double
    /// Rain in mm.
    public var rain: Double
    /// Snowfall in cm.
    public var snowfall: Double

    public init(time: Date, precipitation: Double, rain: Double = 0, snowfall: Double = 0) {
        self.time = time
        self.precipitation = precipitation
        self.rain = rain
        self.snowfall = snowfall
    }

    /// Below this a slot counts as dry; 0.1 mm per 15 min is about the lightest drizzle a gauge records.
    public static let wetThreshold = 0.1
    public var isWet: Bool { precipitation >= Self.wetThreshold || snowfall >= 0.1 }

    /// Rain, snow, or both, by how much of the water each one is: "mixed" only when each is at
    /// least 30% (Open-Meteo puts a trace of snow into most hours near 1°, which made the app say
    /// "Rain and snow" while it rained). Snow counts as water at 0.7 mm per cm, as in ModelBlend.
    public var kind: PrecipitationKind {
        PrecipitationSlot.kind(rain: rain, snowfall: snowfall)
    }

    static func kind(rain: Double, snowfall: Double) -> PrecipitationKind {
        let snowWater = snowfall * 0.7
        let total = rain + snowWater
        guard total > 0 else { return .rain }
        let share = snowWater / total
        return share >= 0.7 ? .snow : share <= 0.3 ? .rain : .mixed
    }

    /// How hard it's coming down, 0...1, in thirds that match Environment Canada's bands and the
    /// Next 2 hours chart's Light / Moderate / Heavy lines: rain light under 2.5 mm/h, heavy from
    /// 7.6; snow light under 0.5 cm/h, heavy from 1. The top is twice the heavy line's start.
    /// (The chart used to top out at 4 mm/h, so moderate rain filled it to "Heavy".)
    public var intensity: Double {
        func scale(_ rate: Double, _ moderate: Double, _ heavy: Double) -> Double {
            if rate <= 0 { return 0 }
            if rate < moderate { return rate / moderate / 3 }
            if rate < heavy { return 1.0 / 3 + (rate - moderate) / (heavy - moderate) / 3 }
            return min(1, 2.0 / 3 + (rate - heavy) / heavy / 3)
        }
        let rainRate = max(rain, snowfall > 0 ? 0 : precipitation) * 4
        return max(scale(rainRate, 2.5, 7.6), scale(snowfall * 4, 0.5, 1.0))
    }
}

public struct Forecast: Equatable, Codable, Sendable {
    public var location: Coordinate
    public var timeZoneIdentifier: String
    public var current: CurrentConditions
    public var hourly: [HourlyForecast]
    public var daily: [DailyForecast]
    public var source: String
    public var fetchedAt: Date
    /// Set when `current` comes from a real station observation rather than the forecast model.
    public var observation: Observation?
    /// The next couple of hours in 15-minute steps. Empty if the provider has none.
    public var minutely: [PrecipitationSlot]
    /// Set when the radar changed "now" (rain or snow falling here).
    public var radar: RadarNow?
    /// Where "now"'s sky (rain, snow, cloud) came from, for the caption: "radar over this spot",
    /// "Toronto Pearson, 25 km away" or "the forecast". nil means the forecast.
    public var skySource: String?
    /// The model's own hours from yesterday 00:00 through today, before any blending or station
    /// changes, for like-for-like "than yesterday" comparisons. nil when the provider has no past hours.
    public var recentHours: [HourlyForecast]?
    /// True when the daily highs and lows include `ModelBlend.highAllowance` / `lowAllowance` for
    /// the peak that falls between hours, so tonight's low gets the same allowance.
    public var extremesIncludePeak: Bool?
    /// What radar, the models and reports each said about the next two hours, before merging
    /// (the chips under Next 2 hours). nil on copies saved before it existed.
    public var nowcastEvidence: NowcastEvidence?
    /// Rain or snow the Now card showed here earlier today (`FellToday`), for today's row.
    public var fellToday: FellToday?
    /// Rain or snow two or more airports nearby reported earlier today (`TodayReports`).
    public var reportedToday: ReportedToday?

    public init(location: Coordinate, timeZoneIdentifier: String, current: CurrentConditions,
                hourly: [HourlyForecast], daily: [DailyForecast], source: String, fetchedAt: Date,
                observation: Observation? = nil, minutely: [PrecipitationSlot] = []) {
        self.location = location
        self.timeZoneIdentifier = timeZoneIdentifier
        self.current = current
        self.hourly = hourly
        self.daily = daily
        self.source = source
        self.fetchedAt = fetchedAt
        self.observation = observation
        self.minutely = minutely
    }

    public var timeZone: TimeZone { TimeZone(identifier: timeZoneIdentifier) ?? .current }

    /// The next `count` hours, starting with the hour that contains `date`.
    public func upcomingHours(from date: Date = Date(), count: Int = 24) -> [HourlyForecast] {
        Array(hourly.filter { $0.time.addingTimeInterval(3600) > date }.prefix(count))
    }

    /// The hours left today in the forecast's time zone, from the current one (for when to wear
    /// sunscreen and today's UV peak).
    public func restOfTodayHours(from date: Date = Date()) -> [HourlyForecast] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return upcomingHours(from: date, count: 24).filter { calendar.isDate($0.time, inSameDayAs: date) }
    }

    /// The next hours, with the first one showing current conditions (the same numbers as the
    /// "now" card, which may come from a nearby station) instead of the forecast for that hour.
    /// Smoothing runs over at least 48 hours before trimming so every caller (19, 24, 30, 48h)
    /// sees identical numbers for overlapping hours.
    public func hoursStartingNow(from date: Date = Date(), count: Int = 24) -> [HourlyForecast] {
        var hours = upcomingHours(from: date, count: max(count, 48))
        guard !hours.isEmpty else { return hours }
        let c = current
        hours[0].temperature = c.temperature
        hours[0].feelsLike = c.feelsLike
        hours[0].condition = c.condition
        hours[0].isDay = c.isDay
        hours[0].humidity = c.humidity ?? hours[0].humidity
        hours[0].windSpeed = c.windSpeed ?? hours[0].windSpeed
        hours[0].windDirection = c.windDirection ?? hours[0].windDirection
        hours[0].windGusts = c.windGusts ?? hours[0].windGusts
        if let r = radar, r.isPrecipitating {
            if r.isSnowing { hours[0].snowfall = max(hours[0].snowfall ?? 0, r.snowCmPerHour) }
            if r.isRaining { hours[0].rain = max(hours[0].rain ?? 0, r.rainMmPerHour) }
        }
        hours = alignDisplayedExtremes(hours, at: date, skipFirst: true)
        return Array(Self.withoutRoundingBlips(hours, keep: dayExtremeTimes(at: date)).prefix(count))
    }

    /// The hours of `day` as displayed on the Day detail screen: blip-smoothed with the same
    /// extreme protections as the main strip, and for Today, the active current hour matching "Now".
    public func displayHours(on day: DailyForecast, at date: Date = Date()) -> [HourlyForecast] {
        var hrs = hours(on: day)
        guard !hrs.isEmpty else { return hrs }
        if abs(current.time.timeIntervalSince(date)) < 3600,
           let idx = hrs.firstIndex(where: { $0.time <= date && $0.time.addingTimeInterval(3600) > date }) {
            let c = current
            hrs[idx].temperature = c.temperature
            hrs[idx].feelsLike = c.feelsLike
            hrs[idx].condition = c.condition
            hrs[idx].isDay = c.isDay
            hrs[idx].humidity = c.humidity ?? hrs[idx].humidity
            hrs[idx].windSpeed = c.windSpeed ?? hrs[idx].windSpeed
            hrs[idx].windDirection = c.windDirection ?? hrs[idx].windDirection
            hrs[idx].windGusts = c.windGusts ?? hrs[idx].windGusts
        }
        hrs = alignDisplayedExtremes(hrs, at: date, skipFirst: false)
        return Self.withoutRoundingBlips(hrs, keep: dayExtremeTimes(at: date))
    }

    /// Aligns each day's warmest displayed hour with `day.high` when `extremesIncludePeak` is
    /// enabled, keeping the Now card summary, hourly curve, and daily rows uniform.
    private func alignDisplayedExtremes(_ hours: [HourlyForecast], at date: Date, skipFirst: Bool) -> [HourlyForecast] {
        guard extremesIncludePeak == true, !hours.isEmpty else { return hours }
        var out = hours
        let hasActiveNow = abs(current.time.timeIntervalSince(date)) < 3600
        func isLockedNow(_ idx: Int) -> Bool {
            if skipFirst && idx == 0 { return true }
            return hasActiveNow && out[idx].time <= date && out[idx].time.addingTimeInterval(3600) > date
        }
        let extremes = dayExtremeTimes(at: date)
        for day in displayDaily(at: date) {
            let dayHours = self.hours(on: day)
            let dayTimes = Set(dayHours.map(\.time))
            if let peak = highHours(on: day).max(by: { $0.temperature < $1.temperature }),
               let idx = out.firstIndex(where: { $0.time == peak.time }), !isLockedNow(idx) {
                let delta = day.high - out[idx].temperature
                if delta > 0 && delta <= 2.5 {
                    // Lift the hours either side too, tapering off, so the peak meets the day's high
                    // without a one-hour spike. They stay below the peak (each was no warmer before),
                    // and the day's other extremes (its low, tonight's low) and "now" are left alone.
                    for (offset, share) in Self.peakLiftShares {
                        let j = idx + offset
                        guard out.indices.contains(j), dayTimes.contains(out[j].time), !isLockedNow(j),
                              offset == 0 || !extremes.contains(out[j].time) else { continue }
                        out[j].temperature += delta * share
                        out[j].feelsLike = out[j].feelsLike.map { $0 + delta * share }
                    }
                    out[idx].temperature = day.high
                }
            }
        }
        // The same for tonight's low: the coldest hour tonight meets the low on the Now card, so
        // "Cooling to a low of -1° by 6 am" and the curve agree with "L: -1°" (Saad, 2026-12-07).
        let tonight = tonightHours(from: date)
        let tonightTimes = Set(tonight.map(\.time))
        if let low = displayDay(at: date)?.low,
           let trough = tonight.min(by: { $0.temperature < $1.temperature }),
           let idx = out.firstIndex(where: { $0.time == trough.time }), !isLockedNow(idx) {
            // Only the between-hours allowance; a low pulled down by a cold reading now stays off the curve.
            let delta = out[idx].temperature - low
            if delta > 0 && delta <= ModelBlend.lowAllowance + 0.5 {
                for (offset, share) in Self.peakLiftShares {
                    let j = idx + offset
                    guard out.indices.contains(j), tonightTimes.contains(out[j].time), !isLockedNow(j),
                          offset == 0 || !extremes.contains(out[j].time) else { continue }
                    out[j].temperature -= delta * share
                    out[j].feelsLike = out[j].feelsLike.map { $0 - delta * share }
                }
                out[idx].temperature = low
            }
        }
        return out
    }

    /// How much of the lift to the day's high each hour around the peak gets (`alignDisplayedExtremes`).
    static let peakLiftShares: [(Int, Double)] = [(-2, 0.3), (-1, 0.65), (0, 1), (1, 0.65), (2, 0.3)]

    /// The hour of each day's highest and lowest temperature, and of tonight's low. The hourly
    /// curve leaves these as they are, so it always shows the same high and low as the daily rows.
    func dayExtremeTimes(at date: Date = Date()) -> Set<Date> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        // Group by day, looking up a day's bounds only when an hour falls outside the last ones.
        var byDay: [Date: [HourlyForecast]] = [:]
        var dayStart = Date.distantFuture, dayEnd = Date.distantPast
        for h in hourly {
            if h.time < dayStart || h.time >= dayEnd {
                dayStart = calendar.startOfDay(for: h.time)
                dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? h.time.addingTimeInterval(1)
            }
            byDay[dayStart, default: []].append(h)
        }
        var out = Set<Date>()
        for hours in byDay.values {
            if let hi = hours.max(by: { $0.temperature < $1.temperature }) { out.insert(hi.time) }
            if let hi = Self.highSubset(hours, calendar: calendar).max(by: { $0.temperature < $1.temperature }) {
                out.insert(hi.time)
            }
            if let lo = hours.min(by: { $0.temperature < $1.temperature }) { out.insert(lo.time) }
        }
        if let coldestTonight = tonightHours(from: date).min(by: { $0.temperature < $1.temperature }) {
            out.insert(coldestTonight.time)
        }
        return out
    }

    /// A flat 6.4°, 6.5°, 6.4° reads "6°, 7°, 6°": one hour pops up or down only because it sits
    /// on the other side of a rounding line. When an hour's rounded value differs from two
    /// neighbours that agree, and the hour itself is within half a degree of them, it takes their
    /// average, which rounds the same as they do. Real one-hour changes are bigger and stay.
    /// Hours in `keep` (a day's high or low) are never changed.
    static func withoutRoundingBlips(_ hours: [HourlyForecast],
                                     unit: TemperatureUnit = UnitSettings.current.temperature,
                                     keep: Set<Date> = []) -> [HourlyForecast] {
        guard hours.count >= 3 else { return hours }
        var out = hours
        for i in 1..<(hours.count - 1) where !keep.contains(hours[i].time) {
            let a = unit.convert(hours[i - 1].temperature), b = unit.convert(hours[i].temperature)
            let c = unit.convert(hours[i + 1].temperature)
            guard a.rounded() == c.rounded(), b.rounded() != a.rounded(), abs(b - (a + c) / 2) < 0.6 else { continue }
            let fixed = (hours[i - 1].temperature + hours[i + 1].temperature) / 2
            let shift = fixed - hours[i].temperature
            out[i].temperature = fixed
            out[i].feelsLike = out[i].feelsLike.map { $0 + shift }
        }
        return out
    }

    /// The forecast hour that contains `date`, for values the "now" request doesn't carry
    /// (UV, visibility, dew point).
    public func hour(at date: Date = Date()) -> HourlyForecast? {
        upcomingHours(from: date, count: 1).first
    }

    /// Today's row of the daily forecast, in the place's time zone.
    public func day(at date: Date = Date()) -> DailyForecast? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return daily.first { calendar.isDate($0.date, inSameDayAs: date) } ?? daily.first
    }

    /// Forecast hours that make up tonight: from 6 PM (or `date`, if later) through 9 AM tomorrow.
    /// Before 6 AM "tonight" is the night we're in, so the window is `date` through 9 AM today.
    /// When `current` covers the active hour (`abs(current.time - date) < 3600`), prefers future
    /// hours (`> date`) so an already-started hour replaced by "Now" doesn't skew tonight's min.
    private func tonightHours(from date: Date) -> [HourlyForecast] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let startOfToday = calendar.startOfDay(for: date)
        let start: Date, end: Date
        if calendar.component(.hour, from: date) < 6 {
            guard let nineAM = calendar.date(byAdding: .hour, value: 9, to: startOfToday) else { return [] }
            start = date
            end = nineAM
        } else {
            guard let sixPM = calendar.date(byAdding: .hour, value: 18, to: startOfToday),
                  let nineAMTomorrow = calendar.date(byAdding: .hour, value: 33, to: startOfToday) else { return [] }
            start = max(date, sixPM)
            end = nineAMTomorrow
        }
        // From the hour that contains `start`, so 7:40 PM still counts the 7 PM hour when current is stale.
        let from = start.addingTimeInterval(-3599)
        if abs(current.time.timeIntervalSince(date)) < 3600 {
            let future = hourly.filter { $0.time > max(date, start.addingTimeInterval(-3599)) && $0.time <= end }
            if !future.isEmpty { return future }
        }
        return hourly.filter { $0.time >= from && $0.time <= end }
    }

    /// Lowest forecast temperature tonight: from 6 PM (or `date`, if later) through 9 AM tomorrow.
    /// Before 6 AM "tonight" is the night we're in, so the window is `date` through 9 AM today.
    public func tonightLow(from date: Date = Date()) -> Double? {
        tonightHours(from: date).map(\.temperature).min()
    }

    /// A saved forecast shown later (the network failed): "now" moves to the forecast hour for
    /// `date`, since the old station reading and radar no longer describe it. Within the hour it
    /// was made, the forecast is returned as it is.
    public func rolledForward(to date: Date = Date()) -> Forecast {
        guard date.timeIntervalSince(current.time) > 3600, let h = hour(at: date) else { return self }
        var copy = self
        copy.current = CurrentConditions(time: date, temperature: h.temperature, feelsLike: h.feelsLike ?? h.temperature,
                                         feelsLikeKind: .apparent, humidity: h.humidity, windSpeed: h.windSpeed,
                                         windDirection: h.windDirection, precipitation: h.precipitation,
                                         condition: h.condition, isDay: h.isDay, pressure: nil, windGusts: h.windGusts)
        copy.observation = nil
        copy.radar = nil
        copy.skySource = nil
        return copy
    }

    /// The daily rows as every screen and the widget show them: today's low is tonight's low
    /// (like The Weather Network), never above today's high. Use this instead of `daily` for
    /// anything displayed, so the list, the Now card, the day screen and the widget agree.
    /// Tomorrow's high and low as the daily list shows them, written down for "How we did".
    public func appTomorrow(at date: Date = Date()) -> (high: Double, low: Double)? {
        guard let i = todayIndex(at: date) else { return nil }
        let rows = displayDaily(at: date)
        guard i + 1 < rows.count else { return nil }
        return (rows[i + 1].high, rows[i + 1].low)
    }

    /// The likely snow for a row of `displayDaily(at:)` ("2–5 cm" where the models differ), from
    /// the hours still to come that day: `ModelBlend.likelySnow`.
    public func likelySnow(for row: DailyForecast, at date: Date = Date()) -> (lo: Double, hi: Double)? {
        guard let snow = row.snowfallSum, snow >= 1 else { return nil }
        let hours = self.hours(on: row).filter { $0.time.addingTimeInterval(3600) > date }
        guard !hours.isEmpty, hours.allSatisfy({ $0.modelPrecipitation != nil }) else { return nil }
        var totals: [String: Double] = [:], counts: [String: Int] = [:]
        for h in hours {
            for (m, mm) in h.modelPrecipitation ?? [:] {
                totals[m, default: 0] += mm
                counts[m, default: 0] += 1
            }
        }
        let full = totals.filter { counts[$0.key] == hours.count }.map(\.value)
        let water = hours.reduce(0) { $0 + ($1.precipitation ?? 0) }
        return ModelBlend.likelySnow(snowCm: snow, precipitationMm: water, modelTotalsMm: full)
    }

    public func displayDaily(at date: Date = Date()) -> [DailyForecast] {
        guard let todayIndex = todayIndex(at: date) else { return daily }
        var rows = daily
        // A mild night left over from yesterday isn't the day's high (see `highHours`).
        for i in rows.indices {
            let all = hours(on: rows[i])
            let daytime = highHours(on: rows[i])
            guard daytime.count < all.count, let warmest = daytime.map(\.temperature).max() else { continue }
            let allowance = extremesIncludePeak == true ? ModelBlend.highAllowance : 0
            rows[i].high = min(rows[i].high, warmest + allowance)
        }
        rows[todayIndex] = restOfToday(rows[todayIndex], at: date)
        // 25 Dec in Milton: flurrying, the Now card said so, and today's row showed a dry cloud
        // because no model had snow in the hours left, and still at 6 pm after the flurries ended.
        // What's falling now, or fell here earlier today, is part of today.
        let fallingNow = abs(current.time.timeIntervalSince(date)) < 7200 && current.condition.isPrecipitation
            ? current.condition : nil
        let fellEarlier = fellToday.flatMap { $0.covers(self, at: date) ? $0.condition : nil }
        let reported = reportedToday.flatMap { $0.day == FellToday.dayKey(date, timeZone) ? $0.condition : nil }
        if let wet = fallingNow ?? fellEarlier ?? reported, !rows[todayIndex].condition.isPrecipitation {
            rows[todayIndex].condition = Self.showers(wet)
        }
        if let tonight = tonightLow(from: date) {
            let allowance = extremesIncludePeak == true ? ModelBlend.lowAllowance : 0
            var low = tonight - allowance
            // Never show a daily low warmer than right now or today's remaining hours.
            if abs(current.time.timeIntervalSince(date)) < 7200 {
                low = min(low, current.temperature)
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let endOfToday = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date)) ?? date
            let from = abs(current.time.timeIntervalSince(date)) < 3600 ? date.addingTimeInterval(1) : date.addingTimeInterval(-3599)
            if let remMin = hourly.filter({ $0.time >= from && $0.time <= endOfToday }).map(\.temperature).min() {
                low = min(low, remMin - allowance)
            }
            rows[todayIndex].low = min(low, rows[todayIndex].high)
        }
        return rows
    }

    /// Today's row counts only what's left of today, from the hour we're in, like the Today and
    /// tonight cards and the hourly curve. Without this, rain or snow that ended before you looked
    /// kept today's chance high: on 15 Dec 2026 at 7:33 AM Milton's list said 77% and 2 mm of
    /// snow for today, from flurries that ended by 1 AM, while Morning to Overnight and the
    /// hourly Rain tab showed a dry, cloudy day. The chance is the day recipe (`dailyChance`)
    /// over the rest of the day's model totals, never below the wettest hour left; the amounts
    /// drop what fell in the past hours; the icon is re-picked from the hours left.
    func restOfToday(_ day: DailyForecast, at date: Date) -> DailyForecast {
        let all = hours(on: day)
        let rest = all.filter { $0.time.addingTimeInterval(3600) > date }
        guard !rest.isEmpty, rest.count < all.count else { return day }
        let past = all.filter { $0.time.addingTimeInterval(3600) <= date }
        var d = day
        let peak = rest.compactMap(\.precipitationProbability).max()
        var totals: [String: Double] = [:], counts: [String: Int] = [:]
        for h in rest {
            for (model, mm) in h.modelPrecipitation ?? [:] {
                totals[model, default: 0] += mm
                counts[model, default: 0] += 1
            }
        }
        let full = totals.filter { counts[$0.key] == rest.count }
        if var chance = ModelBlend.dailyChance(openMeteo: peak,
                                               wet: full.values.filter { $0 >= ModelBlend.wetDayMm }.count,
                                               of: full.count, dayIndex: 0) {
            if let whole = day.precipitationProbability { chance = min(chance, whole) }
            if let peak { chance = max(chance, peak) }
            d.precipitationProbability = chance
        }
        if let rain = d.rainSum {
            d.rainSum = max(0, rain - past.reduce(0) { $0 + ($1.rain ?? 0) })
        }
        if let snow = d.snowfallSum {
            d.snowfallSum = max(0, snow - past.reduce(0) { $0 + ($1.snowfall ?? 0) })
        }
        if let wetHours = d.precipitationHours {
            d.precipitationHours = max(0, wetHours - Double(past.filter { ($0.precipitation ?? 0) >= 0.1 }.count))
        }
        return Self.headline(d, hours: rest)
    }

    /// What's falling now as a day's icon: snow or rain showers for a passing fall.
    internal static func showers(_ c: WeatherCondition) -> WeatherCondition {
        switch c {
        case .snow, .snowGrains: return .snowShowers
        case .rain: return .rainShowers
        default: return c
        }
    }

    /// Today's row as displayed (see `displayDaily`).
    public func displayDay(at date: Date = Date()) -> DailyForecast? {
        let rows = displayDaily(at: date)
        return todayIndex(at: date).map { rows[$0] } ?? rows.first
    }

    private func todayIndex(at date: Date) -> Int? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return daily.firstIndex { calendar.isDate($0.date, inSameDayAs: date) }
    }
}

public enum ForecastError: Error, Equatable, LocalizedError {
    case httpStatus(Int)
    case missingData(String)

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code): return "The weather service returned HTTP \(code)."
        case .missingData(let field): return "The weather service response was missing \(field)."
        }
    }
}

/// Anything that can produce a forecast for a coordinate.
public protocol ForecastProvider: Sendable {
    var name: String { get }
    var attribution: String { get }
    func forecast(for coordinate: Coordinate) async throws -> Forecast
}

/// Rain, snow, or either, so a "40%" can say what it's a chance of.
public enum ForecastConfidence: String, Codable, Sendable {
    case sure, fair, unsure

    public var label: String {
        switch self {
        case .sure: return "Models agree"
        case .fair: return "Models mostly agree"
        case .unsure: return "Models disagree"
        }
    }
}

public enum PrecipitationKind: String, Codable, Sendable {
    case rain, snow, mixed

    /// SF Symbol shown next to the percentage.
    public var symbolName: String {
        switch self {
        case .rain: return "drop.fill"
        case .snow: return "snowflake"
        case .mixed: return "cloud.sleet.fill"
        }
    }

    /// "rain", "snow", "rain or snow".
    public var noun: String {
        switch self {
        case .rain: return "rain"
        case .snow: return "snow"
        case .mixed: return "rain or snow"
        }
    }

    /// Uses forecast amounts when there are any, then the condition, then temperature.
    static func guess(rain: Double?, snow: Double?, condition: WeatherCondition,
                      low: Double, high: Double) -> PrecipitationKind {
        let r = rain ?? 0, s = snow ?? 0
        if r > 0 && s > 0 { return .mixed }
        if s > 0 { return .snow }
        if r > 0 { return .rain }
        switch condition {
        case .snow, .snowGrains, .snowShowers: return .snow
        case .freezingRain, .freezingDrizzle: return .mixed
        case .rain, .rainShowers, .drizzle, .thunderstorm, .thunderstormHail: return .rain
        default: break
        }
        if high <= 1 { return .snow }
        if low >= 3 { return .rain }
        return .mixed
    }
}

public extension Forecast {
    /// The hours that fall on `day`'s date in the forecast's time zone.
    func hours(on day: DailyForecast) -> [HourlyForecast] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        // Two calendar lookups for the day's bounds, not one per hour: this runs for every day row
        // on every redraw, and with 14 days of hours a per-hour lookup made the app lag.
        let start = calendar.startOfDay(for: day.date)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else {
            return hourly.filter { calendar.isDate($0.time, inSameDayAs: day.date) }
        }
        return hourly.filter { $0.time >= start && $0.time < end }
    }

    /// Daytime starts here for `highHours`.
    static let daytimeStartHour = 6

    /// The hours a day's high is read from: all of them, except when the hours before 6 am were
    /// warmer than all of the daytime (mild air left over from yesterday ahead of a cold front).
    /// Then the high is the daytime high, as other apps show it: on 7 Dec 2026 it was 13° at
    /// midnight and 5° all day, and "H: 14°" read as wrong (Saad).
    func highHours(on day: DailyForecast) -> [HourlyForecast] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return Self.highSubset(hours(on: day), calendar: calendar)
    }

    static func highSubset(_ hours: [HourlyForecast], calendar: Calendar) -> [HourlyForecast] {
        // `hours` are one day's, so daytime is everything from that day's 6 am.
        guard let first = hours.first,
              let sixAM = calendar.date(bySettingHour: daytimeStartHour, minute: 0, second: 0, of: first.time)
        else { return hours }
        let daytime = hours.filter { $0.time >= sixAM }
        let night = hours.filter { $0.time < sixAM }
        guard let dayMax = daytime.map(\.temperature).max(),
              let nightMax = night.map(\.temperature).max(), nightMax > dayMax + 0.5 else { return hours }
        return daytime
    }
}

public extension Forecast {
    /// Below this chance a day isn't headlined as rain or snow, even if the model has a few wet hours.
    static let headlineChance: Double = 35

    /// Open-Meteo's daily weather code is the worst hour of the day, so a brief overnight flurry
    /// makes a 13° day say "Snow". Re-pick each day's headline from its hours.
    func withDailyHeadlines() -> Forecast {
        var copy = self
        copy.daily = daily.map { Self.headline($0, hours: hours(on: $0)) }
        return copy
    }

    /// One day's headline and "Rain then snow" summary, picked from `hours` (the day's, or for
    /// today's displayed row the hours left).
    internal static func headline(_ day: DailyForecast, hours: [HourlyForecast]) -> DailyForecast {
        var d = day
        d.summary = nil
        guard d.condition.isPrecipitation || d.condition == .thunderstorm || d.condition == .thunderstormHail,
              !hours.isEmpty else { return d }
        // A low chance only means a dry day when the models also expect little: 2 mm over
        // 7 hours is a wet day whatever the probability says.
        let wetHours = hours.filter { ($0.precipitation ?? 0) >= 0.1 }.count
        // The amounts come from the hours themselves where they carry them: on 27 Dec today's row
        // showed snow at 21% while Afternoon and Evening were dry clouds at 15% and 11%, because
        // the day's snow total, less what the past hours had, left more than the hours to come held.
        let dayTotal = (d.rainSum ?? 0) + (d.snowfallSum ?? 0) * 0.7
        let total = hours.contains(where: { $0.rain != nil || $0.snowfall != nil })
            ? min(dayTotal, hours.reduce(0) { $0 + ($1.rain ?? 0) + ($1.snowfall ?? 0) * 0.7 })
            : dayTotal
        let substantial = total >= 1 || wetHours >= 3
        if (d.precipitationProbability ?? 100) < Self.headlineChance, !substantial {
            d.condition = Self.dryHeadline(hours)
            return d
        }
        // Which kind falls when, from the wet hours.
        let wet = hours.filter { ($0.precipitation ?? 0) >= 0.1 || ($0.snowfall ?? 0) > 0 || ($0.rain ?? 0) > 0 }
        let kinds = wet.map { h -> PrecipitationKind in
            if (h.snowfall ?? 0) > 0 && (h.rain ?? 0) <= 0 { return .snow }
            if (h.rain ?? 0) > 0 && (h.snowfall ?? 0) <= 0 { return .rain }
            return h.temperature <= 1 ? .snow : .rain
        }
        guard let first = kinds.first, let last = kinds.last else { return d }
        let hasRain = kinds.contains(.rain), hasSnow = kinds.contains(.snow)
        if hasRain && hasSnow {
            d.summary = first == .rain && last == .snow ? "Rain then snow"
                : first == .snow && last == .rain ? "Snow then rain" : "Rain and snow"
            let snowHours = kinds.filter { $0 == .snow }.count
            d.condition = snowHours * 2 > kinds.count ? .snow : .rain
        } else if hasRain, d.condition == .snow || d.condition == .snowShowers || d.condition == .snowGrains {
            d.condition = .rain
        } else if hasSnow, d.condition == .rain || d.condition == .rainShowers || d.condition == .drizzle {
            d.condition = .snow
        }
        return d
    }

    /// The most common sky among the day's daylight hours, ignoring the odd wet one.
    private static func dryHeadline(_ hours: [HourlyForecast]) -> WeatherCondition {
        let pool = hours.filter(\.isDay).isEmpty ? hours : hours.filter(\.isDay)
        var counts: [WeatherCondition: Int] = [:]
        for h in pool where !h.condition.isPrecipitation { counts[h.condition, default: 0] += 1 }
        return counts.max { $0.value < $1.value || ($0.value == $1.value && $0.key.rawValue > $1.key.rawValue) }?.key ?? .overcast
    }
}


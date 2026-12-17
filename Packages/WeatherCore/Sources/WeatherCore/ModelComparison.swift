import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The same day from several weather models, side by side, so you can see how sure the forecast is.
public enum WeatherModel: String, CaseIterable, Sendable {
    /// Khan Weather's own weighted average (ModelBlend); worked out here, not asked of Open-Meteo.
    case blend = "khan_blend"
    case bestMatch = "best_match"
    case canada = "gem_seamless"
    case canadaHighRes = "gem_hrdps_continental"
    case us = "gfs_seamless"
    case usHighRes = "gfs_hrrr"
    case europe = "ecmwf_ifs025"
    case uk = "ukmo_seamless"
    case germany = "icon_seamless"
    case europeAI = "ecmwf_aifs025_single"
    // Regional and newer models, asked for only where they cover the spot (BlendRegion.models).
    case usBlend = "ncep_nbm_conus"
    case europeHighRes = "ecmwf_ifs"
    case france = "meteofrance_seamless"
    case netherlands = "knmi_seamless"
    case denmark = "dmi_seamless"
    case norway = "metno_seamless"
    case japan = "jma_seamless"
    case swiss = "meteoswiss_icon_seamless"
    case usAI = "ncep_aigfs025"
    case china = "cma_grapes_global"
    case japanGlobal = "jma_gsm"

    public var name: String {
        switch self {
        case .blend: return "Khan Weather blend"
        case .bestMatch: return "Open-Meteo best match"
        case .canada: return "Environment Canada (GEM)"
        case .canadaHighRes: return "Environment Canada high-res (HRDPS)"
        case .us: return "NOAA (GFS)"
        case .usHighRes: return "NOAA high-res (HRRR)"
        case .europe: return "European (ECMWF)"
        case .uk: return "UK Met Office"
        case .germany: return "German (ICON)"
        case .europeAI: return "European AI (AIFS)"
        case .usBlend: return "NOAA National Blend (NBM)"
        case .europeHighRes: return "European 9 km (ECMWF IFS)"
        case .france: return "Météo-France (ARPEGE/AROME)"
        case .netherlands: return "Dutch KNMI (HARMONIE)"
        case .denmark: return "Danish DMI (HARMONIE)"
        case .norway: return "MET Norway"
        case .japan: return "JMA (Japan)"
        case .swiss: return "MeteoSwiss (ICON-CH)"
        case .usAI: return "NOAA AI (AIGFS)"
        case .china: return "CMA (China Global)"
        case .japanGlobal: return "JMA Global (GSM)"
        }
    }

    /// The model Khan Weather's own temperatures come from at this spot.
    public static func usedForTemperatures(at coordinate: Coordinate) -> WeatherModel {
        OpenMeteoProvider.usesBlend(coordinate) ? .blend : .bestMatch
    }

    /// The models asked of Open-Meteo for the comparison everywhere.
    public static let requested: [WeatherModel] = [
        .bestMatch, .canada, .canadaHighRes, .us, .usHighRes, .europe, .uk, .germany, .europeAI,
    ]

    /// The comparison's models at a spot: the usual ones plus the regional models the blend
    /// uses there.
    public static func requested(at coordinate: Coordinate) -> [WeatherModel] {
        requested + BlendRegion.at(coordinate).models.filter { !requested.contains($0) }
    }
}

public struct ModelDay: Equatable, Sendable, Identifiable {
    public var model: WeatherModel
    public var date: Date
    public var high: Double?
    public var low: Double?
    public var condition: WeatherCondition
    public var rainMm: Double?
    public var snowCm: Double?
    public var id: String { "\(model.rawValue)-\(date.timeIntervalSince1970)" }
}

/// The last comparison for each spot, kept for half an hour, so opening the 10-day grid after
/// Compare models (or either screen after the accuracy tracker's daily check) shows at once instead
/// of asking Open-Meteo again. The same in android/core (ModelDayCache).
public final class ModelDayCache: @unchecked Sendable {
    public static let shared = ModelDayCache()
    static let maxAge: TimeInterval = 30 * 60

    private let lock = NSLock()
    private var entries: [String: (at: Date, days: [ModelDay])] = [:]

    public init() {}

    static func key(_ c: Coordinate, forecastDays: Int) -> String {
        String(format: "%.2f,%.2f,%d", c.latitude, c.longitude, forecastDays)
    }

    func days(for key: String, now: Date) -> [ModelDay]? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = entries[key], now.timeIntervalSince(entry.at) < Self.maxAge else { return nil }
        return entry.days
    }

    func store(_ days: [ModelDay], for key: String, now: Date) {
        guard !days.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        entries[key] = (now, days)
    }
}

public struct ModelComparisonProvider: Sendable {
    private let loader: HTTPLoader
    private let cache: ModelDayCache
    private let now: @Sendable () -> Date
    public init(loader: @escaping HTTPLoader = defaultLoader, cache: ModelDayCache = .shared,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.loader = loader
        self.cache = cache
        self.now = now
    }

    static let fields = ["weather_code", "temperature_2m_max", "temperature_2m_min", "rain_sum", "showers_sum", "snowfall_sum"]
    /// The next 24 hours, so today's rain, snow and icon can count only the hours still to come.
    static let hourlyFields = ["weather_code", "rain", "showers", "snowfall"]

    /// Models that have been on the comparison from the start, used again if a newer one is refused.
    static let core: [WeatherModel] = [.bestMatch, .canada, .us, .europe, .germany]

    public func days(at coordinate: Coordinate, forecastDays: Int = 10) async throws -> [ModelDay] {
        let key = ModelDayCache.key(coordinate, forecastDays: forecastDays)
        if let cached = cache.days(for: key, now: now()) { return cached }
        let days: [ModelDay]
        do {
            days = try await self.days(at: coordinate, models: WeatherModel.requested(at: coordinate), forecastDays: forecastDays)
        } catch let error where Self.modelWasRefused(error) {
            days = try await self.days(at: coordinate, models: Self.core, forecastDays: forecastDays)
        }
        cache.store(days, for: key, now: now())
        return days
    }

    /// Only a refusal of the request itself (a model Open-Meteo won't serve at this spot) is worth
    /// asking again with fewer models. A timeout, a dropped connection, a rate limit (429) or a
    /// server error would fail the same way and only double the wait.
    static func modelWasRefused(_ error: Error) -> Bool {
        if case ForecastError.httpStatus(let code) = error { return (400..<500).contains(code) && code != 429 }
        return false
    }

    /// Why the comparison couldn't load, in plain words for the screen. Same text on Android.
    public static func failureReason(_ error: Error) -> String {
        if case ForecastError.httpStatus(let code) = error {
            if code == 429 { return "Open-Meteo is limiting requests from your network right now (error 429). Try again in a minute." }
            if code >= 500 { return "Open-Meteo, the model service, had a problem (error \(code)). Try again in a minute." }
            return "Open-Meteo turned the request away (error \(code))."
        }
        if case ForecastError.missingData = error { return "Open-Meteo's answer was missing the daily forecast." }
        if let url = error as? URLError {
            switch url.code {
            case .timedOut:
                return "Open-Meteo, the model service, didn't answer in time. Try again in a minute."
            case .cannotFindHost, .dnsLookupFailed:
                return "Your phone couldn't look up Open-Meteo's address. A DNS filter or a network problem may be blocking it."
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .internationalRoamingOff, .dataNotAllowed:
                return "Your phone couldn't reach Open-Meteo, the model service. Check your connection and try again."
            default: break
            }
        }
        return "The models couldn't load: \(error.localizedDescription)"
    }

    /// Shown when Open-Meteo answered but had nothing for the day.
    public static let noModelsReason = "Open-Meteo sent no models for this day."

    func days(at coordinate: Coordinate, models: [WeatherModel], forecastDays: Int) async throws -> [ModelDay] {
        let c = coordinate.rounded
        var parts = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        parts.queryItems = [
            URLQueryItem(name: "latitude", value: String(c.latitude)),
            URLQueryItem(name: "longitude", value: String(c.longitude)),
            URLQueryItem(name: "daily", value: Self.fields.joined(separator: ",")),
            URLQueryItem(name: "hourly", value: Self.hourlyFields.joined(separator: ",")),
            URLQueryItem(name: "forecast_hours", value: "24"),
            URLQueryItem(name: "models", value: models.map(\.rawValue).joined(separator: ",")),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "timeformat", value: "unixtime"),
            URLQueryItem(name: "forecast_days", value: String(forecastDays)),
        ]
        return try Self.parse(try await fetch(parts.url!, loader: loader), models: models,
                              region: BlendRegion.at(coordinate), now: now())
    }

    /// With several models, Open-Meteo suffixes each field: "temperature_2m_max_gem_seamless".
    static func parse(_ data: Data, models: [WeatherModel] = WeatherModel.requested,
                      region: BlendRegion = .home, now: Date? = nil) throws -> [ModelDay] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let daily = root["daily"] as? [String: Any],
              let times = daily["time"] as? [NSNumber] else { throw ForecastError.missingData("daily") }
        func series(_ field: String, _ model: WeatherModel) -> [Double?] {
            let raw = (daily["\(field)_\(model.rawValue)"] ?? daily[field]) as? [Any] ?? []
            return raw.map { ($0 as? NSNumber)?.doubleValue }
        }
        var out: [ModelDay] = []
        for model in models {
            let hi = series("temperature_2m_max", model), lo = series("temperature_2m_min", model)
            let code = series("weather_code", model), rain = series("rain_sum", model)
            let showers = series("showers_sum", model), snow = series("snowfall_sum", model)
            for (i, t) in times.enumerated() {
                func at(_ a: [Double?]) -> Double? { i < a.count ? a[i] : nil }
                guard at(hi) != nil || at(lo) != nil else { continue }   // model doesn't reach this far
                out.append(ModelDay(model: model, date: Date(timeIntervalSince1970: t.doubleValue),
                                    high: at(hi), low: at(lo),
                                    condition: WeatherCondition(wmoCode: at(code).map { Int($0) }),
                                    rainMm: OpenMeteoProvider.sum(at(rain), at(showers)), snowCm: SnowWater.fromOpenMeteo(at(snow))))
            }
        }
        if let now, let hourly = root["hourly"] as? [String: Any] {
            out = restOfToday(out, hourly: hourly, dayStarts: times.map(\.doubleValue), models: models, now: now)
        }
        return out + blendRows(out, region: region)
    }

    /// Today's rain, snow and icon from only the hours still to come, like the app's Today row
    /// (`Forecast.restOfToday`), so rain or snow that already fell doesn't show as today's.
    /// The high and low stay midnight to midnight. Each hour's amount covers the hour before it,
    /// so an hour counts while any of it is still ahead and it started before midnight.
    /// A model with no hours left keeps its whole-day numbers.
    static func restOfToday(_ days: [ModelDay], hourly: [String: Any], dayStarts: [Double],
                            models: [WeatherModel], now: Date) -> [ModelDay] {
        let t = now.timeIntervalSince1970
        guard let i = dayStarts.lastIndex(where: { $0 <= t }),
              let times = (hourly["time"] as? [NSNumber])?.map(\.doubleValue) else { return days }
        let start = dayStarts[i]
        let end = i + 1 < dayStarts.count ? dayStarts[i + 1] : start + 86_400
        guard t < end else { return days }
        let rest = times.indices.filter { times[$0] > t && times[$0] - 3600 < end }
        guard !rest.isEmpty else { return days }
        func series(_ field: String, _ model: WeatherModel) -> [Double?] {
            let raw = (hourly["\(field)_\(model.rawValue)"] ?? hourly[field]) as? [Any] ?? []
            return raw.map { ($0 as? NSNumber)?.doubleValue }
        }
        var out = days
        for model in models {
            guard let row = out.firstIndex(where: { $0.model == model && $0.date.timeIntervalSince1970 == start }) else { continue }
            func values(_ field: String) -> [Double] {
                let s = series(field, model)
                return rest.compactMap { $0 < s.count ? s[$0] : nil }
            }
            let codes = values("weather_code")
            guard let worst = codes.max() else { continue }   // no hours from this model
            let rain = values("rain") + values("showers"), snow = values("snowfall")
            let snowTotal: Double = snow.reduce(0, +)
            out[row].condition = WeatherCondition(wmoCode: Int(worst))
            out[row].rainMm = rain.isEmpty ? nil : rain.reduce(0, +)
            out[row].snowCm = snow.isEmpty ? nil : SnowWater.fromOpenMeteo(snowTotal) as Double
        }
        return out
    }

    /// The row for the model Khan Weather uses shows the app's own high and low for the day
    /// rather than a blend of each model's daily max/min. Pass `Forecast.daily` so Today compares
    /// midnight-to-midnight alongside the other models; days it doesn't have keep the computed blend.
    public static func showingApp(_ rows: [ModelDay], appDays: [DailyForecast], used: WeatherModel,
                                  timeZone: TimeZone) -> [ModelDay] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return rows.map { row in
            guard row.model == used,
                  let day = appDays.first(where: { calendar.isDate($0.date, inSameDayAs: row.date) }) else { return row }
            var r = row
            r.high = day.high
            r.low = day.low
            return r
        }
    }

    /// One "Khan Weather blend" row per day, weighted the same way as the app's temperatures.
    static func blendRows(_ days: [ModelDay], region: BlendRegion = .home) -> [ModelDay] {
        let dates = Array(Set(days.map(\.date))).sorted()
        return dates.enumerated().compactMap { index, date in
            let sameDay = days.filter { $0.date == date && region.models.contains($0.model) }
            let lead = Double(index) * 24 + 12
            func blend(_ value: (ModelDay) -> Double?) -> Double? {
                ModelBlend.blend(Dictionary(sameDay.compactMap { d in value(d).map { (d.model, $0) } },
                                            uniquingKeysWith: { a, _ in a }), leadHours: lead, region: region)
            }
            guard let high = blend(\.high), let low = blend(\.low) else { return nil }
            let condition = days.first { $0.date == date && $0.model == .bestMatch }?.condition
                ?? sameDay.first?.condition ?? .unknown
            return ModelDay(model: .blend, date: date, high: high, low: low, condition: condition,
                            rainMm: blend(\.rainMm), snowCm: blend(\.snowCm))
        }
    }
}

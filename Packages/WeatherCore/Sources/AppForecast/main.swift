import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import WeatherCore

// Prints what Khan Weather shows for each place right now, as one JSON line per place, for the
// daily comparison with other weather apps (tools/log_apps.py, .github/workflows/app-forecast-log.yml).
// It runs the same steps the app runs when it loads a place (Shared/WeatherViewModel.swift): the
// models, the blend with the relay's weights and learned corrections, the station reading, the
// relay's MOSMIX and Google hours, NOAA MOS, the radar, the observed-high correction and the
// satellite sky, then reads the rows the way every screen does (`displayDaily`).
//
//   swift run --package-path Packages/WeatherCore AppForecast milton:43.513:-79.882 [id:lat:lon ...]

struct Row: Encodable {
    let date: String
    let high: Double
    let low: Double
    let pop: Double?
}

struct Out: Encodable {
    let id: String
    let fetched: Int
    let timeZone: String?
    let rows: [Row]
    /// Next 60 hours: [unix hour, °C, chance %].
    let hourly: [[Double?]]
    /// Tomorrow night's low as the app will show it tomorrow evening ("tonight's low"), from today's
    /// forecast: the coldest hour from 6 pm tomorrow to 9 am the day after, less the low allowance.
    let nextNightLow: Double?
    let station: String?
    let blended: Bool
    let relay: Bool
    let error: String?
}

func attempt<T>(_ f: () async throws -> T?) async -> (T?, String?) {
    var lastError = "no data"
    for n in 1...3 {
        do { if let v = try await f() { return (v, nil) }; lastError = "no data" }
        catch { lastError = (error as NSError).localizedDescription }
        if n < 3 { try? await Task.sleep(nanoseconds: 5_000_000_000) }
    }
    return (nil, lastError)
}

func load(_ id: String, _ target: Coordinate) async -> Out {
    let now = Date()
    let om = OpenMeteoProvider()
    let observations = ObservationSource.provider(hyperlocal: ObservationSource.hyperlocalDefault)
    let (base, error) = await attempt { try await om.baseForecast(for: target) }
    guard let base else {
        return Out(id: id, fetched: Int(now.timeIntervalSince1970), timeZone: nil, rows: [], hourly: [],
                   nextNightLow: nil, station: nil, blended: false, relay: false, error: error ?? "no forecast")
    }
    let observation = await Deadline.run(8) { try? await observations.observation(near: target) } ?? nil
    let cold = (observation?.temperature ?? base.current.temperature) <= 4
    let bundle = await Deadline.run(6) { await RelayExtrasProvider().bundle(near: target, cold: cold) } ?? nil
    let anchor = observation?.blendAnchor
    let weights = bundle?.weights
    let temps = await om.blendOverlay(for: target, anchor: { anchor }, regionalWeights: { weights })
    let noaaMos = await Deadline.run(3) { await NoaaMosProvider().forecast(near: target) } ?? nil
    let observedHigh = await Deadline.run(6) { await ObservedHighProvider().correction(near: target) } ?? nil
    let radar: RadarNow? = ECCCRadarProvider.covers(target)
        ? (await Deadline.run(6) { try? await ECCCRadarProvider().now(at: target) } ?? nil) : nil
    let satellite = await Deadline.run(6) { await SatelliteSkyProvider().latest(at: target) } ?? nil

    let shown = (temps.map { base.applying($0) } ?? base)
        .applyingMosmixHourly(bundle?.mosmixHourly)
        .applyingNoaaMos(noaaMos)
        .applyingGoogleHourly(bundle?.googleHourly)
        .applying(observation)
        .applyingRadar(radar)
        .applyingRadarNowcast(bundle?.nowcast, radarNow: radar)
        .calibratingEnsemblePop()
        .agreeingNowWithNowcast()
        .applyingSatelliteSky(satellite)
        .applyingObservedHigh(observedHigh)

    let fmt = DateFormatter()
    fmt.locale = Locale(identifier: "en_US_POSIX")
    fmt.dateFormat = "yyyy-MM-dd"
    fmt.timeZone = shown.timeZone
    let today = fmt.string(from: now)
    let rows = shown.displayDaily(at: now)
        .filter { fmt.string(from: $0.date) >= today }
        .prefix(4)
        .map { Row(date: fmt.string(from: $0.date), high: $0.high, low: $0.low, pop: $0.precipitationProbability) }
    let hourly = shown.hourly
        .filter { $0.time >= now.addingTimeInterval(-3600) && $0.time <= now.addingTimeInterval(60 * 3600) }
        .map { [$0.time.timeIntervalSince1970, $0.temperature, $0.precipitationProbability] }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = shown.timeZone
    let tomorrowEvening = calendar.date(byAdding: .day, value: 1,
                                        to: calendar.date(bySettingHour: 18, minute: 0, second: 0, of: now) ?? now) ?? now
    let allowance = shown.extremesIncludePeak == true ? ModelBlend.lowAllowance : 0
    let nextNightLow = shown.tonightLow(from: tomorrowEvening).map { $0 - allowance }
    return Out(id: id, fetched: Int(now.timeIntervalSince1970), timeZone: shown.timeZoneIdentifier, rows: Array(rows),
               hourly: hourly, nextNightLow: nextNightLow, station: observation?.stationName, blended: temps != nil, relay: bundle != nil, error: nil)
}

let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys]
for arg in CommandLine.arguments.dropFirst() {
    let parts = arg.split(separator: ":").map(String.init)
    guard parts.count == 3, let lat = Double(parts[1]), let lon = Double(parts[2]) else {
        FileHandle.standardError.write("skipping \(arg): expected id:lat:lon\n".data(using: .utf8)!)
        continue
    }
    let out = await load(parts[0], Coordinate(latitude: lat, longitude: lon))
    if let data = try? encoder.encode(out), let line = String(data: data, encoding: .utf8) {
        print(line)
    }
}

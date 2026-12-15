import AppIntents
import CoreLocation
import SwiftUI
import UserNotifications
import WidgetKit
import WeatherCore

/// The widget can't read the app's settings (no App Group on a free Apple ID), so it has its own
/// units choice. "Same as phone" uses the phone's region, as the app's first-launch question does.
enum WidgetUnits: String, AppEnum {
    case phone, canadian, us, uk

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Units"
    static var caseDisplayRepresentations: [WidgetUnits: DisplayRepresentation] = [
        .phone: "Same as phone's region",
        .canadian: "Canadian (°C, km/h, mm)",
        .us: "US (°F, mph, in)",
        .uk: "UK (°C, mph, mm)",
    ]

    var settings: UnitSettings {
        switch self {
        case .phone: return UnitPreset.deviceDefault.settings
        case .canadian: return UnitPreset.canadian.settings
        case .us: return UnitPreset.us.settings
        case .uk: return UnitPreset.uk.settings
        }
    }
}

enum WidgetAlertNotifications: String, AppEnum {
    case off, warnings, all

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Alert notifications"
    static var caseDisplayRepresentations: [WidgetAlertNotifications: DisplayRepresentation] = [
        .off: "Off",
        .warnings: "Warnings and watches",
        .all: "All alerts",
    ]
}

struct WeatherWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Weather"
    static var description = IntentDescription("Choose the units and alert notifications.")

    /// Replaces the old °C/°F-only "Temperature unit" switch.
    @Parameter(title: "Units", default: .phone)
    var units: WidgetUnits

    /// iOS refreshes widgets far more often than it wakes a sideloaded app, so the widget also
    /// checks for alerts where you are and posts them as Khan Weather notifications.
    @Parameter(title: "Alert notifications", default: .all)
    var alertNotifications: WidgetAlertNotifications

    /// Mirrors Settings > Hyperlocal PWS stations in the app. The widget can't read the app's
    /// settings (no App Group on a free Apple ID), so it has its own switch; keep both the same.
    /// A new name (it was `useHyperlocalPWS`, default off), so widgets already on the Home Screen
    /// pick up the new default and match the app.
    @Parameter(title: "Home weather stations", default: true)
    var useHomeStations: Bool

    @Parameter(title: "Rain & storm heads-ups", description: "Also follows the rain and storm switches in the app's Settings.", default: true)
    var precipHeadsUps: Bool

    @Parameter(title: "Morning briefing (7:30 AM)", description: "Also follows the morning briefing switch in the app's Settings.", default: true)
    var morningBriefing: Bool
}

/// Alert notifications from the widget. The widget can't read the app's settings or memory (no
/// App Group on a free Apple ID), so it keeps its own list of what it has posted and uses the
/// alert's id as the notification id, which the app also uses, so both don't post the same one.
enum WidgetAlertNotifier {
    private static let seenKey = "widgetNotifiedAlertIDs"

    static func notify(_ alerts: [WeatherAlert], placeName: String?, setting: WidgetAlertNotifications) async {
        guard setting != .off, !alerts.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        let defaults = UserDefaults.standard
        let now = Date().timeIntervalSince1970
        var seen = (defaults.dictionary(forKey: seenKey) as? [String: Double] ?? [:]).filter { $0.value > now }
        let delivered = Set(await center.deliveredNotifications().map(\.request.identifier))
        for a in alerts where seen[a.id] == nil {
            switch a.kind {
            case .warning, .watch: break
            case .advisory, .statement, .other: if setting != .all { continue }
            }
            seen[a.id] = (a.expiresAt ?? a.eventEndsAt ?? Date().addingTimeInterval(2 * 86400)).timeIntervalSince1970 + 86400
            if delivered.contains(a.id) { continue }
            let content = UNMutableNotificationContent()
            content.title = "\(a.title) for \(placeName ?? "your location")"
            content.body = a.notificationBody
            content.sound = .default
            content.threadIdentifier = "your location"
            try? await center.add(UNNotificationRequest(identifier: a.id, content: content, trigger: nil))
        }
        defaults.set(seen, forKey: seenKey)
    }

    private static let lastRainKey = "widgetLastRainNotification"
    private static let lastStormKey = "widgetLastStormNotification"
    private static let lastMorningDayKey = "widgetLastMorningDay"
    private static let quietPeriod: TimeInterval = 3600

    /// Because iOS wakes widgets 40–70x/day (far more reliably than BGAppRefresh), let the widget
    /// schedule upcoming 24h rain windows, morning briefings, and immediate rain/storm alerts too.
    static func notifyHeadsUps(forecast: Forecast, placeName: String?, precip: Bool, morning: Bool, storm: StormHeadsUp?) async {
        // The app's switches win where it has left them (NotificationShare): off in the app's
        // Settings is off here too. The widget's own switches can turn them off as well.
        let app = await NotificationShare.appSwitches()
        let rainOn = precip && (app?.rain ?? true)
        let stormOn = precip && (app?.storm ?? true)
        let morningOn = morning && (app?.morning ?? true)
        let quietPeriod = app?.cooldown ?? Self.quietPeriod
        guard rainOn || stormOn || morningOn else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }

        let defaults = UserDefaults.standard
        let now = Date()
        let delivered = await center.deliveredNotifications()

        // Heads-ups the app or the widget showed, by thread (the shared cooldown).
        func recentNotification(threads: Set<String>) -> Date? {
            delivered.filter { threads.contains($0.request.content.threadIdentifier) }.map(\.date).max()
        }

        if rainOn || stormOn {
            let lastStorm = [defaults.object(forKey: lastStormKey) as? Date, recentNotification(threads: ["storm"])].compactMap { $0 }.max()
            if stormOn, let storm = StormWatch.shouldNotify(storm, lastNotified: lastStorm, quietPeriod: quietPeriod, now: now) {
                defaults.set(now, forKey: lastStormKey)
                defaults.set(now, forKey: lastRainKey)
                center.removePendingNotificationRequests(withIdentifiers: ["rain-ahead", "rain-ahead-soon", "rain-ahead-0"])
                let content = UNMutableNotificationContent()
                content.title = storm.title
                content.body = storm.body(at: now, timeZone: forecast.timeZone,
                                          distance: { WeatherFormat.distance($0) ?? "\(Int($0)) km" },
                                          speed: { WeatherFormat.wind($0) })
                content.sound = .default
                content.threadIdentifier = "storm"
                try? await center.add(
                    UNNotificationRequest(identifier: "storm-\(Int(now.timeIntervalSince1970))", content: content, trigger: nil))
            } else if rainOn {
                let lastRain = [defaults.object(forKey: lastRainKey) as? Date,
                                recentNotification(threads: ["rain", "storm"])].compactMap { $0 }.max()
                var skipFirstHour = false
                // The app's screen or this widget showed it raining or drizzling here lately: no
                // "starting" heads-up under it (6 Dec, 9:55 pm in Milton: "Rain starting in about
                // 50 min" while the app said "Drizzle").
                let screenWet = await NotificationShare.shownWet(near: forecast.location, now: now)
                let shownWet = forecast.current.condition.isWetOrStorm || screenWet
                let nowcast = forecast.nowcast(at: now)
                if let soon = RainHeadsUp.shouldNotify(nowcast, lastNotified: lastRain, quietPeriod: quietPeriod, now: now,
                                                       shownWet: shownWet),
                   let backing = forecast.rainStartBacking(soon, now: now) {
                    skipFirstHour = true
                    defaults.set(now, forKey: lastRainKey)
                    let content = UNMutableNotificationContent()
                    content.title = soon.kind == .snow ? "Snow on the way" : "Rain on the way"
                    content.body = RainHeadsUp.body(soon, at: now, timeZone: forecast.timeZone, why: backing.text)
                    content.sound = .default
                    content.threadIdentifier = "rain"
                    try? await center.add(
                        UNNotificationRequest(identifier: "rain-\(Int(now.timeIntervalSince1970))", content: content, trigger: nil))
                }
                center.removePendingNotificationRequests(withIdentifiers: ["rain-ahead", "rain-ahead-soon", "rain-ahead-0", "rain-ahead-1", "rain-ahead-2"])
                let f = DateFormatter()
                f.timeZone = forecast.timeZone
                f.timeStyle = .short
                f.dateStyle = .none
                var planned: Date?
                // Rain due later in Next 2 hours, backed: 20 minutes before it, at the nowcast's time.
                if !skipFirstHour, !shownWet, let n = nowcast, let plan = RainHeadsUp.plannedSoon(n, now: now),
                   plan.fireAt > now.addingTimeInterval(60), let backing = forecast.rainStartBacking(n, now: now),
                   lastRain.map({ plan.fireAt.timeIntervalSince($0) >= quietPeriod }) ?? true {
                    let content = UNMutableNotificationContent()
                    content.title = n.kind == .snow ? "Snow on the way" : "Rain on the way"
                    content.body = "\(n.kind.noun) expected to start around \(f.string(from: plan.start))\(placeName.map { " in \($0)" } ?? "")." + (backing.text.map { " " + $0 } ?? "")
                    content.sound = .default
                    content.threadIdentifier = "rain"
                    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: plan.fireAt.timeIntervalSince(now), repeats: false)
                    try? await center.add(UNNotificationRequest(identifier: "rain-ahead-soon", content: content, trigger: trigger))
                    planned = plan.fireAt
                }
                // Hour-by-hour spells start where Next 2 hours ends, so they can't contradict it.
                let windows = RainHeadsUp.upcomingWetWindows(
                    forecast.hourly, now: now, from: max(skipFirstHour || shownWet ? 3600 : 0, forecast.nowcastReach(at: now)),
                    within: 24, gap: max(quietPeriod, 2 * 3600), maxCount: 3
                )
                for (idx, win) in windows.enumerated() {
                    let fireAt = win.time.addingTimeInterval(-20 * 60)
                    guard fireAt > now.addingTimeInterval(60) else { continue }
                    if let lastRain, fireAt.timeIntervalSince(lastRain) < quietPeriod { continue }
                    if let previous = planned, fireAt.timeIntervalSince(previous) < quietPeriod { continue }
                    let content = UNMutableNotificationContent()
                    content.title = win.snow ? "Snow on the way" : "Rain on the way"
                    content.body = "\(win.snow ? "Snow" : "Rain") expected around \(f.string(from: win.time))\(placeName.map { " in \($0)" } ?? "")."
                    content.sound = .default
                    content.threadIdentifier = "rain"
                    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: fireAt.timeIntervalSince(now), repeats: false)
                    try? await center.add(
                        UNNotificationRequest(identifier: "rain-ahead-\(idx)", content: content, trigger: trigger))
                    planned = fireAt
                }
            }
        }

        if !morningOn, app?.morning == false {
            center.removePendingNotificationRequests(withIdentifiers: ["morning-briefing"])
        }
        if morningOn, let msg = MorningBriefing.next(forecast, now: now),
           defaults.string(forKey: lastMorningDayKey) != msg.dayKey {
            let wait = msg.fireAt.timeIntervalSince(now)
            if wait > 60 {
                center.removePendingNotificationRequests(withIdentifiers: ["morning-briefing"])
                let content = UNMutableNotificationContent()
                content.title = msg.title
                content.body = msg.body
                content.sound = .default
                content.threadIdentifier = "briefing"
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)
                try? await center.add(
                    UNNotificationRequest(identifier: "morning-briefing", content: content, trigger: trigger))
                defaults.set(msg.dayKey, forKey: lastMorningDayKey)
            }
        }
    }
}

struct WeatherTimelineProvider: AppIntentTimelineProvider {
    private let provider = OpenMeteoProvider(forecastDays: 6)
    private let alerts = WorldAlertProvider()

    func placeholder(in context: Context) -> WeatherEntry { .placeholder }

    func snapshot(for configuration: WeatherWidgetIntent, in context: Context) async -> WeatherEntry {
        if context.isPreview { return .placeholder }
        configuration.units.settings.save()
        let loaded = await load(notify: .off, hyperlocal: configuration.useHomeStations, precip: false, morning: false)
        return loaded.entries(unit: configuration.units.settings.temperature).first ?? .placeholder
    }

    func timeline(for configuration: WeatherWidgetIntent, in context: Context) async -> Timeline<WeatherEntry> {
        // Saved in the widget's own settings so everything it writes (the rain line, alert
        // notifications) uses the same units as the numbers it draws.
        configuration.units.settings.save()
        let loaded = await load(notify: configuration.alertNotifications,
                                hyperlocal: configuration.useHomeStations,
                                precip: configuration.precipHeadsUps,
                                morning: configuration.morningBriefing)
        let entries = loaded.entries(unit: configuration.units.settings.temperature)
        // iOS gives a widget roughly 40 to 70 refreshes a day and decides the actual times; asking
        // for 15 minutes gets the most it allows. After a failed fetch, ask again sooner.
        let next = loaded.fresh ? WidgetRefresh.interval : WidgetRefresh.retryInterval
        return Timeline(entries: entries, policy: .after(Date().addingTimeInterval(next)))
    }

    /// What one refresh fetched: the forecast (with the station reading and radar applied, exactly
    /// as the app does) and the extras around it.
    struct Loaded {
        var forecast: Forecast?
        /// False when the fetch failed and `forecast` is the last good one from an earlier refresh.
        var fresh: Bool
        var placeName: String?
        var alert: String?
        var error: String?

        /// One entry now, then one every 5 minutes for half an hour. Each keeps the same "now"
        /// (the latest reading, like the app until it fetches again) but moves the clock-driven
        /// parts on: the rain countdown, the hours starting with the current one, and today's
        /// high and low after midnight. So "Rain in 10 min" doesn't sit there after the rain starts,
        /// even when iOS waits a while before the next refresh.
        func entries(unit: TemperatureUnit, from start: Date = Date()) -> [WeatherEntry] {
            guard let forecast else {
                var e = WeatherEntry(date: start, current: nil, high: nil, low: nil, placeName: placeName, error: error)
                e.unit = unit
                return [e]
            }
            let shown = fresh ? forecast : forecast.rolledForward(to: start)
            return stride(from: 0, through: WidgetRefresh.entrySpan, by: WidgetRefresh.entryStep).map { offset in
                let date = start.addingTimeInterval(offset)
                let today = shown.displayDay(at: date)
                var e = WeatherEntry(date: date, current: shown.current, high: today?.high, low: today?.low,
                                     placeName: placeName, error: nil, nowcast: shown.nowcast(at: date)?.shortText,
                                     alert: alert,
                                     hours: shown.hoursStartingNow(from: date, count: 6),
                                     days: Array(shown.displayDaily(at: date).prefix(5)),
                                     timeZone: shown.timeZone)
                e.unit = unit
                e.updatedAt = shown.fetchedAt
                return e
            }
        }
    }

    private func load(notify: WidgetAlertNotifications, hyperlocal: Bool, precip: Bool, morning: Bool) async -> Loaded {
        ModelBlend.loadCachedState()
        // Widgets can't show a permission prompt; they use the last location iOS knows,
        // which works once the app has been granted location access (NSWidgetWantsLocation).
        let known = CLLocationManager().location.map {
            Coordinate(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude)
        }
        let coordinate = known ?? .fallback
        async let place = Deadline.run(5) { await PlaceNameResolver.name(for: coordinate) }
        // Extras get a hard deadline: if a station or alert service is slow, iOS would otherwise
        // give up on the whole refresh and keep showing an old widget.
        let observations = ObservationSource.provider(hyperlocal: hyperlocal)
        let alerts = self.alerts
        let previous = WidgetObservationMemory.last(near: coordinate)
        let likelyCold = previous.map { $0.temperature <= 6 } ?? (abs(coordinate.latitude) >= 35)
        async let observed = Deadline.run(8) { try? await observations.observation(near: coordinate) }?
            .smoothed(after: previous)
        async let active = Deadline.run(8) { try? await alerts.alerts(near: coordinate) }
        async let radarNow = Deadline.run(6) { try? await ECCCRadarProvider().now(at: coordinate) }
        async let noaaMos = Deadline.run(3) { await NoaaMosProvider().forecast(near: coordinate) }
        async let observedHigh = Deadline.run(6) { await ObservedHighProvider().correction(near: coordinate) }
        async let satellite = Deadline.run(6) { await SatelliteSkyProvider().latest(at: coordinate) }
        // Radar motion runs here too (RadarMotion.Grid keeps two frames in a few MB, well inside a
        // widget's ~30 MB), so outside Environment Canada's radar the widget's Next 2 hours and
        // "now" match the app's.
        let bundleTask = Task {
            await Deadline.run(6) { await RelayExtrasProvider().bundle(near: coordinate, cold: likelyCold) }
        }
        async let stormWatch = checkStormIfNeeded(enabled: known != nil && precip, at: coordinate)
        // Only for a real location: the Toronto fallback isn't where the person is.
        if known != nil, let found = await active {
            await WidgetAlertNotifier.notify(found, placeName: await place, setting: notify)
        }
        let alertTitle = await active?.first?.title
        do {
            // The app's last reading stands in when this refresh's own station fetch fails or runs
            // out of time, or is older than what the app just showed, so the widget's "now" matches.
            let ownObs = await observed
            if let ownObs { WidgetObservationMemory.remember(ownObs, near: coordinate) }
            let obs = NotificationShare.newer(ownObs, await NotificationShare.appReading(near: coordinate))
            // Same order as the app: the station reading re-weights the blend only when it's local.
            let base = try await provider.forecast(
                for: coordinate,
                anchor: { obs?.blendAnchor },
                regionalWeights: { await bundleTask.value?.weights }
            )
            let radar = await radarNow ?? nil
            let bundle = await bundleTask.value
            let forecast = base
                .applyingMosmixHourly(bundle?.mosmixHourly)
                .applyingNoaaMos(await noaaMos)
                .applyingGoogleHourly(bundle?.googleHourly)
                .applying(obs)
                .applyingRadar(radar)
                .applyingRadarNowcast(bundle?.nowcast, radarNow: radar)
                .calibratingEnsemblePop().agreeingNowWithNowcast()
                .applyingSatelliteSky(await satellite)
                .applyingReports(bundle?.reports ?? [])
                .applyingObservedHigh(await observedHigh)
            WidgetForecastMemory.remember(forecast)
            if known != nil { NotificationShare.publishShownWet(forecast) }
            if known != nil {
                await WidgetAlertNotifier.notifyHeadsUps(
                    forecast: forecast, placeName: await place,
                    precip: precip, morning: morning, storm: await stormWatch
                )
            }
            return Loaded(forecast: forecast, fresh: true, placeName: await place, alert: alertTitle)
        } catch {
            // A failed fetch (no signal, a busy server) keeps showing the last good forecast for this
            // spot rather than "Weather unavailable", and asks iOS to try again soon.
            if let last = WidgetForecastMemory.last(near: coordinate) {
                return Loaded(forecast: last, fresh: false, placeName: await place, alert: alertTitle)
            }
            return Loaded(forecast: nil, fresh: false, placeName: await place, alert: alertTitle,
                          error: error.localizedDescription)
        }
    }

    private func checkStormIfNeeded(enabled: Bool, at coordinate: Coordinate) async -> StormHeadsUp? {
        guard enabled else { return nil }
        return await Deadline.run(4) { await StormWatchProvider().check(at: coordinate) } ?? nil
    }
}

/// How often the widget asks to refresh, and how far ahead each refresh lays out entries.
enum WidgetRefresh {
    static let interval: TimeInterval = 15 * 60
    static let retryInterval: TimeInterval = 5 * 60
    static let entryStep: TimeInterval = 5 * 60
    static let entrySpan: TimeInterval = 30 * 60
}

/// The widget's last good forecast, shown when a refresh can't reach the servers. Only used for
/// the same spot (within about 3 km) and for 3 hours; older than that it says it's unavailable.
enum WidgetForecastMemory {
    private static let legacyKey = "widgetLastForecast"
    static let maxAge: TimeInterval = 3 * 3600

    private static var cacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("widget-last-forecast.json")
    }

    static func remember(_ f: Forecast) {
        UserDefaults.standard.removeObject(forKey: legacyKey)
        guard let url = cacheURL, let data = try? JSONEncoder().encode(f) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func last(near c: Coordinate, now: Date = Date()) -> Forecast? {
        let data = cacheURL.flatMap { try? Data(contentsOf: $0) }
            ?? UserDefaults.standard.data(forKey: legacyKey)
        guard let data,
              let f = try? JSONDecoder().decode(Forecast.self, from: data),
              now.timeIntervalSince(f.fetchedAt) < maxAge,
              EnvironmentCanadaProvider.distanceKm(f.location, c) < 3 else { return nil }
        return f
    }
}

/// Reads the widget size from the environment and draws the shared widget view.
struct KhanWeatherWidgetRoot: View {
    @Environment(\.widgetFamily) private var family
    let entry: WeatherEntry

    var body: some View {
        KhanWeatherWidgetView(entry: entry, family: family)
    }
}

/// The widget extension's contents: the Home and Lock Screen widget, and the rain countdown
/// Live Activity (with its Apple Watch layout on iOS 18 and later).
@main
struct KhanWeatherWidgets: WidgetBundle {
    var body: some Widget {
        KhanWeatherWidget()
        RainCountdownLiveActivity()
    }
}

struct KhanWeatherWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "KhanWeatherCurrent", intent: WeatherWidgetIntent.self,
                               provider: WeatherTimelineProvider()) { entry in
            KhanWeatherWidgetRoot(entry: entry)
                .containerBackground(for: .widget) { WidgetSky(entry: entry) }
        }
        .configurationDisplayName("Current weather")
        .description("Temperature, feels-like and conditions where you are. Home Screen sizes add the next few hours, the week ahead and alerts.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryInline, .accessoryCircular, .accessoryRectangular])
    }
}

/// The widget's last station reading for a spot, so it smooths home-station wobble the same way
/// the app does (`Observation.smoothed(after:)`).
enum WidgetObservationMemory {
    private static let key = "widgetLastObservation"

    private static func spot(_ c: Coordinate) -> String {
        String(format: "%.2f,%.2f", c.latitude, c.longitude)
    }

    static func last(near c: Coordinate) -> Observation? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode([String: Observation].self, from: data) else { return nil }
        return saved[spot(c)]
    }

    static func remember(_ o: Observation, near c: Coordinate) {
        guard let data = try? JSONEncoder().encode([spot(c): o]) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

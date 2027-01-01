import BackgroundTasks
import CoreLocation
import Foundation
import UserNotifications
import WidgetKit
import WeatherCore

/// Severe weather notifications without a server: iOS wakes the app now and then, the app asks
/// the official alert services about the current location and saved places, and posts a local
/// notification for anything new.
enum AlertNotifier {
    static let taskID = "com.skhan85.KhanWeather.alerts"
    static let enabledKey = "alertNotifications"
    static let advisoriesKey = "alertNotificationsAdvisories"
    static let rainKey = "rainNotifications"
    static let frostKey = "frostNotifications"
    static let winterKey = "winterNotifications"
    static let stormKey = "stormNotifications"
    static let morningBriefingKey = "morningBriefingNotifications"
    static let frequencyKey = "notificationFrequency"
    static let thresholdGustKey = "thresholdGustKmh"
    static let thresholdDewPointKey = "thresholdDewPointC"
    static let thresholdAqhiKey = "thresholdAqhi"
    static let quietHoursKey = "quietHoursEnabled"
    static let quietHoursAllowSevereKey = "quietHoursAllowSevere"
    private static let lastStormKey = "lastStormNotification"
    private static let lastFrostDayKey = "lastFrostNotificationDay"
    private static let lastSnowTonightDayKey = "lastSnowTonightDay"
    private static let lastIceEndKey = "lastIceNotificationEnd"
    private static let lastRefreezeKey = "lastRefreezeNotification"
    private static let lastMorningDayKey = "lastMorningBriefingDay"
    private static let lastRainKey = "lastRainNotification"
    private static let lastLocationKey = "lastCurrentLocation"
    private static let notifiedKey = "notifiedAlertIDs"
    private static let commuteAlertEpochsKey = "commuteAlertEpochs"
    private static let commuteCooldown: TimeInterval = 3 * 3600
    static let lastBackgroundCheckKey = "lastBackgroundCheck"
    static let lastBackgroundReasonKey = "lastBackgroundReason"

    enum Frequency: String, CaseIterable {
        case frequent, standard

        var label: String {
            self == .frequent ? "Frequent (1 h cooldown)" : "Standard (3 h cooldown)"
        }

        var cooldown: TimeInterval {
            self == .frequent ? 3600 : RainHeadsUp.quietPeriod
        }
    }

    private static var defaults: UserDefaults { .standard }
    static var isEnabled: Bool { defaults.bool(forKey: enabledKey) }
    static var rainEnabled: Bool { defaults.bool(forKey: rainKey) }
    static var frostEnabled: Bool { defaults.bool(forKey: frostKey) }
    /// Freezing rain and snow tonight: on until it's switched off.
    static var winterEnabled: Bool { defaults.object(forKey: winterKey) as? Bool ?? true }
    /// Until it's switched either way, storm heads-ups follow the alert or rain switch.
    static var stormEnabled: Bool { defaults.object(forKey: stormKey) as? Bool ?? (isEnabled || rainEnabled) }
    static var morningBriefingEnabled: Bool { defaults.object(forKey: morningBriefingKey) as? Bool ?? true }
    static var quietHoursEnabled: Bool { defaults.bool(forKey: quietHoursKey) }
    static var quietHoursAllowSevere: Bool { defaults.object(forKey: quietHoursAllowSevereKey) as? Bool ?? true }
    static func isQuietNow(_ now: Date = Date(), timeZone: TimeZone = .current) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return QuietHours.isQuiet(hour: cal.component(.hour, from: now), enabled: quietHoursEnabled)
    }
    static var frequency: Frequency {
        Frequency(rawValue: defaults.string(forKey: frequencyKey) ?? "") ?? .frequent
    }
    static var rainQuietPeriod: TimeInterval { frequency.cooldown }
    static var thresholdRules: ThresholdAlerts.Rules {
        let gust = defaults.double(forKey: thresholdGustKey)
        let dew = defaults.double(forKey: thresholdDewPointKey)
        let aqhi = defaults.double(forKey: thresholdAqhiKey)
        return ThresholdAlerts.Rules(
            gustKmh: gust > 0 ? gust : nil,
            dewPointC: dew > 0 ? dew : nil,
            aqhi: aqhi > 0 ? aqhi : nil
        )
    }

    // MARK: Scheduling

    /// Leaves the rain, storm and morning-briefing switches where the widget reads them, so its
    /// heads-ups follow them (see NotificationShare).
    static func publishSwitches() {
        NotificationShare.publish(.init(rain: rainEnabled, storm: stormEnabled, morning: morningBriefingEnabled,
                                        cooldown: rainQuietPeriod))
    }

    private static var hasPinnedRoutes: Bool {
        guard let data = defaults.data(forKey: TravelWeatherView.savedRoutesKey),
              let routes = try? JSONDecoder().decode([SavedTravelRoute].self, from: data) else { return false }
        return routes.contains { $0.pinned }
    }

    /// Asks iOS for the next background check. iOS decides the actual time.
    static func schedule() {
        publishSwitches()
        guard isEnabled || rainEnabled || frostEnabled || stormEnabled || winterEnabled || hasPinnedRoutes else { return }
        let request = BGAppRefreshTaskRequest(identifier: taskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    /// When iOS last let the app check in the background, for the status rows in Settings.
    static var lastBackgroundCheck: Date? { defaults.object(forKey: lastBackgroundCheckKey) as? Date }
    static var lastBackgroundReason: String? { defaults.string(forKey: lastBackgroundReasonKey) }
    static var anyEnabled: Bool { isEnabled || rainEnabled || frostEnabled || stormEnabled || morningBriefingEnabled || winterEnabled }

    /// The app was installed again (sideloading does this often) and iOS forgot the permission,
    /// but the switches are still on: ask again so they mean something.
    static func ensurePermission() async {
        guard anyEnabled else { return }
        // CI screenshots: the permission prompt would cover the Now card.
        if UserDefaults.standard.bool(forKey: "skipNotificationPrompt") { schedule(); return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if settings.authorizationStatus == .notDetermined { _ = await requestPermission() }
        schedule()
    }

    /// What happened to the test notification, for the line under the button.
    enum TestResult: Equatable {
        case delivered, notDelivered, failed(String)
    }

    static let testDelay: TimeInterval = 5

    /// A notification in a few seconds (time to lock the phone and watch for it), then whether iOS
    /// actually delivered it. Delivered but not seen means a Focus or the notification style hid it.
    static func sendTest() async -> TestResult {
        _ = await requestPermission()
        let center = UNUserNotificationCenter.current()
        let id = "test-\(Int(Date().timeIntervalSince1970))"
        let content = UNMutableNotificationContent()
        content.title = "Khan Weather test"
        content.body = "Notifications from Khan Weather reach this phone."
        content.sound = .default
        let request = UNNotificationRequest(identifier: id, content: content,
                                            trigger: UNTimeIntervalNotificationTrigger(timeInterval: testDelay, repeats: false))
        do {
            try await center.add(request)
        } catch {
            return .failed(error.localizedDescription)
        }
        try? await Task.sleep(nanoseconds: UInt64((testDelay + 2) * 1_000_000_000))
        let delivered = await center.deliveredNotifications().contains { $0.request.identifier == id }
        return delivered ? .delivered : .notDelivered
    }

    // MARK: Places

    /// The app remembers where "current location" last was, since a background check
    /// can't wait for a fresh GPS fix.
    static func rememberCurrentLocation(_ c: Coordinate) {
        defaults.set([c.latitude, c.longitude], forKey: lastLocationKey)
    }

    private static var lastLocation: Coordinate? {
        guard let a = defaults.array(forKey: lastLocationKey) as? [Double], a.count == 2 else { return nil }
        return Coordinate(latitude: a[0], longitude: a[1])
    }

    private static func places() -> [(name: String, coordinate: Coordinate)] {
        var list: [(String, Coordinate)] = []
        if let here = lastLocation { list.append(("your location", here)) }
        if let data = defaults.data(forKey: "savedPlaces"),
           let saved = try? JSONDecoder().decode([SavedPlace].self, from: data) {
            list += saved.map { ($0.name, $0.coordinate) }
        }
        return list
    }

    // MARK: Checking

    /// Alerts already notified or already seen in the app, with when to forget them.
    private static var notified: [String: Double] {
        get { defaults.dictionary(forKey: notifiedKey) as? [String: Double] ?? [:] }
        set { defaults.set(newValue, forKey: notifiedKey) }
    }

    /// Alerts shown on screen don't need a notification later.
    static func markSeen(_ alerts: [WeatherAlert]) {
        var seen = notified
        for a in alerts { seen[a.id] = forgetTime(a) }
        notified = seen
    }

    private static func forgetTime(_ a: WeatherAlert) -> Double {
        (a.expiresAt ?? a.eventEndsAt ?? Date().addingTimeInterval(2 * 86400)).timeIntervalSince1970 + 86400
    }

    static func shouldNotify(_ a: WeatherAlert, includeAdvisories: Bool) -> Bool {
        switch a.kind {
        case .warning, .watch: return true
        case .advisory, .statement, .other: return includeAdvisories
        }
    }

    /// Everything a background wake should do.
    static func checkAll(reason: String = "background refresh") async {
        defaults.set(Date(), forKey: lastBackgroundCheckKey)
        defaults.set(reason, forKey: lastBackgroundReasonKey)
        async let alerts: Void = check()
        async let rain: Void = checkForecast()
        async let storm: Void = checkStorm()
        async let commute: Void = checkPinnedRoutes()
        _ = await (alerts, rain, storm, commute)
        // iOS woke the app (background refresh, or the phone moved): a good moment to let the
        // widgets refresh too, especially after a move, since they follow the phone's location.
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func checkPinnedRoutes() async {
        guard let data = defaults.data(forKey: TravelWeatherView.savedRoutesKey),
              let routes = try? JSONDecoder().decode([SavedTravelRoute].self, from: data) else { return }
        let pinned = routes.filter(\.pinned)
        guard !pinned.isEmpty else { return }
        let client = TravelWeatherClient()
        for route in pinned {
            guard let report = await Deadline.run(10, {
                try? await client.fetch(
                    originLat: route.originLat,
                    originLon: route.originLon,
                    destLat: route.destLat,
                    destLon: route.destLon,
                    compare: false
                )
            }) else { continue }
            notifyIfCommuteHazard(routeId: route.id, origin: route.originName, dest: route.destName, report: report)
        }
    }

    static func notifyIfCommuteHazard(routeId: String, origin: String, dest: String, report: TravelWeatherReport) {
        let hazard = TravelFormatting.hazardRank(report.summary.worst_hazard_level) >= 2
        let delay = report.summary.traffic_delay_s >= 600
        guard hazard || delay else { return }
        let now = Date().timeIntervalSince1970
        var epochs = defaults.dictionary(forKey: commuteAlertEpochsKey) as? [String: Double] ?? [:]
        epochs = epochs.filter { now - $0.value < commuteCooldown }
        if epochs[routeId] != nil { return }
        epochs[routeId] = now
        defaults.set(epochs, forKey: commuteAlertEpochsKey)
        let content = UNMutableNotificationContent()
        content.title = "Travel Alert: \(origin) → \(dest)"
        content.body = "\(TravelFormatting.durationText(report.summary.duration_s)) · \(report.summary.headline)"
        content.sound = .default
        let req = UNNotificationRequest(identifier: "commute-alert-\(routeId)-\(Int(now))", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    static func check(provider: AlertProvider = WorldAlertProvider()) async {
        guard isEnabled else { return }
        let includeAdvisories = defaults.bool(forKey: advisoriesKey)
        var seen = notified.filter { $0.value > Date().timeIntervalSince1970 }
        for place in places() {
            guard let alerts = try? await provider.alerts(near: place.coordinate) else { continue }
            for a in alerts where seen[a.id] == nil && shouldNotify(a, includeAdvisories: includeAdvisories) {
                seen[a.id] = forgetTime(a)
                await post(a, place: place.name)
            }
        }
        notified = seen
    }

    private static func post(_ a: WeatherAlert, place: String) async {
        if isQuietNow(), !quietHoursAllowSevere { return }
        let content = UNMutableNotificationContent()
        content.title = "\(a.title) for \(place)"
        content.body = a.notificationBody
        content.sound = .default
        content.threadIdentifier = place
        let center = UNUserNotificationCenter.current()
        // The widget may have posted this one already (it checks alerts too, with the same id).
        if await center.deliveredNotifications().contains(where: { $0.request.identifier == a.id }) { return }
        try? await center.add(UNNotificationRequest(identifier: a.id, content: content, trigger: nil))
    }

    // MARK: Rain, snow, frost and morning heads-ups

    private static let scheduledRainKey = "scheduledRainNotifications"
    private static let scheduledFrostKey = "scheduledFrostNotification"
    private static let scheduledMorningKey = "scheduledMorningNotification"
    private static let scheduledIceKey = "scheduledIceNotification"
    private static let scheduledSnowTonightKey = "scheduledSnowTonightNotification"
    private static let rainAheadIDs = ["rain-ahead", "rain-ahead-soon", "rain-ahead-0", "rain-ahead-1", "rain-ahead-2"]
    private static let frostAheadID = "frost-ahead"
    private static let morningID = "morning-briefing"
    private static let winterAheadIDs = ["ice-ahead", "snow-tonight-ahead"]

    /// One forecast fetch (with hyperlocal radar + nowcast) for rain, frost and morning briefing
    /// at the last known location. Schedules multiple future wet windows up to 24 hours ahead.
    static func checkForecast(provider: OpenMeteoProvider = OpenMeteoProvider(), foreground: Bool = false) async {
        ModelBlend.loadCachedState()
        let center = UNUserNotificationCenter.current()
        guard rainEnabled || frostEnabled || morningBriefingEnabled || winterEnabled, let here = lastLocation else {
            if !rainEnabled { center.removePendingNotificationRequests(withIdentifiers: rainAheadIDs) }
            if !frostEnabled { center.removePendingNotificationRequests(withIdentifiers: [frostAheadID]) }
            if !morningBriefingEnabled { center.removePendingNotificationRequests(withIdentifiers: [morningID]) }
            if !winterEnabled { center.removePendingNotificationRequests(withIdentifiers: winterAheadIDs) }
            return
        }
        let likelyCold = abs(here.latitude) >= 35
        let bundleTask = Task {
            await Deadline.run(6) { await RelayExtrasProvider().bundle(near: here, cold: likelyCold) }
        }
        async let radarNow = Deadline.run(5) { try? await ECCCRadarProvider().now(at: here) }
        async let noaaMos = Deadline.run(3) { await NoaaMosProvider().forecast(near: here) }
        // The same station reading as the screen: its nearby rain and drizzle reports decide whether
        // it's already drizzling. Without it, 6 Dec at 9:55 pm in Milton, this check sent "Rain
        // starting in about 50 min" while the card said "Drizzle".
        let observations = ObservationSource.provider(hyperlocal: ObservationSource.usesHyperlocal())
        async let observed = Deadline.run(8) { try? await observations.observation(near: here) }
        let obs = await observed ?? nil
        guard let base = try? await provider.forecast(
            for: here,
            anchor: { obs?.blendAnchor },
            regionalWeights: { await bundleTask.value?.weights }
        ) else {
            if !rainEnabled { center.removePendingNotificationRequests(withIdentifiers: rainAheadIDs) }
            if !frostEnabled { center.removePendingNotificationRequests(withIdentifiers: [frostAheadID]) }
            if !morningBriefingEnabled { center.removePendingNotificationRequests(withIdentifiers: [morningID]) }
            if !winterEnabled { center.removePendingNotificationRequests(withIdentifiers: winterAheadIDs) }
            return
        }
        let radar = await radarNow ?? nil
        let bundle = await bundleTask.value
        let forecast = base
            .applyingMosmixHourly(bundle?.mosmixHourly)
            .applyingNoaaMos(await noaaMos)
            .applyingGoogleHourly(bundle?.googleHourly)
            .applying(obs)
            .applyingRadar(radar)
            .applyingRadarNowcast(bundle?.nowcast, radarNow: radar)
            .calibratingEnsemblePop()
            .agreeingNowWithNowcast()
            .applyingReports(bundle?.reports ?? [])
        // Note a wet Now card here even while the app is closed, for today's row (`FellToday`).
        WeatherViewModel.saveBackgroundForecast(FellTodayStore.remember(forecast))
        await planHeadsUps(using: forecast, foreground: foreground)
    }

    /// Plans rain, frost and morning briefing notifications from an already-fetched forecast.
    static func planHeadsUps(using forecast: Forecast, foreground: Bool = false, now: Date = Date()) async {
        let center = UNUserNotificationCenter.current()
        settleScheduled(now: now)
        // The lock-screen rain countdown follows the same nowcast. Only the open app may start one.
        await RainLiveActivity.update(with: forecast, canStart: foreground, now: now)
        if rainEnabled { await checkRain(forecast, foreground: foreground, now: now) }
        else { center.removePendingNotificationRequests(withIdentifiers: rainAheadIDs) }
        if frostEnabled { await checkFrost(forecast, now: now) }
        else { center.removePendingNotificationRequests(withIdentifiers: [frostAheadID]) }
        if morningBriefingEnabled { await checkMorningBriefing(forecast, now: now) }
        else { center.removePendingNotificationRequests(withIdentifiers: [morningID]) }
        if winterEnabled {
            await checkIce(forecast, now: now)
            await checkRefreeze(forecast, now: now)
            await checkSnowTonight(forecast, now: now)
        } else { center.removePendingNotificationRequests(withIdentifiers: winterAheadIDs) }
        await checkThresholds(forecast, now: now)
    }

    private static func checkThresholds(_ forecast: Forecast, airQuality: AirQuality? = nil, now: Date = Date()) async {
        let rules = thresholdRules
        guard rules.gustKmh != nil || rules.dewPointC != nil || rules.aqhi != nil else { return }
        let hits = ThresholdAlerts.evaluate(
            forecast: forecast,
            airQuality: airQuality,
            rules: rules,
            now: now,
            hourText: { TimeText.hour($0, forecast.timeZone) }
        )
        guard !isQuietNow(now, timeZone: forecast.timeZone) else { return }
        let center = UNUserNotificationCenter.current()
        for hit in hits {
            let key = "lastThreshold_\(hit.kind)"
            if let last = defaults.object(forKey: key) as? Date, now.timeIntervalSince(last) < rainQuietPeriod {
                continue
            }
            defaults.set(now, forKey: key)
            let content = UNMutableNotificationContent()
            content.title = hit.title
            content.body = hit.body
            content.sound = .default
            let req = UNNotificationRequest(identifier: "threshold-\(hit.kind)", content: content, trigger: nil)
            try? await center.add(req)
        }
    }

    /// A scheduled heads-up whose time has passed has been shown: count it as sent. Pending ones
    /// still in the future are replaced cleanly with the newer forecast below.
    private static func settleScheduled(now: Date = Date()) {
        if let dates = defaults.array(forKey: scheduledRainKey) as? [Date] {
            if let latestFired = dates.filter({ $0 <= now }).max() {
                defaults.set(latestFired, forKey: lastRainKey)
            }
            defaults.removeObject(forKey: scheduledRainKey)
        }
        if let a = defaults.array(forKey: scheduledFrostKey), a.count == 2,
           let at = a[0] as? Date, let day = a[1] as? String {
            if at <= now { defaults.set(day, forKey: lastFrostDayKey) }
            defaults.removeObject(forKey: scheduledFrostKey)
        }
        if let a = defaults.array(forKey: scheduledMorningKey), a.count == 2,
           let at = a[0] as? Date, let day = a[1] as? String {
            if at <= now { defaults.set(day, forKey: lastMorningDayKey) }
            defaults.removeObject(forKey: scheduledMorningKey)
        }
        if let a = defaults.array(forKey: scheduledIceKey), a.count == 2,
           let at = a[0] as? Date, let end = a[1] as? Date {
            if at <= now { defaults.set(end, forKey: lastIceEndKey) }
            defaults.removeObject(forKey: scheduledIceKey)
        }
        if let a = defaults.array(forKey: scheduledSnowTonightKey), a.count == 2,
           let at = a[0] as? Date, let day = a[1] as? String {
            if at <= now { defaults.set(day, forKey: lastSnowTonightDayKey) }
            defaults.removeObject(forKey: scheduledSnowTonightKey)
        }
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: rainAheadIDs + [frostAheadID, morningID] + winterAheadIDs
        )
    }

    private static func checkRain(_ forecast: Forecast, foreground: Bool, now: Date = Date()) async {
        // The widget posts these too: the latest from either counts for the cooldown.
        let last = [defaults.object(forKey: lastRainKey) as? Date,
                    await NotificationShare.lastPosted(threads: ["rain", "storm"])].compactMap { $0 }.max()
        let nowcast = forecast.nowcast(at: now)
        var skipFirstHour = false
        // What's on screen now is wet: the screen (or the widget) says so, so a "starting" heads-up
        // would contradict it.
        if foreground { NotificationShare.publishShownWet(forecast, now: now) }
        let screenWet = await NotificationShare.shownWet(near: forecast.location, now: now)
        let shownWet = forecast.current.condition.isWetOrStorm || screenWet

        // Starting within the hour: fire right away in background (respecting cooldown), when the
        // models and radar back it (`rainStartBacking`).
        if let soon = RainHeadsUp.shouldNotify(nowcast, lastNotified: last, quietPeriod: rainQuietPeriod, now: now,
                                               shownWet: shownWet),
           let backing = forecast.rainStartBacking(soon, now: now) {
            skipFirstHour = true
            if !foreground {
                defaults.set(now, forKey: lastRainKey)
                let content = UNMutableNotificationContent()
                content.title = soon.kind == .snow ? "Snow on the way" : "Rain on the way"
                content.body = RainHeadsUp.body(soon, at: now, timeZone: forecast.timeZone, why: backing.text)
                content.sound = .default
                content.threadIdentifier = "rain"
                try? await UNUserNotificationCenter.current().add(
                    UNNotificationRequest(identifier: "rain-\(Int(now.timeIntervalSince1970))", content: content, trigger: nil))
            }
        }

        let f = DateFormatter()
        f.timeZone = forecast.timeZone
        f.timeStyle = .short
        f.dateStyle = .none
        var scheduledDates: [Date] = []

        // Rain due later in Next 2 hours (past the hour), backed the same way: planned 20 minutes
        // before it starts, at the nowcast's own time, in case iOS doesn't wake the app then.
        if !skipFirstHour, !shownWet, let n = nowcast, let plan = RainHeadsUp.plannedSoon(n, now: now),
           plan.fireAt > now.addingTimeInterval(60), let backing = forecast.rainStartBacking(n, now: now),
           last.map({ plan.fireAt.timeIntervalSince($0) >= rainQuietPeriod }) ?? true {
            let content = UNMutableNotificationContent()
            content.title = n.kind == .snow ? "Snow on the way" : "Rain on the way"
            content.body = "\(n.kind.noun) expected to start around \(f.string(from: plan.start))." + (backing.text.map { " " + $0 } ?? "")
            content.sound = .default
            content.threadIdentifier = "rain"
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: plan.fireAt.timeIntervalSince(now), repeats: false)
            try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "rain-ahead-soon", content: content, trigger: trigger))
            scheduledDates.append(plan.fireAt)
        }

        // Also schedule up to 3 distinct upcoming wet spells over the next 24 hours so heads-ups
        // still fire reliably even if iOS delays background refresh. They start where Next 2 hours
        // ends: within it, the 15-minute nowcast decides, so a planned heads-up can't contradict
        // "Dry for at least the next 2 hours" on screen.
        let windows = RainHeadsUp.upcomingWetWindows(
            forecast.hourly,
            now: now,
            from: max(skipFirstHour || shownWet ? 3600 : 0, forecast.nowcastReach(at: now)),
            within: 24,
            gap: max(rainQuietPeriod, 2 * 3600),
            maxCount: 3
        )
        for (idx, win) in windows.enumerated() {
            let fireAt = win.time.addingTimeInterval(-20 * 60)
            guard fireAt > now.addingTimeInterval(60) else { continue }
            if let last, fireAt.timeIntervalSince(last) < rainQuietPeriod { continue }
            if let previous = scheduledDates.last, fireAt.timeIntervalSince(previous) < rainQuietPeriod { continue }
            let content = UNMutableNotificationContent()
            content.title = win.snow ? "Snow on the way" : "Rain on the way"
            content.body = "\(win.snow ? "Snow" : "Rain") expected to start around \(f.string(from: win.time)). Open the app for the latest."
            content.sound = .default
            content.threadIdentifier = "rain"
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: fireAt.timeIntervalSince(now), repeats: false)
            try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "rain-ahead-\(idx)", content: content, trigger: trigger))
            scheduledDates.append(fireAt)
        }
        if !scheduledDates.isEmpty {
            defaults.set(scheduledDates, forKey: scheduledRainKey)
        }
    }

    private static func checkMorningBriefing(_ forecast: Forecast, now: Date = Date()) async {
        guard let msg = MorningBriefing.next(forecast, now: now),
              defaults.string(forKey: lastMorningDayKey) != msg.dayKey else { return }
        let wait = msg.fireAt.timeIntervalSince(now)
        guard wait > 60 else { return }
        let content = UNMutableNotificationContent()
        content.title = msg.title
        content.body = msg.body
        content.sound = .default
        content.threadIdentifier = "briefing"
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: morningID, content: content, trigger: trigger))
        defaults.set([msg.fireAt, msg.dayKey], forKey: scheduledMorningKey)
    }

    /// "Frost likely tonight", once a day, delivered in the afternoon or evening, when most models agree.
    /// Found in the morning, it's scheduled for 2 PM.
    private static func checkFrost(_ forecast: Forecast, now: Date = Date()) async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = forecast.timeZone
        let hour = calendar.component(.hour, from: now)
        let today = AccuracyLog.dayString(now, timeZone: forecast.timeZone)
        guard hour <= 22, defaults.string(forKey: lastFrostDayKey) != today,
              let frost = ModelAgreement.frost(forecast, now: now) else { return }
        let content = UNMutableNotificationContent()
        content.title = "Frost likely tonight"
        content.body = "\(frost.agreeing) of \(frost.total) forecast models drop to \(WeatherFormat.temperature(0)) or below by about \(TimeText.hour(frost.time, forecast.timeZone)). Cover plants and watch for icy spots."
        content.sound = .default
        content.threadIdentifier = "frost"
        if hour >= 14 {
            defaults.set(today, forKey: lastFrostDayKey)
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "frost-\(today)", content: content, trigger: nil))
        } else if let at = calendar.date(bySettingHour: 14, minute: 0, second: 0, of: now), at > now {
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: at.timeIntervalSince(now), repeats: false)
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: frostAheadID, content: content, trigger: trigger))
            defaults.set([at, today], forKey: scheduledFrostKey)
        }
    }

    // MARK: Freezing rain and snow tonight

    /// "Freezing rain likely": once per spell, as soon as it's found in the next 18 hours; found
    /// overnight for later in the morning, it waits until 7 AM.
    private static func checkIce(_ forecast: Forecast, now: Date = Date()) async {
        guard let ice = WinterHeadsUp.ice(forecast, now: now) else { return }
        // One heads-up per spell: a spell starting within 6 hours of the last one's end is the same one.
        if let lastEnd = defaults.object(forKey: lastIceEndKey) as? Date,
           ice.start <= lastEnd.addingTimeInterval(6 * 3600) { return }
        let tz = forecast.timeZone
        let content = UNMutableNotificationContent()
        content.title = WinterHeadsUp.iceTitle(ice)
        content.body = WinterHeadsUp.iceBody(start: TimeText.hour(ice.start, tz), end: TimeText.hour(ice.end, tz),
                                             coldest: WeatherFormat.temperature(ice.coldest),
                                             startsNow: ice.start <= now)
        content.sound = .default
        content.threadIdentifier = "winter"
        if let at = ice.fireAt {
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: at.timeIntervalSince(now), repeats: false)
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "ice-ahead", content: content, trigger: trigger))
            defaults.set([at, ice.end], forKey: scheduledIceKey)
        } else {
            defaults.set(ice.end, forKey: lastIceEndKey)
            try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "ice-\(Int(ice.start.timeIntervalSince1970))", content: content, trigger: nil))
        }
    }

    /// "Icy roads possible": rain, then a freeze within 8 hours. Once per freeze: a freeze within
    /// 12 hours of the last one notified is the same one.
    private static func checkRefreeze(_ forecast: Forecast, now: Date = Date()) async {
        guard let r = WinterHeadsUp.refreeze(forecast, now: now) else { return }
        if let last = defaults.object(forKey: lastRefreezeKey) as? Date,
           abs(r.freezeAt.timeIntervalSince(last)) < 12 * 3600 { return }
        defaults.set(r.freezeAt, forKey: lastRefreezeKey)
        let tz = forecast.timeZone
        let content = UNMutableNotificationContent()
        content.title = WinterHeadsUp.refreezeTitle
        content.body = WinterHeadsUp.refreezeBody(wetUntil: TimeText.hour(r.wetUntil, tz), freezeAt: TimeText.hour(r.freezeAt, tz),
                                                  coldest: WeatherFormat.temperature(r.coldest), rainOver: r.wetUntil <= now)
        content.sound = .default
        content.threadIdentifier = "winter"
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "refreeze-\(Int(r.freezeAt.timeIntervalSince1970))", content: content, trigger: nil))
    }

    /// "About 6 cm of snow tonight", once a night: at 6 PM, or when found later in the evening.
    private static func checkSnowTonight(_ forecast: Forecast, now: Date = Date()) async {
        guard let snow = WinterHeadsUp.snowTonight(forecast, now: now),
              defaults.string(forKey: lastSnowTonightDayKey) != snow.dayKey else { return }
        let tz = forecast.timeZone
        let content = UNMutableNotificationContent()
        content.title = WinterHeadsUp.snowTitle(snow)
        content.body = WinterHeadsUp.snowBody(start: TimeText.hour(snow.start, tz), end: TimeText.hour(snow.end, tz))
        content.sound = .default
        content.threadIdentifier = "winter"
        if let at = snow.fireAt {
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: at.timeIntervalSince(now), repeats: false)
            try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "snow-tonight-ahead", content: content, trigger: trigger))
            defaults.set([at, snow.dayKey], forKey: scheduledSnowTonightKey)
        } else {
            defaults.set(snow.dayKey, forKey: lastSnowTonightDayKey)
            try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "snow-tonight-\(snow.dayKey)", content: content, trigger: nil))
        }
    }

    // MARK: Storm heading your way

    /// A thunderstorm, downpour or snow squall on radar upwind of the last known location and
    /// due within the hour or so (or thunder forecast right here where there's no radar). Once per
    /// few hours, and it also counts as the rain heads-up so the two don't both fire.
    static func checkStorm(provider: StormWatchProvider = StormWatchProvider(), now: Date = Date()) async {
        guard stormEnabled, let here = lastLocation else { return }
        let last = [defaults.object(forKey: lastStormKey) as? Date,
                    await NotificationShare.lastPosted(threads: ["storm"])].compactMap { $0 }.max()
        guard let storm = StormWatch.shouldNotify(await provider.check(at: here, now: now),
                                                  lastNotified: last, quietPeriod: rainQuietPeriod, now: now) else { return }
        defaults.set(now, forKey: lastStormKey)
        defaults.set(now, forKey: lastRainKey)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["rain-ahead", "rain-ahead-soon", "rain-ahead-0"])
        let content = UNMutableNotificationContent()
        content.title = storm.title
        content.body = storm.body(at: now, timeZone: .current,
                                  distance: { WeatherFormat.distance($0) ?? "\(Int($0)) km" },
                                  speed: { WeatherFormat.wind($0) })
        content.sound = .default
        content.threadIdentifier = "storm"
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "storm-\(Int(now.timeIntervalSince1970))", content: content, trigger: nil))
    }

    /// Kept for source compatibility; glancing at the app no longer locks out upcoming rain reminders.
    static func markRainSeen(_ nowcast: Nowcast?) {}
}

/// Without a delegate iOS hides notifications while the app is open, which made the test
/// notification look broken.
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationPresenter()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

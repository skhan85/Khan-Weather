import Foundation
import WeatherCore
#if canImport(WidgetKit) && !os(tvOS)
import WidgetKit
#endif

/// Loads the forecast for the user's location. Used by the iPhone/iPad app.
@MainActor
final class WeatherViewModel: ObservableObject {
    enum State {
        case loading
        case loaded(Forecast)
        case failed(String)
    }

    @Published private(set) var state: State = .loading
    /// True when location was unavailable and the fallback city is shown.
    @Published private(set) var usingFallbackLocation = false
    /// True while a refresh is running, so an old forecast on screen says "Updating" rather than
    /// "Couldn't refresh".
    @Published private(set) var isRefreshing = false
    /// Town or city name for the forecast location, e.g. "Mississauga".
    @Published private(set) var placeName: String?

    /// Active alerts covering the forecast spot, most serious first.
    @Published private(set) var alerts: [WeatherAlert] = []
    /// Air quality and pollen at the forecast spot; nil if the service didn't answer.
    @Published private(set) var airQuality: AirQuality?
    /// 1991–2020 normal highs and lows near the forecast spot, for "warmer than usual". Screens
    /// check `covers(_:)`, so normals for the previous place are never shown for a new one.
    @Published private(set) var normals: ClimateNormals?

    let provider: ForecastProvider
    let observations: ObservationProvider
    let alertProvider: AlertProvider
    private let location: LocationManager

    init(provider: ForecastProvider = OpenMeteoProvider(),
         observations: ObservationProvider = WorldObservationProvider(),
         alertProvider: AlertProvider = WorldAlertProvider(),
         location: LocationManager? = nil) {
        self.provider = provider
        self.observations = observations
        self.alertProvider = alertProvider
        self.location = location ?? LocationManager()
    }

    /// The forecast on screen before reports were applied, so a new report (or an undo) shows at once.
    private var unreported: Forecast?
    /// Reports from the relay (family phones nearby) for the place on screen.
    private var relayReports: [ConditionReport] = []
    /// Where the phone was for the current-location forecast; reports are made here.
    private var reportSpot: Coordinate?

    /// Shows `f` with any fresh "what's it doing now" report on top.
    private func show(_ f: Forecast) {
        unreported = f
        state = .loaded(remembered(f.applyingReports(ConditionReportStore.merged(mine: ConditionReportStore.mine(), relay: relayReports))))
    }

    /// `f` with what fell here earlier today (`FellToday`), after noting whether its Now card is wet,
    /// so today's row in the daily list keeps flurries that have stopped.
    private func remembered(_ f: Forecast) -> Forecast { FellTodayStore.remember(f) }

    /// This phone's report that the Now card is showing, if any.
    var activeOwnReport: ConditionReport? {
        guard case .loaded(let f) = state, let r = f.activeReport(ConditionReportStore.merged(
            mine: ConditionReportStore.mine(), relay: relayReports)), r.mine else { return nil }
        return r
    }

    /// "It's raining": corrects the Now card on this phone at once, then tells the relay so family
    /// nearby, the widget and the learner get it.
    func report(_ kind: ReportKind) {
        guard case .loaded(let shown) = state else { return }
        // What the card said before any report, so the relay can look again when it was wrong.
        let before = (unreported ?? shown).current.condition
        var made = ConditionReport(kind: kind, at: reportSpot ?? shown.location, shown: ReportKind(shown: before))
        if made.isMiss { made.check = ReportCheck(verdict: .pending) }
        let r = made
        ConditionReportStore.add(r)
        if let unreported { show(unreported) }
        let spot = r.coordinate, id = r.id
        Task {
            let relay = RelayExtrasProvider()
            let sent = await relay.send(r)
            #if canImport(WidgetKit) && !os(tvOS)
            WidgetCenter.shared.reloadAllTimelines()
            #endif
            guard r.isMiss else { return }
            guard sent == .checking else {
                // The relay didn't take the report (or is an older one): no second look to wait for.
                ConditionReportStore.setCheck(nil, id: id)
                if let unreported { show(unreported) }
                return
            }
            // The relay looks at radar, stations and the models in the background; ask twice.
            for wait in [8.0, 15.0] {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard ConditionReportStore.mine().contains(where: { $0.id == id }) else { return }   // undone
                if let check = await relay.check(for: id, near: spot), check.verdict != .pending {
                    ConditionReportStore.setCheck(check, id: id)
                    if let unreported { show(unreported) }
                    return
                }
            }
            // No answer yet: drop the "Checking" line; a later refresh brings the look from the relay.
            ConditionReportStore.setCheck(nil, id: id)
            if let unreported { show(unreported) }
        }
    }

    /// Takes back this phone's report here (a mistaken tap, or it has stopped).
    func undoReport() {
        guard case .loaded(let shown) = state else { return }
        let ids = ConditionReportStore.removeMine(near: reportSpot ?? shown.location)
        relayReports.removeAll { ids.contains($0.id) }
        if let unreported { show(unreported) }
        Task {
            await RelayExtrasProvider().withdraw(ids: ids)
            #if canImport(WidgetKit) && !os(tvOS)
            WidgetCenter.shared.reloadAllTimelines()
            #endif
        }
    }

    /// The last station reading shown, by spot (rounded to ~1 km), to steady the next one.
    private var lastObservation: [String: Observation] = [:]
    /// The last radar reading over each spot. Environment Canada's radar server often takes longer
    /// than our 6 s wait (4 Dec, 1:36 pm in Milton: half its answers timed out), and a refresh that
    /// missed it dropped the light rain the one before had shown. A reading stays usable for
    /// `radarReuseSeconds`, the same frame the last refresh saw.
    private var lastRadar: [String: RadarNow] = [:]
    static let radarReuseSeconds: TimeInterval = 15 * 60

    private static func spotKey(_ c: Coordinate) -> String {
        String(format: "%.2f,%.2f", c.latitude, c.longitude)
    }

    /// Called with each real current-location fix (the app uses it for background alert checks).
    var onCurrentLocation: ((Coordinate) -> Void)?

    /// The place the last forecast was for: nil for the current location.
    private var lastPlaceID: UUID?? = .none
    /// Bumped by each refresh, so a slow answer for the previous place can't overwrite the new one.
    private var generation = 0

    /// What was last shown for each place, so switching back shows it at once while it refreshes.
    private struct Snapshot {
        var forecast: Forecast
        var name: String?
        var alerts: [WeatherAlert]
        var airQuality: AirQuality?
        var at: Date
    }
    private var cache: [UUID?: Snapshot] = [:]
    /// Older than this, a cached forecast isn't shown while switching.
    private let cacheAge: TimeInterval = 45 * 60
    /// The last good forecast per place, kept as a file in Caches (a 10-day forecast is too big
    /// for UserDefaults, which loads whole at launch). Shown immediately on cold launch (rolled
    /// forward, with an "Updating" note) for up to `launchCacheAge`, and when loading fails for up
    /// to 6 hours. 6 Dec, 10:22 am: opening the app in the morning showed "Getting your weather…"
    /// for a while because last night's copy was over 6 hours old.
    static let launchCacheAge: TimeInterval = 24 * 3600
    private struct DiskSnapshot: Codable, Sendable {
        var forecast: Forecast
        var name: String?
        var alerts: [WeatherAlert]
        var airQuality: AirQuality?
    }

    private nonisolated static func diskCacheURL(_ key: UUID?) -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("forecast-\(key?.uuidString ?? "current").json")
    }

    private nonisolated static func saveDiskCache(_ snap: DiskSnapshot, for key: UUID?) {
        guard let url = diskCacheURL(key), let data = try? JSONEncoder().encode(snap) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Saves a forecast fetched in the background so the next app open or resume starts fresh.
    nonisolated static func saveBackgroundForecast(_ forecast: Forecast, for key: UUID? = nil) {
        let prev = loadDiskCache(for: key, maxAge: launchCacheAge)
        let snap = DiskSnapshot(
            forecast: forecast,
            name: prev?.name,
            alerts: prev?.alerts ?? [],
            airQuality: prev?.airQuality
        )
        saveDiskCache(snap, for: key)
    }

    private nonisolated static func loadDiskCache(for key: UUID?, maxAge: TimeInterval = 6 * 3600) -> DiskSnapshot? {
        guard let url = diskCacheURL(key), let data = try? Data(contentsOf: url) else { return nil }
        if let snap = try? JSONDecoder().decode(DiskSnapshot.self, from: data),
           Date().timeIntervalSince(snap.forecast.fetchedAt) < maxAge {
            return snap
        }
        if let forecast = try? JSONDecoder().decode(Forecast.self, from: data),
           Date().timeIntervalSince(forecast.fetchedAt) < maxAge {
            return DiskSnapshot(forecast: forecast, name: nil, alerts: [], airQuality: nil)
        }
        return nil
    }

    /// Clears the copies the first version kept in UserDefaults.
    private static let dropOldDiskCache: Void = {
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("forecastCache-") {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }()

    /// Loads the forecast for `place`, or for the current location when it is nil.
    ///
    /// The Open-Meteo forecast is shown as soon as it arrives; the station reading, radar, alerts and
    /// air quality are filled in as each one answers, so one slow service doesn't hold up the screen.
    func refresh(place: SavedPlace? = nil) async {
        isRefreshing = true
        defer { isRefreshing = false }
        await load(place: place, allowLocationFollowUp: true)
    }

    private func load(place: SavedPlace?, allowLocationFollowUp: Bool) async {
        _ = Self.dropOldDiskCache
        ModelBlend.loadCachedState()
        generation += 1
        let gen = generation
        let key = place?.id
        // Switching places or cold-launching: show what we had for this place, or a spinner.
        var showingStaleDiskCache = false
        // An old copy (over 45 min) is swapped for the fresh forecast the moment it arrives.
        var showingOldCopy = false
        if lastPlaceID != .some(key) {
            lastPlaceID = .some(key)
            relayReports = []
            unreported = nil
            if let snap = cache[key], Date().timeIntervalSince(snap.at) < cacheAge {
                // Saved forecasts were calibrated before saving; calibrating again would push rain chances up.
                state = .loaded(remembered(snap.forecast))
                placeName = snap.name
                alerts = snap.alerts
                airQuality = snap.airQuality
            } else if let cached = Self.loadDiskCache(for: key, maxAge: Self.launchCacheAge) {
                let shown = Date().timeIntervalSince(cached.forecast.fetchedAt) < cacheAge
                    ? cached.forecast : cached.forecast.rolledForward()
                state = .loaded(remembered(shown))
                showingStaleDiskCache = true
                showingOldCopy = Date().timeIntervalSince(cached.forecast.fetchedAt) >= cacheAge
                placeName = place?.name ?? cached.name
                alerts = cached.alerts.filter { ($0.expiresAt ?? .distantFuture) > Date() }
                airQuality = cached.airQuality
            } else {
                state = .loading
                placeName = place?.name
                alerts = []
                airQuality = nil
            }
        } else if case .loaded(let current) = state {
            if let cached = Self.loadDiskCache(for: key, maxAge: Self.launchCacheAge),
               cached.forecast.fetchedAt > current.fetchedAt {
                let shown = Date().timeIntervalSince(cached.forecast.fetchedAt) < cacheAge
                    ? cached.forecast : cached.forecast.rolledForward()
                state = .loaded(remembered(shown))
                showingOldCopy = Date().timeIntervalSince(cached.forecast.fetchedAt) >= cacheAge
                if placeName == nil { placeName = place?.name ?? cached.name }
                alerts = cached.alerts.filter { ($0.expiresAt ?? .distantFuture) > Date() }
                if let aq = cached.airQuality { airQuality = aq }
            } else if Date().timeIntervalSince(current.fetchedAt) >= cacheAge {
                showingOldCopy = true
            }
        }
        let target: Coordinate
        let freshCoordTask: Task<Coordinate?, Never>?
        if let place {
            target = place.coordinate
            usingFallbackLocation = false
            freshCoordTask = nil
        } else if let cached = location.cachedCoordinate ?? location.lastKnownCoordinate {
            // The last fix (iOS's, or ours from an earlier launch): load for it now and move to the
            // fresh fix afterwards if the phone has moved more than 1.5 km.
            target = cached
            usingFallbackLocation = false
            onCurrentLocation?(cached)
            let loc = self.location
            freshCoordTask = allowLocationFollowUp ? Task { await loc.currentCoordinate() } : nil
        } else {
            let coordinate = await location.currentCoordinate()
            guard gen == generation else { return }
            usingFallbackLocation = coordinate == nil
            if let coordinate { onCurrentLocation?(coordinate) }
            target = coordinate ?? .fallback
            freshCoordTask = nil
        }
        let fallbackName = usingFallbackLocation ? "Toronto" : nil
        let provider = self.provider, alertProvider = self.alertProvider
        let observations = currentObservationProvider()
        let spot = Self.spotKey(target)
        let previous = lastObservation[spot]
        let knownTemp = previous?.temperature ?? cache[key]?.forecast.current.temperature
        let likelyCold = knownTemp.map { $0 <= 4 } ?? (abs(target.latitude) >= 35)

        // Everything starts at once. Cap the anchor wait inside OpenMeteoProvider at 1.5s so slow
        // stations never stall the initial forecast, while `observedTask` finishes up to 8s total (home stations get one quick retry).
        if place == nil {
            reportSpot = target
            // CI screenshots: "-demoReport drizzle" acts as if this phone just reported it (not sent).
            if let demo = UserDefaults.standard.string(forKey: "demoReport").flatMap(ReportKind.init(rawValue:)),
               ConditionReportStore.mine().isEmpty {
                ConditionReportStore.add(ConditionReport(kind: demo, time: Date().addingTimeInterval(-240), at: target))
            }
        }
        let nameTask = Task { await Self.name(for: place, at: target) }
        let observedTask = Task {
            await Deadline.run(8) { try? await observations.observation(near: target) }?
                .smoothed(after: previous)
        }
        let radarTask = Task {
            ECCCRadarProvider.covers(target)
                ? (await Deadline.run(6) { try? await ECCCRadarProvider().now(at: target) } ?? nil)
                : nil
        }
        let bundleTask = Task {
            await Deadline.run(6) { await RelayExtrasProvider().bundle(near: target, cold: likelyCold) }
        }
        let noaaMosTask = Task { await Deadline.run(3) { await NoaaMosProvider().forecast(near: target) } }
        let observedHighTask = Task { await Deadline.run(6) { await ObservedHighProvider().correction(near: target) } }
        let reportedTodayTask = Task { await Deadline.run(6) { await TodayReportsProvider().metars(near: target) } }
        // Capped like the rest, so the refresh ends (and the "Updating" note goes) within ~10 s
        // even when one of these services hangs; a missed answer keeps the last copy.
        let alertsTask = Task { await Deadline.run(10) { try? await alertProvider.alerts(near: target) } }
        let airTask = Task { await Deadline.run(10) { try? await AirQualityProvider().airQuality(at: target) } }
        let normalsTask = Task { await Deadline.run(10) { try? await ClimateNormalsProvider().normals(at: target) } }
        let satelliteTask = Task { await Deadline.run(6) { await SatelliteSkyProvider().latest(at: target) } }

        let om = provider as? OpenMeteoProvider
        let blendTask: Task<OpenMeteoProvider.ModelTemperatures?, Never>? = om.map { provider in
            Task {
                await provider.blendOverlay(
                    for: target,
                    anchor: { await Deadline.run(1.5) { await observedTask.value?.blendAnchor } },
                    regionalWeights: { await bundleTask.value?.weights }
                )
            }
        }

        let rawBase: Forecast
        do {
            func fetchBase() async throws -> Forecast {
                if let om { return try await om.baseForecast(for: target) }
                return try await provider.forecast(for: target)
            }
            do {
                rawBase = try await fetchBase()
            } catch {
                // Retrying HTTP 429 immediately only extends the stall; only retry transient errors.
                if case ForecastError.httpStatus(429) = error { throw error }
                try await Task.sleep(nanoseconds: 800_000_000)
                guard gen == generation else { blendTask?.cancel(); return }
                rawBase = try await fetchBase()
            }
        } catch {
            blendTask?.cancel()
            guard gen == generation else { return }
            // Keep showing the last good forecast if we have one.
            if case .loaded = state { return }
            if let cached = Self.loadDiskCache(for: key) {
                state = .loaded(remembered(cached.forecast.rolledForward()))
                placeName = place?.name ?? cached.name
                alerts = cached.alerts.filter { ($0.expiresAt ?? .distantFuture) > Date() }
                airQuality = cached.airQuality
                return
            }
            state = .failed(error.localizedDescription)
            return
        }
        guard gen == generation else { blendTask?.cancel(); return }
        // Give local stations a brief 0.75s head start so first paint usually lands straight on the
        // observed temperature instead of flashing the unanchored model first.
        let earlyObs = await Deadline.run(0.75) { await observedTask.value }
        let recentPrev = previous.flatMap { Date().timeIntervalSince($0.observedAt) < 900 ? $0 : nil }
        guard gen == generation else { blendTask?.cancel(); return }
        var paintedFresh = false
        if case .loaded = state, !showingOldCopy {} else {
            show(rawBase.applying(earlyObs ?? recentPrev).calibratingEnsemblePop().agreeingNowWithNowcast())
            paintedFresh = true
        }

        // Apply multi-model blend, station reading, radar, and supplements progressively as each arrives,
        // without blocking radar or hourly supplements behind a slow station lookup.
        enum ProgressiveStep: Sendable {
            case name(String?)
            case alerts([WeatherAlert]?)
            case air(AirQuality?)
            case normals(ClimateNormals?)
            case blend(OpenMeteoProvider.ModelTemperatures?)
            case obs(Observation?)
            case bundle(RelayExtrasProvider.RelayBundle?)
            case noaaMos(NoaaMosForecast?)
            case observedHigh(ObservedHighCorrection?)
            case reportedToday(Data?)
            case radar(RadarNow?)
            case satellite(SatelliteSky?)
        }

        // Keep a copy as soon as there's a fresh forecast on screen, so closing the app before the
        // slower services answer still leaves next launch something recent to show at once.
        if paintedFresh, case .loaded(let first) = state {
            let snap = DiskSnapshot(forecast: first, name: placeName, alerts: alerts, airQuality: airQuality)
            Task.detached(priority: .utility) { Self.saveDiskCache(snap, for: key) }
        }

        var currentBase = rawBase
        var currentObs: Observation? = earlyObs
        if let earlyObs { self.lastObservation[spot] = earlyObs }
        var currentBundle: RelayExtrasProvider.RelayBundle? = nil
        var currentRadar: RadarNow? = nil
        var currentNoaaMos: NoaaMosForecast? = nil
        var currentObservedHigh: ObservedHighCorrection? = nil
        var currentReportedToday: ReportedToday? = nil
        var currentSatellite: SatelliteSky? = nil
        // The radar waits for the station reading: whether a light echo is rain reaching the ground
        // depends on the humidity and nearby rain reports that come with it (`applyingRadar`). 4 Dec,
        // 1:36 pm in Milton: a 0.4 mm/h echo first showed as rain on the model's damp air, then
        // flipped to "Cloudy" when the 89% reading arrived; it began raining 20 min later.
        var observationSettled = earlyObs != nil
        // Both radar answers in (or timed out) with nothing from either: Next 2 hours says so.
        let radarCovered = ECCCRadarProvider.covers(target)
        var radarCheckDone = false
        var relayDone = false
        func radarNoReading() -> Bool {
            Forecast.radarGaveNoReading(covered: radarCovered, checkDone: radarCheckDone, relayDone: relayDone,
                                        check: currentRadar, relayHasFrames: !(currentBundle?.nowcast?.slots.isEmpty ?? true))
        }
        var showedFresh = paintedFresh
        func recomputeAndShow() {
            let radarNow = observationSettled ? currentRadar : nil
            let composed = currentBase
                .applyingMosmixHourly(currentBundle?.mosmixHourly)
                .applyingNoaaMos(currentNoaaMos)
                .applyingGoogleHourly(currentBundle?.googleHourly)
                .applying(currentObs)
                .applyingRadar(radarNow)
                .applyingRadarNowcast(currentBundle?.nowcast, radarNow: radarNow)
                .markingRadarNoReading(radarNoReading())
                .calibratingEnsemblePop()
                .agreeingNowWithNowcast()
                .applyingSatelliteSky(observationSettled ? currentSatellite : nil)
                .applyingObservedHigh(currentObservedHigh)
                .applyingReportedToday(currentReportedToday)
            self.show(composed)
            showedFresh = true
        }

        await withTaskGroup(of: ProgressiveStep.self) { group in
            group.addTask { .name(await nameTask.value) }
            group.addTask { .alerts(await alertsTask.value) }
            group.addTask { .air(await airTask.value) }
            group.addTask { .normals(await normalsTask.value) }
            group.addTask { .blend(await blendTask?.value) }
            if earlyObs == nil { group.addTask { .obs(await observedTask.value) } }
            group.addTask { .bundle(await bundleTask.value) }
            group.addTask { .noaaMos(await noaaMosTask.value) }
            group.addTask { .observedHigh(await observedHighTask.value) }
            group.addTask { .reportedToday(await reportedTodayTask.value) }
            group.addTask { .radar(await radarTask.value) }
            group.addTask { .satellite(await satelliteTask.value) }

            for await step in group {
                guard gen == self.generation else { continue }
                switch step {
                case .name(let resolved):
                    let name = resolved ?? fallbackName
                    if name != nil || self.placeName == nil { self.placeName = name }
                case .alerts(let fresh):
                    // If the alert service didn't answer, keep the last list for this place rather than hide a warning.
                    if let fresh { self.alerts = fresh }
                case .air(let fresh):
                    if let fresh { self.airQuality = fresh }
                case .normals(let fresh):
                    if let fresh { self.normals = fresh }
                case .blend(let temps):
                    if let temps {
                        currentBase = rawBase.applying(temps)
                        recomputeAndShow()
                    } else if showingStaleDiskCache {
                        recomputeAndShow()
                    }
                case .obs(let observed):
                    observationSettled = true
                    if let observed {
                        self.lastObservation[spot] = observed
                        currentObs = observed
                    }
                    if observed != nil || currentRadar != nil || currentSatellite != nil { recomputeAndShow() }
                case .bundle(let bundle):
                    relayDone = true
                    if let bundle {
                        if let nearbyReports = bundle.reports { self.relayReports = nearbyReports }
                        currentBundle = bundle
                        recomputeAndShow()
                    } else if radarNoReading() {
                        recomputeAndShow()
                    }
                case .noaaMos(let mos):
                    if let mos {
                        currentNoaaMos = mos
                        recomputeAndShow()
                    }
                case .observedHigh(let correction):
                    if let correction {
                        currentObservedHigh = correction
                        recomputeAndShow()
                    }
                case .reportedToday(let data):
                    if let data, let reported = TodayReports.evaluate(data, near: target, timeZone: currentBase.timeZone, now: Date()) {
                        currentReportedToday = reported
                        recomputeAndShow()
                    }
                case .radar(let fresh):
                    if let fresh { self.lastRadar[spot] = fresh }
                    let reused = self.lastRadar[spot].flatMap {
                        Date().timeIntervalSince($0.time) < Self.radarReuseSeconds ? $0 : nil
                    }
                    radarCheckDone = true
                    if let radar = fresh ?? reused {
                        currentRadar = radar
                        recomputeAndShow()
                    } else if radarNoReading() {
                        recomputeAndShow()
                    }
                case .satellite(let sky):
                    if let sky {
                        currentSatellite = sky
                        recomputeAndShow()
                    }
                }
            }
        }
        if gen == generation, !showedFresh {
            recomputeAndShow()
        }
        guard gen == generation, case .loaded(let shown) = state else { return }
        cache[key] = Snapshot(forecast: shown, name: placeName, alerts: alerts, airQuality: airQuality, at: Date())
        #if canImport(WidgetKit) && !os(tvOS)
        if place == nil {
            // Hand the widget the reading on screen first, so its refresh shows the same "now".
            if let currentObs { NotificationShare.publishReading(currentObs, at: target) }
            WidgetCenter.shared.reloadAllTimelines()
        }
        #endif
        let diskSnap = DiskSnapshot(forecast: shown, name: placeName, alerts: alerts, airQuality: airQuality)
        Task.detached(priority: .utility) { Self.saveDiskCache(diskSnap, for: key) }

        if let fresh = await freshCoordTask?.value, gen == generation {
            onCurrentLocation?(fresh)
            if EnvironmentCanadaProvider.distanceKm(target, fresh) > 1.5 {
                await load(place: nil, allowLocationFollowUp: false)
            }
        }
    }

    /// Cached temperature & sky condition for a saved place, for quick preview rows in PlacesView.
    func cachedForecast(for place: SavedPlace) -> Forecast? {
        if let snap = cache[place.id], Date().timeIntervalSince(snap.at) < 2 * 3600 {
            return snap.forecast
        }
        if let disk = Self.loadDiskCache(for: place.id, maxAge: 6 * 3600) {
            return disk.forecast.rolledForward()
        }
        return nil
    }

    func cachedPreview(for place: SavedPlace) -> (temperature: Double, condition: WeatherCondition, isDay: Bool)? {
        guard let f = cachedForecast(for: place) else { return nil }
        let c = f.current
        return (c.temperature, c.condition, c.isDay)
    }

    /// Fetches saved places in the background (pinned Quick Compare place first) so switching is instant.
    func prefetch(_ places: [SavedPlace]) async {
        let pinnedID = UserDefaults.standard.string(forKey: "pinnedComparePlaceID")
        let prioritized = pinnedID.map { id in
            places.sorted { ($0.id.uuidString == id ? 0 : 1) < ($1.id.uuidString == id ? 0 : 1) }
        } ?? places
        for place in prioritized.prefix(5) {
            if let snap = cache[place.id], Date().timeIntervalSince(snap.at) < cacheAge / 2 { continue }
            try? await Task.sleep(nanoseconds: 600_000_000)
            let target = place.coordinate
            let spot = Self.spotKey(target)
            let knownTemp = lastObservation[spot]?.temperature ?? cache[place.id]?.forecast.current.temperature
            let likelyCold = knownTemp.map { $0 <= 4 } ?? (abs(target.latitude) >= 35)
            let provider = self.provider, alertProvider = self.alertProvider
            let observations = currentObservationProvider()
            async let observed = Deadline.run(8) { try? await observations.observation(near: target) }
            async let radar = ECCCRadarProvider.covers(target) ? (try? ECCCRadarProvider().now(at: target)) : nil
            let bundleTask = Task { await Deadline.run(6) { await RelayExtrasProvider().bundle(near: target, cold: likelyCold) } }
            async let noaaMos = Deadline.run(3) { await NoaaMosProvider().forecast(near: target) }
            async let observedHigh = Deadline.run(6) { await ObservedHighProvider().correction(near: target) }
            async let fetchedAlerts = try? alertProvider.alerts(near: target)
            async let air = try? AirQualityProvider().airQuality(at: target)
            async let satellite = Deadline.run(6) { await SatelliteSkyProvider().latest(at: target) }
            let obs = await observed
            let base: Forecast?
            if let om = provider as? OpenMeteoProvider {
                base = try? await om.forecast(
                    for: target,
                    anchor: { obs?.blendAnchor },
                    regionalWeights: { await bundleTask.value?.weights }
                )
            } else {
                base = try? await provider.forecast(for: target)
            }
            guard let base else { continue }
            let radarNow = await radar ?? nil
            let bundle = await bundleTask.value
            let full = base.applyingMosmixHourly(bundle?.mosmixHourly).applyingNoaaMos(await noaaMos).applyingGoogleHourly(bundle?.googleHourly).applying(obs).applyingRadar(radarNow)
                .applyingRadarNowcast(bundle?.nowcast, radarNow: radarNow)
                .markingRadarNoReading(Forecast.radarGaveNoReading(covered: ECCCRadarProvider.covers(target), checkDone: true,
                                                                   relayDone: true, check: radarNow,
                                                                   relayHasFrames: !(bundle?.nowcast?.slots.isEmpty ?? true)))
                .calibratingEnsemblePop().agreeingNowWithNowcast()
                .applyingSatelliteSky(await satellite)
                .applyingReports(bundle?.reports ?? [])
                .applyingObservedHigh(await observedHigh)
            let snap = Snapshot(forecast: full, name: place.name, alerts: await fetchedAlerts ?? [],
                                airQuality: await air, at: Date())
            // Don't overwrite a fresher entry from a refresh that ran meanwhile.
            if let existing = cache[place.id], existing.at > snap.at { continue }
            cache[place.id] = snap
        }
    }

    /// Netatmo home stations through the relay when Settings has them on, otherwise official stations.
    private func currentObservationProvider() -> ObservationProvider {
        ObservationSource.usesHyperlocal()
            ? ObservationSource.provider(hyperlocal: true) : observations
    }

    private nonisolated static func name(for place: SavedPlace?, at target: Coordinate) async -> String? {
        if let place { return place.name }
        return await PlaceNameResolver.name(for: target)
    }
}

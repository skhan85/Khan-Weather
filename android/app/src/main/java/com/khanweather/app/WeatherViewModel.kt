package com.khanweather.app

import android.app.Application
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.khanweather.app.widget.Widgets
import com.khanweather.core.*
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

sealed class LoadState {
    data object Loading : LoadState()
    data class Loaded(val forecast: Forecast) : LoadState()
    data class Failed(val message: String) : LoadState()
}

/**
 * Loads the forecast for the current location or a saved place, in the same order as the iPhone
 * app: the model forecast shows first, then the station reading, radar, alerts and air quality
 * fill in as each answers.
 */
class WeatherViewModel(app: Application) : AndroidViewModel(app) {
    var state by mutableStateOf<LoadState>(LoadState.Loading); private set
    var usingFallbackLocation by mutableStateOf(false); private set
    var placeName by mutableStateOf<String?>(null); private set
    var alerts by mutableStateOf<List<WeatherAlert>>(emptyList()); private set
    var airQuality by mutableStateOf<AirQuality?>(null); private set
    var normals by mutableStateOf<ClimateNormals?>(null); private set
    var refreshing by mutableStateOf(false); private set
    var lastReload = 0.0; private set

    private var generation = 0
    private var lastPlaceKey: String? = "unset"
    private val cache = mutableMapOf<String?, Snapshot>()
    private val cacheAge = 45 * 60.0
    /** How old a saved copy may be and still show at once on launch, while the fresh one loads. */
    private val launchCacheAge = 24 * 3600.0

    private val context get() = getApplication<Application>()

    /** The forecast before reports were applied, so a new report (or an undo) shows at once. */
    private var unreported: Forecast? = null
    /** Reports from the relay (family phones nearby) for the place on screen. */
    private var relayReports: List<ConditionReport> = emptyList()
    /** Where the phone was for the current-location forecast; reports are made here. */
    private var reportSpot: Coordinate? = null
    /** Bumped when a report changes, so the Now card's report row redraws. */
    var reportVersion by mutableStateOf(0); private set

    /** The forecast on screen is for where the phone actually is, so the rain scorecard notes it. */
    private var scoreHere = false

    private fun show(f: Forecast) {
        unreported = f
        val shown = remembered(f.applyingReports(ConditionReport.merged(Reports.mine(), relayReports)))
        state = LoadState.Loaded(shown)
        if (scoreHere) runCatching { RainScorecardStore.record(shown) }
    }

    /** `f` with what fell here earlier today (`FellToday`), after noting whether its Now card is wet. */
    private fun remembered(f: Forecast): Forecast = FellTodayStore.remember(f)

    /** This phone's report the Now card is showing, if any. */
    val activeOwnReport: ConditionReport?
        get() {
            val f = (state as? LoadState.Loaded)?.forecast ?: return null
            return f.activeReport(ConditionReport.merged(Reports.mine(), relayReports))?.takeIf { it.mine }
        }

    /** "It's raining": corrects the Now card here at once, then tells the relay and the widgets. */
    fun report(kind: ReportKind) {
        val shown = (state as? LoadState.Loaded)?.forecast ?: return
        val spot = reportSpot ?: shown.location
        // What the card said before any report, so the relay can look again when it was wrong.
        val before = ReportKind.fromShown((unreported ?: shown).current.condition)
        var r = ConditionReport(kind = kind, latitude = spot.latitude, longitude = spot.longitude, shown = before)
        if (r.isMiss) r = r.copy(check = ReportCheck(verdict = ReportCheck.Verdict.pending))
        Reports.add(r)
        afterReportChange()
        val id = r.id
        viewModelScope.launch {
            val sent = Reports.send(r)
            if (!r.isMiss) return@launch
            if (sent != Reports.SendResult.checking) {
                // The relay didn't take the report (or is an older one): no second look to wait for.
                Reports.setCheck(null, id)
                afterReportChange()
                return@launch
            }
            // The relay looks at radar, stations and the models in the background; ask twice.
            for (wait in listOf(8_000L, 15_000L)) {
                delay(wait)
                if (Reports.mine().none { it.id == id }) return@launch   // undone
                val check = Reports.check(id, r.coordinate)
                if (check != null && check.verdict != ReportCheck.Verdict.pending) {
                    Reports.setCheck(check, id)
                    afterReportChange()
                    return@launch
                }
            }
            // No answer yet: drop the "Checking" line; a later refresh brings the look from the relay.
            Reports.setCheck(null, id)
            afterReportChange()
        }
    }

    /** Takes back this phone's report here. */
    fun undoReport() {
        val shown = (state as? LoadState.Loaded)?.forecast ?: return
        val ids = Reports.removeMine(reportSpot ?: shown.location)
        relayReports = relayReports.filter { it.id !in ids }
        afterReportChange()
        viewModelScope.launch { Reports.withdraw(ids) }
    }

    private fun afterReportChange() {
        unreported?.let { show(it) }
        reportVersion += 1
        // The widgets show the saved snapshot, so save the corrected one and redraw them.
        val f = (state as? LoadState.Loaded)?.forecast ?: return
        if (lastPlaceKey == null) {
            val snap = Snapshot(f, placeName, alerts, airQuality, nowEpoch(), !usingFallbackLocation)
            cache[null] = snap
            SnapshotStore.save(context, null, snap)
            Widgets.updateAllAsync(context)
        }
    }

    fun reload(place: SavedPlace?) {
        lastReload = nowEpoch()
        viewModelScope.launch {
            refreshing = true
            try { refresh(place) } finally { refreshing = false }
            val s = state
            if (s is LoadState.Loaded) {
                Notifier.markSeen(alerts)
                if (place == null) {
                    Notifier.markRainSeen(s.forecast.nowcast())
                    Notifier.markShownNow(s.forecast)
                    // The lock-screen rain countdown appears as soon as the app sees rain coming.
                    if (!usingFallbackLocation) runCatching { Notifier.planHeadsUps(context, s.forecast, foreground = true) }
                    Widgets.updateAll(context)
                }
                prefetch(Prefs.places)
            }
        }
    }

    private suspend fun refresh(place: SavedPlace?, allowLocationFollowUp: Boolean = true): Unit = coroutineScope {
        ModelBlend.loadCachedState(context.cacheDir)
        generation += 1
        val gen = generation
        scoreHere = false
        val key = place?.id
        var showingStaleDiskCache = false
        if (lastPlaceKey != key) {
            lastPlaceKey = key
            relayReports = emptyList()
            unreported = null
            val memSnap = cache[key]?.takeIf { nowEpoch() - it.savedAt < cacheAge }
            // Last night's copy too (6 Dec, 10:22 am: a morning launch sat on "Getting your weather…"):
            // it shows at once, rolled forward with an "Updating" note, until the fresh forecast lands.
            val snap = memSnap ?: SnapshotStore.load(context, key, maxAge = launchCacheAge)?.let { disk ->
                showingStaleDiskCache = true
                val f = if (nowEpoch() - disk.forecast.fetchedAt < cacheAge) disk.forecast else disk.forecast.rolledForward()
                // Saved forecasts were calibrated before saving; calibrating again would push rain chances up.
                disk.copy(forecast = f, alerts = disk.alerts.filter { (it.expiresAt ?: Double.MAX_VALUE) > nowEpoch() })
            }
            if (snap != null) {
                state = LoadState.Loaded(remembered(snap.forecast))
                placeName = snap.placeName; alerts = snap.alerts; airQuality = snap.airQuality
            } else {
                state = LoadState.Loading
                placeName = place?.name; alerts = emptyList(); airQuality = null
            }
        } else {
            val current = (state as? LoadState.Loaded)?.forecast
            if (current != null) {
                val disk = SnapshotStore.load(context, key, maxAge = launchCacheAge)
                if (disk != null && disk.forecast.fetchedAt > current.fetchedAt) {
                    val f = if (nowEpoch() - disk.forecast.fetchedAt < cacheAge) disk.forecast else disk.forecast.rolledForward()
                    state = LoadState.Loaded(remembered(f))
                    showingStaleDiskCache = nowEpoch() - disk.forecast.fetchedAt >= cacheAge
                    if (placeName == null) placeName = disk.placeName
                    alerts = disk.alerts.filter { (it.expiresAt ?: Double.MAX_VALUE) > nowEpoch() }
                    if (disk.airQuality != null) airQuality = disk.airQuality
                } else if (nowEpoch() - current.fetchedAt >= cacheAge) {
                    showingStaleDiskCache = true
                }
            }
        }
        val target: Coordinate
        val freshCoordTask = if (place == null) {
            val cached = LocationHelper.cached(context)
            if (cached != null) {
                target = cached
                usingFallbackLocation = false
                if (allowLocationFollowUp) async { LocationHelper.current(context) } else null
            } else {
                val c = LocationHelper.current(context)
                if (gen != generation) return@coroutineScope
                usingFallbackLocation = c == null
                target = c ?: Coordinate.fallback
                null
            }
        } else {
            target = place.coordinate
            usingFallbackLocation = false
            null
        }
        val fallbackName = if (usingFallbackLocation) "Toronto" else null
        scoreHere = place == null && !usingFallbackLocation
        if (place == null) {
            reportSpot = target
            val demo = Prefs.prefs.getString("demoReport", null)?.let { n -> ReportKind.values().firstOrNull { it.name == n } }
            if (demo != null && Reports.mine().isEmpty()) {
                Reports.add(ConditionReport(kind = demo, time = nowEpoch() - 240, latitude = target.latitude, longitude = target.longitude))
            }
        }
        val knownTemp = ObservationMemory.last(target)?.temperature ?: cache[key]?.forecast?.current?.temperature
        val likelyCold = knownTemp?.let { it <= 4.0 } ?: (kotlin.math.abs(target.latitude) >= 35.0)

        val nameTask = async { place?.name ?: PlaceNames.name(context, target) }
        val observedTask = async { WeatherLoader.observation(target) }
        val radarTask = async { WeatherLoader.radar(target) }
        val bundleTask = async { WeatherLoader.bundle(target, cold = likelyCold, cacheDir = context.cacheDir) }
        val noaaMosTask = async { WeatherLoader.noaaMos(target) }
        val observedHighTask = async { WeatherLoader.observedHigh(target) }
        val reportedTodayTask = async { WeatherLoader.todayMetars(target) }
        val satelliteTask = async { WeatherLoader.satellite(target) }
        val alertsTask = async { WeatherLoader.alerts(target) }
        val normalsTask = async { WeatherLoader.normals(context, target) }
        val blendTask = async {
            WeatherLoader.forecastProvider.blendOverlay(
                target,
                regionalWeights = { bundleTask.await()?.weights },
            ) { withTimeoutOrNull(1500) { observedTask.await()?.blendAnchor } }
        }

        val rawBase = try {
            WeatherLoader.forecastProvider.baseForecast(target)
        } catch (e: Exception) {
            blendTask.cancel()
            if (gen != generation) return@coroutineScope
            if (state is LoadState.Loaded) return@coroutineScope
            val cached = SnapshotStore.load(context, key)
            if (cached != null) {
                state = LoadState.Loaded(remembered(cached.forecast.rolledForward()))
                placeName = cached.placeName; alerts = cached.alerts
                return@coroutineScope
            }
            state = LoadState.Failed(e.message ?: "The forecast service didn't answer.")
            return@coroutineScope
        }
        if (gen != generation) { blendTask.cancel(); return@coroutineScope }
        val earlyObs = withTimeoutOrNull(750) { observedTask.await() }
        if (earlyObs != null) ObservationMemory.remember(target, earlyObs)
        val recentPrev = ObservationMemory.last(target)?.takeIf { nowEpoch() - it.observedAt < 900 }
        if (gen != generation) { blendTask.cancel(); return@coroutineScope }
        if (state !is LoadState.Loaded || showingStaleDiskCache) {
            show(with(WeatherLoader) { rawBase.applying(earlyObs ?: recentPrev).calibratingEnsemblePop().agreeingNowWithNowcast() })
            // Keep a copy now, so closing the app before the slower services answer still leaves
            // the next launch something recent to show at once.
            (state as? LoadState.Loaded)?.forecast?.let { first ->
                val early = Snapshot(first, placeName, alerts, airQuality, nowEpoch(), !usingFallbackLocation)
                launch(kotlinx.coroutines.Dispatchers.IO) { SnapshotStore.save(context, key, early) }
            }
        }
        val airTask = async { WeatherLoader.airQuality(target, rawBase.timeZoneIdentifier) }

        launch {
            val n = nameTask.await() ?: fallbackName
            if (gen == generation && (n != null || placeName == null)) placeName = n
        }
        launch { val a = alertsTask.await(); if (a != null && gen == generation) alerts = a }
        launch { val a = airTask.await(); if (a != null && gen == generation) airQuality = a }
        launch { val n = normalsTask.await(); if (n != null && gen == generation) normals = n }
        // Apply each supplement progressively as it arrives without blocking behind slow station lookups.
        var currentBase = rawBase
        var currentObs: Observation? = earlyObs
        var currentBundle: WeatherLoader.LoadedBundle? = null
        var currentRadar: RadarNow? = null
        var currentNoaaMos: NoaaMosForecast? = null
        var currentObservedHigh: ObservedHighCorrection? = null
        var currentReportedToday: ReportedToday? = null
        var currentSatellite: SatelliteSky? = null
        // The radar waits for the station reading: whether a light echo is rain reaching the ground
        // depends on the humidity and nearby rain reports that come with it (applyingRadar). 4 Dec,
        // 1:36 pm in Milton: a 0.4 mm/h echo first showed as rain on the model's damp air, then
        // flipped to "Cloudy" when the 89% reading arrived; it began raining 20 min later.
        var observationSettled = earlyObs != null
        // Both radar answers in (or timed out) with nothing from either: Next 2 hours says so.
        val radarCovered = ECCCRadarProvider.covers(target)
        var radarCheckDone = false
        var relayDone = false
        fun radarNoReading(): Boolean = radarGaveNoReading(radarCovered, radarCheckDone, relayDone, currentRadar,
            relayHasFrames = !currentBundle?.nowcast?.slots.isNullOrEmpty())
        fun recomputeAndShow() {
            val radarNow = if (observationSettled) currentRadar else null
            val composed = with(WeatherLoader) {
                currentBase
                    .applyingMosmixHourly(currentBundle?.mosmixHourly)
                    .applyingNoaaMos(currentNoaaMos)
                    .applyingGoogleHourly(currentBundle?.googleHourly)
                    .applying(currentObs)
                    .applyingRadar(radarNow)
                    .applyingRadarNowcast(currentBundle?.nowcast, radarNow)
                    .markingRadarNoReading(radarNoReading())
                    .calibratingEnsemblePop()
                    .agreeingNowWithNowcast()
                    .applyingSatelliteSky(if (observationSettled) currentSatellite else null)
                    .applyingObservedHigh(currentObservedHigh)
                    .applyingReportedToday(currentReportedToday)
            }
            show(composed)
        }

        coroutineScope {
            launch {
                val temps = blendTask.await()
                if (gen == generation && temps != null) {
                    currentBase = rawBase.applying(temps)
                    recomputeAndShow()
                }
            }
            if (earlyObs == null) {
                launch {
                    val obs = observedTask.await()
                    if (gen == generation) {
                        observationSettled = true
                        if (obs != null) {
                            ObservationMemory.remember(target, obs)
                            currentObs = obs
                        }
                        if (obs != null || currentRadar != null || currentSatellite != null) recomputeAndShow()
                    }
                }
            }
            launch {
                val b = bundleTask.await()
                if (gen == generation) {
                    relayDone = true
                    if (b != null) {
                        b.reports?.let { relayReports = it }
                        currentBundle = b
                        recomputeAndShow()
                    } else if (radarNoReading()) {
                        recomputeAndShow()
                    }
                }
            }
            launch {
                val m = noaaMosTask.await()
                if (gen == generation && m != null) {
                    currentNoaaMos = m
                    recomputeAndShow()
                }
            }
            launch {
                val text = reportedTodayTask.await()
                val r = text?.let { TodayReports.evaluate(it, target, currentBase.cal, nowEpoch()) }
                if (gen == generation && r != null) {
                    currentReportedToday = r
                    recomputeAndShow()
                }
            }
            launch {
                val h = observedHighTask.await()
                if (gen == generation && h != null) {
                    currentObservedHigh = h
                    recomputeAndShow()
                }
            }
            launch {
                val r = radarTask.await()
                if (gen == generation) {
                    radarCheckDone = true
                    if (r != null) {
                        currentRadar = r
                        recomputeAndShow()
                    } else if (radarNoReading()) {
                        recomputeAndShow()
                    }
                }
            }
            launch {
                val s = satelliteTask.await()
                if (gen == generation && s != null) {
                    currentSatellite = s
                    recomputeAndShow()
                }
            }
        }
        if (gen != generation) return@coroutineScope
        val loaded = (state as LoadState.Loaded).forecast
        // Keep score of the models for where the user actually is, not saved places.
        if (place == null && !usingFallbackLocation) launch { runCatching { AccuracyTracker.update(loaded) } }
        // Wait for the rest, then keep a copy.
        nameTask.await(); alertsTask.await(); airTask.await()
        delay(50)
        if (gen != generation) return@coroutineScope
        val shown = (state as? LoadState.Loaded)?.forecast ?: return@coroutineScope
        val snap = Snapshot(shown, placeName, alerts, airQuality, nowEpoch(), !usingFallbackLocation)
        cache[key] = snap
        SnapshotStore.save(context, key, snap)
        val fresh = freshCoordTask?.await()
        if (fresh != null && gen == generation && distanceKm(target, fresh) > 1.5) {
            refresh(null, allowLocationFollowUp = false)
        }
    }

    /** Cached temperature & sky condition for a saved place, for quick preview rows in PlacesScreen. */
    fun cachedForecast(place: SavedPlace): Forecast? {
        val mem = cache[place.id]?.takeIf { nowEpoch() - it.savedAt < 2 * 3600 }
        if (mem != null) return mem.forecast
        val disk = SnapshotStore.load(context, place.id, maxAge = 6 * 3600.0) ?: return null
        return disk.forecast.rolledForward()
    }

    fun cachedPreview(place: SavedPlace): Triple<Double, WeatherCondition, Boolean>? {
        val c = cachedForecast(place)?.current ?: return null
        return Triple(c.temperature, c.condition, c.isDay)
    }

    /** Fetches saved places in the background (pinned Quick Compare place first) so switching is quick. */
    private suspend fun prefetch(places: List<SavedPlace>) {
        val pinnedId = Prefs.pinnedCompareId
        val prioritized = if (pinnedId != null) {
            places.sortedByDescending { it.id == pinnedId }
        } else {
            places
        }
        for (place in prioritized.take(5)) {
            val existing = cache[place.id]
            if (existing != null && nowEpoch() - existing.savedAt < cacheAge / 2) continue
            delay(600)
            val target = place.coordinate
            val snap = runCatching {
                coroutineScope {
                    val obs = async { WeatherLoader.observation(target) }
                    val radar = async { WeatherLoader.radar(target) }
                    val al = async { WeatherLoader.alerts(target) }
                    val f = WeatherLoader.full(target, obs.await(), radar.await(), cacheDir = context.cacheDir)
                    val air = WeatherLoader.airQuality(target, f.timeZoneIdentifier)
                    Snapshot(f, place.name, al.await() ?: emptyList(), air, nowEpoch())
                }
            }.getOrNull() ?: continue
            val now = cache[place.id]
            if (now != null && now.savedAt > snap.savedAt) continue
            cache[place.id] = snap
        }
    }
}

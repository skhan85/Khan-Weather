package com.khanweather.app

import android.content.Context
import com.khanweather.core.*
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File
import java.util.Locale
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import java.net.HttpURLConnection
import java.net.URL

/** Everything shown for one place, saved so the widget and a failed refresh can show it. */
@Serializable
data class Snapshot(
    val forecast: Forecast,
    val placeName: String? = null,
    val alerts: List<WeatherAlert> = emptyList(),
    val airQuality: AirQuality? = null,
    val savedAt: Epoch = nowEpoch(),
    /** False when location was off and the fallback city is shown. */
    val realLocation: Boolean = true,
)

/** The station reading last shown per spot (~1 km), to steady the next one. */
object ObservationMemory {
    private val map = mutableMapOf<String, Observation>()
    fun key(c: Coordinate) = String.format(Locale.US, "%.2f,%.2f", c.latitude, c.longitude)
    @Synchronized fun last(c: Coordinate) = map[key(c)]
    @Synchronized fun remember(c: Coordinate, o: Observation) { map[key(c)] = o }
}

object RadarMemory {
    const val REUSE_SECONDS = 15 * 60.0
    private val map = mutableMapOf<String, RadarNow>()
    @Synchronized fun remember(c: Coordinate, r: RadarNow) { map[ObservationMemory.key(c)] = r }
    @Synchronized fun recent(c: Coordinate): RadarNow? =
        map[ObservationMemory.key(c)]?.takeIf { nowEpoch() - it.time < REUSE_SECONDS }
}

object SnapshotStore {
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }

    private fun file(context: Context, key: String?) = File(context.cacheDir, "forecast-${key ?: "current"}.json")

    fun save(context: Context, key: String?, s: Snapshot) {
        runCatching {
            val f = file(context, key)
            val tmp = File(f.path + ".tmp")
            tmp.writeText(json.encodeToString(Snapshot.serializer(), s))
            tmp.renameTo(f)
        }
    }

    /** The last good snapshot, if younger than `maxAge` seconds. */
    fun load(context: Context, key: String?, maxAge: kotlin.Double = 6 * 3600.0): Snapshot? = runCatching {
        val s = json.decodeFromString(Snapshot.serializer(), file(context, key).readText())
        if (nowEpoch() - s.forecast.fetchedAt < maxAge) s else null
    }.getOrNull()
}

/** The same fetch steps as the iPhone app, used by the app, widgets and background checks. */
object WeatherLoader {
    /** Sources that are a national weather service's own radar extrapolation (relay /v1/nowcast). */
    val NATIONAL_RADAR_SOURCES = com.khanweather.core.nationalRadarSources

    val forecastProvider = OpenMeteoProvider()

    fun observations(): ObservationProvider = ObservationSource.provider(Prefs.hyperlocal)

    suspend fun observation(target: Coordinate): Observation? {
        val provider = observations()
        val previous = ObservationMemory.last(target)
        return deadline(8.0) { runCatching { provider.observation(target) }.getOrNull() }?.smoothed(previous)
    }

    /**
     * Environment Canada's radar server often takes longer than the 6 s wait (4 Dec, 1:36 pm in
     * Milton: half its answers timed out), and a refresh that missed it dropped the light rain the one
     * before had shown. The last reading over the spot stays usable for [RadarMemory.REUSE_SECONDS].
     */
    suspend fun radar(target: Coordinate): RadarNow? {
        if (!ECCCRadarProvider.covers(target)) return null
        val fresh = deadline(6.0) { runCatching { ECCCRadarProvider().now(target) }.getOrNull() }
        if (fresh != null) RadarMemory.remember(target, fresh)
        return fresh ?: RadarMemory.recent(target)
    }

    suspend fun alerts(target: Coordinate): List<WeatherAlert>? =
        deadline(8.0) { runCatching { WorldAlertProvider().alerts(target) }.getOrNull() }

    // Capped like the rest, so a refresh ends (and the "Updating" note goes) within ~10 s.
    suspend fun airQuality(target: Coordinate, zone: String): AirQuality? =
        deadline(10.0) { runCatching { AirQualityProvider().airQuality(target, zone) }.getOrNull() }

    suspend fun normals(context: Context, target: Coordinate): ClimateNormals? =
        deadline(10.0) { runCatching { ClimateNormalsProvider(File(context.cacheDir, "normals")).normals(target) }.getOrNull() }

    /** Model forecast, re-weighted by the station reading when it's local, then the reading and radar on top. */
    private val relayJson = Json { ignoreUnknownKeys = true }

    @Serializable
    data class RelayNowcastSlot(
        val epoch: kotlin.Double,
        val precip_mmh: kotlin.Double = 0.0,
        val rain_mmh: kotlin.Double = 0.0,
        val snow_cmh: kotlin.Double = 0.0,
    )

    @Serializable
    data class RelayNowcast(val source: String? = null, val slots: List<RelayNowcastSlot> = emptyList()) {
        val hasEcho: Boolean get() = slots.any { maxOf(it.rain_mmh, it.snow_cmh, it.precip_mmh) > 0 }
        val isNationalRadar: Boolean get() = source in NATIONAL_RADAR_SOURCES
    }

    /**
     * Whether the app's own RainViewer radar-motion nowcast may stand in for [nc]: only where there is
     * no national radar answer. A clean ECCC / MET Norway radar means "dry", not "unknown" (3 Dec,
     * 9:21 pm in Milton: radar, gauges and every model dry, but RainViewer put two light-rain blips
     * into Next 2 hours under a dry hourly list). Same rule as iOS `RelayNowcast.motionMayReplace`.
     */
    fun motionMayReplace(nc: RelayNowcast?): Boolean {
        if (nc == null) return true
        if (nc.hasEcho) return false
        return !nc.isNationalRadar || nc.slots.isEmpty()
    }

    /**
     * The next 90 minutes or so of radar: Environment Canada's extrapolation from the relay, or,
     * where that's missing or shows no rain at all, the app's own radar-motion nowcast from
     * RainViewer frames (core RadarMotion, same as the iPhone app).
     */
    suspend fun radarNowcast(target: Coordinate, cold: Boolean = false): RelayNowcast? {
        val relay = relayNowcast(target, cold)
        if (!motionMayReplace(relay)) return relay
        val motion = deadline(10.0) { motionNowcast(target) }
        if (motion != null && motion.slots.any { it.rain_mmh > 0 }) return motion
        return relay
    }

    private fun httpBytes(u: String): ByteArray? {
        val conn = (URL(u).openConnection() as HttpURLConnection).apply { connectTimeout = 5000; readTimeout = 5000 }
        return try {
            if (conn.responseCode != 200) null else conn.inputStream.readBytes()
        } finally {
            conn.disconnect()
        }
    }

    @Serializable
    private data class RvFrame(val time: kotlin.Double, val path: String)
    @Serializable
    private data class RvRadar(val past: List<RvFrame> = emptyList())
    @Serializable
    private data class RvIndex(val host: String, val radar: RvRadar)

    private suspend fun motionNowcast(target: Coordinate): RelayNowcast? = withContext(Dispatchers.IO) {
        runCatching {
            val idx = relayJson.decodeFromString(RvIndex.serializer(),
                String(httpBytes("https://api.rainviewer.com/public/weather-maps.json") ?: return@runCatching null))
            val (oldT, newT) = RadarMotion.framePair(idx.radar.past.map { it.time }) ?: return@runCatching null
            if (nowEpoch() - newT > 1500) return@runCatching null
            val path = idx.radar.past.associate { it.time to it.path }
            val t = RadarMotion.tiles(target)
            val n = 1 shl RadarMotion.ZOOM
            fun grid(p: String): RadarMotion.Grid? {
                val tiles = mutableListOf<IntArray>()
                for (j in 0..1) for (i in 0..1) {
                    val x = ((t.tx + i) % n + n) % n
                    val y = t.ty + j
                    val px = IntArray(RadarMotion.TILE * RadarMotion.TILE)
                    if (y in 0 until n) {
                        val bytes = httpBytes("${idx.host}$p/${RadarMotion.TILE}/${RadarMotion.ZOOM}/$x/$y/2/0_0.png") ?: return null
                        val opts = android.graphics.BitmapFactory.Options().apply { inPremultiplied = false }
                        val bmp = android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts) ?: return null
                        if (bmp.width != RadarMotion.TILE || bmp.height != RadarMotion.TILE) return null
                        bmp.getPixels(px, 0, RadarMotion.TILE, 0, 0, RadarMotion.TILE, RadarMotion.TILE)
                    }
                    tiles += px
                }
                return RadarMotion.grid(tiles)
            }
            val old = grid(path.getValue(oldT)) ?: return@runCatching null
            val new = grid(path.getValue(newT)) ?: return@runCatching null
            // No echo anywhere in the tiles: likely no radar there, so "dry" would mean nothing.
            if (new.dbz.all { it.isNaN() }) return@runCatching null
            val slots = RadarMotion.nowcast(old, new, newT, (newT - oldT) / 60, t.x, t.y, RadarMotion.pixelKm(target))
            RelayNowcast(source = "rainviewer-motion", slots = slots.map { RelayNowcastSlot(it.epoch, it.rainMmh, it.rainMmh, it.snowCmh) })
        }.getOrNull()
    }

    private suspend fun relayNowcast(target: Coordinate, cold: Boolean = false): RelayNowcast? = deadline(6.0) {
        withContext(Dispatchers.IO) {
            runCatching {
                val u = String.format(
                    Locale.US,
                    "https://weather-relay.khanofmilton.ca/v1/nowcast?lat=%.4f&lon=%.4f&cold=%d",
                    target.latitude, target.longitude, if (cold) 1 else 0,
                )
                val conn = (URL(u).openConnection() as HttpURLConnection).apply {
                    connectTimeout = 5000; readTimeout = 5000
                }
                try {
                    if (conn.responseCode != 200) return@runCatching null
                    relayJson.decodeFromString(RelayNowcast.serializer(), conn.inputStream.bufferedReader().readText())
                } finally {
                    conn.disconnect()
                }
            }.getOrNull()
        }
    }

    /**
     * `radarNow` is the checked reading over the spot. When it is dry but the relay says it's coming
     * down right now, the relay is carrying an echo the check threw out (one bright pixel), so the
     * relay is ignored.
     */
    fun Forecast.applyingRadarNowcast(nc: RelayNowcast?, radarNow: RadarNow? = null, now: Epoch = nowEpoch()): Forecast {
        // Note what the models and the radar each say before they're merged (chips under Next 2 hours).
        val snowAir = snowAirNow
        var evidence = NowcastEvidence.models(minutely, now)
        val snowHere = snowReportsHere.isNotEmpty()
        val snowConfirmed = snowHere || (modelWetShareNow ?: 0.0) >= modelsWetDrizzleShare || evidence.modelFirstWet != null
        val snowFloor = snowEchoMinRate(current.humidity?.toDouble(), current.condition,
            snowHere, snowConfirmed, radarNow?.isSnowing == true)
        fun firstEcho(nc: RelayNowcast, from: Epoch): Epoch? = nc.slots
            .filter { it.epoch >= from - 300 && it.epoch < now + nowcastWindow }
            .sortedBy { it.epoch }
            .firstOrNull {
                // Same reach-the-ground rule as the merge below: dry air needs 1 mm/h of rain.
                val rh = current.humidity ?: 100.0
                val snow = snowAir && it.snow_cmh > 0
                val floor = if (snow) snowFloor else if (rh < 80.0) 1.0 else if (rh >= dampEchoHumidity) NowcastEvidence.echoFloor else 0.5
                maxOf(it.rain_mmh, it.snow_cmh, it.precip_mmh) >= floor
            }?.epoch
        if (nc != null && nc.slots.isNotEmpty()) evidence = evidence.copy(radarSource = nc.source ?: "Radar", radarFirstEcho = firstEcho(nc, now))
        val noted = copy(nowcastEvidence = evidence)
        if (nc == null || nc.slots.isEmpty() || minutely.isEmpty()) return noted
        if (radarNow != null && !radarNow.isPrecipitating) {
            val atFrame = nc.slots.filter { kotlin.math.abs(it.epoch - radarNow.time) <= 600.0 }
            if (atFrame.any { maxOf(it.rain_mmh, it.snow_cmh, it.precip_mmh) >= 0.5 }) {
                // The checked reading over the spot is dry, so the chip counts echoes from 10 minutes on.
                return noted.copy(nowcastEvidence = evidence.copy(radarFirstEcho = firstEcho(nc, now + 600)))
            }
        }
        val temp = current.temperature
        val rh = current.humidity ?: 100.0
        val startEpoch = minutely[0].time
        val nearRadarClean = nc.slots.filter { it.epoch >= startEpoch - 360.0 && it.epoch < startEpoch + 2700.0 }
            .all { it.precip_mmh <= 0.0 && it.rain_mmh <= 0.0 && it.snow_cmh <= 0.0 }
        // A clean radar alone vetoes the models' light rain only when nothing on the ground says it's
        // wet and the air isn't damp: drizzle falls below the radar beam (27 Nov, Milton).
        val groundWet = (observation?.rainLastHourMm ?: 0.0) >= 0.1 ||
            !observation?.nearbyWetStations.isNullOrEmpty() || observation?.nearbyDrizzleStation != null
        val radarSaysDry = nc.isNationalRadar &&
            !groundWet && rh < dampEchoHumidity
        val dryVeto = (observation?.gaugesSayDry == true || radarSaysDry) && temp > 1.0 && nearRadarClean
        val merged = minutely.map { slot ->
            if (dryVeto && slot.time < startEpoch + 2700.0 && slot.isMostlyRain && slot.precipitation < 0.5) {
                return@map PrecipitationSlot(slot.time, 0.0, 0.0, 0.0)
            }
            val matching = nc.slots.filter { it.epoch >= slot.time && it.epoch < slot.time + 900.0 }
            if (matching.isEmpty()) return@map slot
            // Same rain-or-snow call as the Now card: the relay's rain and snow are one echo read both ways.
            val typed = RadarNow(matching.maxOf { it.rain_mmh }, matching.maxOf { it.snow_cmh }, slot.time)
                .typed(temp, modelPrecipitationKind(slot.time), current.humidity, snowReportedNearby)
            val rainRate = typed.rainMmPerHour
            val snowRate = typed.snowCmPerHour
            val peakRate = maxOf(rainRate, snowRate)
            // Light echoes count in saturated air, where they're drizzle reaching the ground. Snow counts
            // from flurries up: it is snow because the air keeps it frozen.
            val minRate = if (snowRate > 0.0) {
                val modelsWet = (modelWetShare(slot.time) ?: 0.0) >= modelsWetDrizzleShare || evidence.modelFirstWet != null
                snowEchoMinRate(current.humidity?.toDouble(), current.condition,
                    snowHere, modelsWet, radarNow?.isSnowing == true)
            } else if (rh < 80.0) 1.0 else if (rh >= dampEchoHumidity) 0.2 else 0.50
            if (peakRate < minRate) return@map slot
            val rain = if (rainRate >= minRate) maxOf(slot.rain, maxOf(PrecipitationSlot.wetThreshold, rainRate / 4.0)) else slot.rain
            val snow = if (snowRate >= minRate) maxOf(slot.snowfall, maxOf(PrecipitationSlot.wetThreshold, snowRate / 4.0)) else slot.snowfall
            val total = maxOf(slot.precipitation, rain + snow)
            slot.copy(precipitation = total, rain = rain, snowfall = snow)
        }
        return noted.copy(minutely = merged)
    }


    @Serializable
    data class RelayWeights(
        val weights: Map<String, kotlin.Double> = emptyMap(),
        val weights_d1: Map<String, kotlin.Double>? = null,
        val weights_d3: Map<String, kotlin.Double>? = null,
        val diurnal_bias_3h: List<kotlin.Double>? = null,
        val elevation: kotlin.Double? = null,
    )

    @Serializable
    data class RelayGoogleHour(
        val epoch: kotlin.Double,
        val temp: kotlin.Double,
        val feels_like: kotlin.Double? = null,
        val dew_point: kotlin.Double? = null,
        val wind_kmh: kotlin.Double? = null,
        val gust_kmh: kotlin.Double? = null,
        val pop: kotlin.Double? = null,
        val precip_mm: kotlin.Double? = null,
        val snow_mm: kotlin.Double? = null,
    )

    @Serializable
    data class RelayGoogleHourly(val hours: List<RelayGoogleHour> = emptyList())

    @Serializable
    data class RelayMosmixHour(
        val epoch: kotlin.Double,
        val temp: kotlin.Double,
        val dew_point: kotlin.Double? = null,
        val wind_kmh: kotlin.Double? = null,
        val gust_kmh: kotlin.Double? = null,
        val precip_mm: kotlin.Double? = null,
    )

    @Serializable
    data class RelayMosmixHourly(
        val distance_km: kotlin.Double? = null,
        val hours: List<RelayMosmixHour> = emptyList(),
    )

    private class SupplementHour(
        val epoch: kotlin.Double,
        val temp: kotlin.Double,
        val dewPoint: kotlin.Double?,
        val windKmh: kotlin.Double?,
        val pop: kotlin.Double? = null,
        val precipMm: kotlin.Double? = null,
    )

    suspend fun googleHourly(target: Coordinate): RelayGoogleHourly? = deadline(3.0) {
        withContext(Dispatchers.IO) {
            runCatching {
                val u = String.format(
                    Locale.US,
                    "https://weather-relay.khanofmilton.ca/v1/google-hourly?lat=%.4f&lon=%.4f",
                    target.latitude, target.longitude,
                )
                val conn = (URL(u).openConnection() as HttpURLConnection).apply {
                    connectTimeout = 4000; readTimeout = 4000
                }
                try {
                    if (conn.responseCode != 200) return@runCatching null
                    relayJson.decodeFromString(RelayGoogleHourly.serializer(), conn.inputStream.bufferedReader().readText())
                } finally {
                    conn.disconnect()
                }
            }.getOrNull()
        }
    }

    suspend fun mosmixHourly(target: Coordinate): RelayMosmixHourly? = deadline(2.5) {
        withContext(Dispatchers.IO) {
            runCatching {
                val u = String.format(
                    Locale.US,
                    "https://weather-relay.khanofmilton.ca/v1/mosmix?lat=%.4f&lon=%.4f",
                    target.latitude, target.longitude,
                )
                val conn = (URL(u).openConnection() as HttpURLConnection).apply {
                    connectTimeout = 4000; readTimeout = 4000
                }
                try {
                    if (conn.responseCode != 200) return@runCatching null
                    relayJson.decodeFromString(RelayMosmixHourly.serializer(), conn.inputStream.bufferedReader().readText())
                } finally {
                    conn.disconnect()
                }
            }.getOrNull()
        }
    }

    /** Today's METARs around the spot, for rain or snow reported earlier today (core TodayReports). */
    suspend fun todayMetars(target: Coordinate): String? = deadline(6.0) { TodayReports.fetch(target) }

    /** Nearby airports' recorded highs, for today's high once the afternoon is over (core ObservedHigh). */
    suspend fun observedHigh(target: Coordinate): ObservedHighCorrection? =
        deadline(6.0) { ObservedHigh.correction(target) }

    /** The satellite's sunshine over this spot, by day where it's scored to help. */
    suspend fun satellite(target: Coordinate): SatelliteSky? =
        if (!SatelliteSkyProvider.covers(target)) null else deadline(6.0) { SatelliteSkyProvider().latest(target) }

    /** NOAA LAMP + GFS MOS for the nearest US airport within 16 km, straight from IEM (no key). */
    suspend fun noaaMos(target: Coordinate): NoaaMosForecast? {
        val (icao, km) = NoaaMos.nearest(target) ?: return null
        return deadline(3.0) {
            coroutineScope {
                val lamp = async { mosSeries(icao, "LAV") }
                val gfs = async { mosSeries(icao, "GFS") }
                val hours = NoaaMos.combine(lamp.await(), gfs.await(), System.currentTimeMillis() / 1000.0)
                if (hours.isEmpty()) null else NoaaMosForecast(icao, km, hours)
            }
        }
    }

    private suspend fun mosSeries(icao: String, model: String): Map<Long, kotlin.Double> = withContext(Dispatchers.IO) {
        runCatching {
            val conn = (URL(NoaaMos.url(icao, model)).openConnection() as HttpURLConnection).apply {
                connectTimeout = 4000; readTimeout = 4000
            }
            try {
                if (conn.responseCode != 200) emptyMap()
                else NoaaMos.parse(conn.inputStream.bufferedReader().readText())
            } finally {
                conn.disconnect()
            }
        }.getOrDefault(emptyMap())
    }

    /** Blends NOAA's station forecast in by lead band (35/30/25%), tapered by distance to the airport. */
    fun Forecast.applyingNoaaMos(mos: NoaaMosForecast?): Forecast {
        if (mos == null || mos.hours.isEmpty()) return this
        val taper = NoaaMos.taper(mos.distanceKm)
        if (taper <= 0.0) return this
        val now = current.time
        var out = this
        var from = kotlin.Double.NEGATIVE_INFINITY
        for ((upTo, bandWeight) in NoaaMos.bandWeights) {
            val to = now + upTo * 3600.0
            val items = mos.hours.filter { it.epoch > from && it.epoch <= to }
                .map { SupplementHour(it.epoch, it.temp, null, null) }
            from = to
            val w = bandWeight * taper
            if (w <= 0.005 || items.isEmpty()) continue
            out = out.applyingHourlySupplement(items, w, upTo)
        }
        return out
    }

    fun Forecast.applyingMosmixHourly(mx: RelayMosmixHourly?): Forecast {
        if (mx == null || mx.hours.isEmpty()) return this
        val dist = mx.distance_km ?: 0.0
        val weight = ModelBlend.mosmixWeight * maxOf(0.0, 1.0 - dist / 25.0)
        if (weight <= 0.005) return this
        val items = mx.hours.map { SupplementHour(it.epoch, it.temp, it.dew_point, it.wind_kmh, precipMm = it.precip_mm) }
        return applyingHourlySupplement(items, weight, ModelBlend.mosmixHorizonHours)
    }

    fun Forecast.applyingGoogleHourly(gh: RelayGoogleHourly?): Forecast {
        if (gh == null || gh.hours.isEmpty()) return this
        val items = gh.hours.map { SupplementHour(it.epoch, it.temp, it.dew_point, it.wind_kmh, pop = it.pop, precipMm = it.precip_mm) }
        return applyingHourlySupplement(items, ModelBlend.googleWeight, ModelBlend.googleHorizonHours, popWeight = 0.25)
    }

    private fun Forecast.applyingHourlySupplement(
        items: List<SupplementHour>,
        weight: kotlin.Double,
        horizonHours: kotlin.Double,
        popWeight: kotlin.Double = 0.0,
    ): Forecast {
        if (items.isEmpty() || hourly.isEmpty() || weight <= 0.0) return this
        val byHour = items.associateBy { kotlin.math.round(it.epoch / 3600.0).toLong() * 3600L }
        val baseWeight = 1.0 - weight
        val cutoff = current.time + horizonHours * 3600.0
        var changed = false
        val touchedHours = mutableSetOf<Long>()
        val copy = deepCopy()
        copy.hourly = hourly.map { hour ->
            if (hour.time > cutoff) return@map hour
            val g = byHour[kotlin.math.round(hour.time / 3600.0).toLong() * 3600L] ?: return@map hour
            val h = hour.copy()
            h.temperature = baseWeight * h.temperature + weight * g.temp
            val dp = h.dewPoint; val gdp = g.dewPoint
            if (dp != null && gdp != null) h.dewPoint = minOf(h.temperature, baseWeight * dp + weight * gdp)
            val w = h.windSpeed; val gw = g.windKmh
            if (w != null && gw != null) h.windSpeed = maxOf(0.0, baseWeight * w + weight * gw)
            if (popWeight > 0.0) {
                g.pop?.takeIf { it.isFinite() }?.let { gp ->
                    val pBase = h.precipitationProbability ?: gp
                    h.precipitationProbability = minOf(100.0, maxOf(0.0, ((1.0 - popWeight) * pBase + popWeight * gp).roundToInt().toDouble()))
                }
            }
            g.precipMm?.takeIf { it.isFinite() && it >= 0.0 }?.let { gmm ->
                val pBase = h.precipitation ?: 0.0
                val blendedMm = maxOf(0.0, baseWeight * pBase + weight * gmm)
                h.precipitation = blendedMm
                if ((h.snowfall ?: 0.0) <= 0.0 && h.temperature > 1.0) {
                    h.rain = blendedMm
                } else if (pBase > 0.0) {
                    val ratio = blendedMm / pBase
                    h.rain = h.rain?.let { maxOf(0.0, it * ratio) }
                    h.snowfall = h.snowfall?.let { maxOf(0.0, it * ratio) }
                }
            }
            if (popWeight > 0.0 || g.precipMm != null) {
                h.promoteLikelyPrecipitation()
            }
            touchedHours.add(hour.time.toLong())
            changed = true
            h
        }
        if (!changed) return this
        val hiAllow = if (extremesIncludePeak == true) ModelBlend.highAllowance else 0.0
        val loAllow = if (extremesIncludePeak == true) ModelBlend.lowAllowance else 0.0
        copy.daily = copy.daily.map { day ->
            val hrs = copy.hoursOn(day)
            if (hrs.size < 18) return@map day
            val touched = hrs.count { touchedHours.contains(it.time.toLong()) }
            if (touched == 0) return@map day
            val omShare = 1.0 - weight * (touched.toDouble() / hrs.size)
            val lift = day.phaseHighLift?.let { it * omShare }
            val drop = day.phaseLowDrop?.let { it * omShare }
            day.copy(
                phaseHighLift = lift,
                phaseLowDrop = drop,
                high = hrs.maxOf { it.temperature } + (lift ?: 0.0) + hiAllow,
                low = hrs.minOf { it.temperature } - (drop ?: 0.0) - loAllow,
            )
        }
        if (current.time <= cutoff) {
            interpolatedSupplement(items, current.time)?.let { (gTemp, gWind) ->
                copy.current.temperature = baseWeight * copy.current.temperature + weight * gTemp
                val w = copy.current.windSpeed
                if (w != null && gWind != null) {
                    copy.current.windSpeed = maxOf(0.0, baseWeight * w + weight * gWind)
                }
            }
        }
        return copy.withStandardFeelsLike()
    }

    private fun interpolatedSupplement(hours: List<SupplementHour>, time: Epoch): Pair<kotlin.Double, kotlin.Double?>? {
        val sorted = hours.sortedBy { it.epoch }
        val first = sorted.firstOrNull() ?: return null
        val last = sorted.last()
        if (time < first.epoch - 1800.0 || time > last.epoch + 1800.0) return null
        if (time <= first.epoch) return first.temp to first.windKmh
        if (time >= last.epoch) return last.temp to last.windKmh
        val afterIdx = sorted.indexOfFirst { it.epoch >= time }
        if (afterIdx <= 0) return first.temp to first.windKmh
        val a = sorted[afterIdx - 1]; val b = sorted[afterIdx]
        val span = b.epoch - a.epoch
        val f = if (span > 0) (time - a.epoch) / span else 0.0
        val t = a.temp + (b.temp - a.temp) * f
        val w = if (a.windKmh != null && b.windKmh != null) a.windKmh + (b.windKmh - a.windKmh) * f else a.windKmh ?: b.windKmh
        return t to w
    }

    /** What the relay learned at this place (and tells it the place is in use). Registered with ModelBlend. */
    suspend fun learned(target: Coordinate): LearnedCorrections? = deadline(3.0) {
        withContext(Dispatchers.IO) {
            runCatching {
                val u = String.format(Locale.US, "https://weather-relay.khanofmilton.ca/v1/learned?lat=%.2f&lon=%.2f",
                    target.latitude, target.longitude)
                val conn = (URL(u).openConnection() as HttpURLConnection).apply { connectTimeout = 4000; readTimeout = 4000 }
                try {
                    if (conn.responseCode != 200) return@runCatching null
                    relayJson.decodeFromString(LearnedCorrections.serializer(), conn.inputStream.bufferedReader().readText())
                        .also { ModelBlend.setLearned(it, target) }
                } finally {
                    conn.disconnect()
                }
            }.getOrNull()
        }
    }

    /** Regional weights and diurnal bias, with what the relay learned here fetched alongside. */
    suspend fun regionalWeights(target: Coordinate): Map<String, kotlin.Double>? = coroutineScope {
        val learnedHere = async { learned(target) }
        val w = regionalWeightsOnly(target)
        learnedHere.await()
        w
    }

    private suspend fun regionalWeightsOnly(target: Coordinate): Map<String, kotlin.Double>? = deadline(3.0) {
        withContext(Dispatchers.IO) {
            runCatching {
                val u = String.format(
                    Locale.US,
                    "https://weather-relay.khanofmilton.ca/v1/weights?lat=%.2f&lon=%.2f",
                    target.latitude, target.longitude,
                )
                val conn = (URL(u).openConnection() as HttpURLConnection).apply {
                    connectTimeout = 4000; readTimeout = 4000
                }
                try {
                    if (conn.responseCode != 200) return@runCatching null
                    val decoded = relayJson.decodeFromString(RelayWeights.serializer(), conn.inputStream.bufferedReader().readText())
                    decoded.elevation?.let { ModelBlend.setTargetElevation(it, target) }
                    decoded.diurnal_bias_3h?.takeIf { it.size == 8 }?.let { ModelBlend.setDiurnalBias(it, target) }
                    val w = decoded.weights
                    if (w.isNotEmpty()) w.also { ModelBlend.setRegionalWeights(it, target, decoded.weights_d1, decoded.weights_d3) } else null
                } finally {
                    conn.disconnect()
                }
            }.getOrNull()
        }
    }

    fun Forecast.calibratingEnsemblePop(): Forecast {
        // What the relay learned here: how often it really rained when the chance said it might
        // (1 unless proven on the last 14 days). Applied to hourly and daily alike, before the rest.
        val learned = ModelBlend.learnedPopFactor(location)
        fun scaled(p: kotlin.Double?): kotlin.Double? = if (p == null || learned == 1.0) p else minOf(100.0, (p * learned).roundToInt().toDouble())
        val days0 = if (learned == 1.0) daily else daily.map { it.copy(precipitationProbability = scaled(it.precipitationProbability)) }
        val calHours = hourly.map { h0 ->
            val h = if (learned == 1.0) h0 else h0.copy(precipitationProbability = scaled(h0.precipitationProbability))
            val n = h.modelCount; val w = h.modelsWet; val raw = h.precipitationProbability
            val out = if (n != null && n == 3 && w != null && raw != null) {
                val ens = (w.toDouble() / n.toDouble()) * 100.0
                h.copy(precipitationProbability = (0.6 * raw + 0.4 * ens).roundToInt().toDouble())
            } else h.copy()
            out.apply { promoteLikelyPrecipitation() }
        }
        val calendar = cal
        val calDays = days0.map { d ->
            val dayHours = calHours.filter { calendar.isSameDay(it.time, d.date) }
            val ensMax = if (dayHours.size >= 6) dayHours.mapNotNull { it.precipitationProbability }.maxOrNull() else null
            var pop = if (ensMax != null && d.precipitationProbability != null) {
                (0.5 * d.precipitationProbability!! + 0.5 * ensMax).roundToInt().toDouble()
            } else d.precipitationProbability
            val totalMm = (d.rainSum ?: 0.0) + (d.snowfallSum ?: 0.0)
            if (totalMm >= 10.0 && pop != null) pop = maxOf(pop, 65.0)
            else if (totalMm >= 5.0 && d.condition.isPrecipitation && pop != null) pop = maxOf(pop, 50.0)
            else if (totalMm >= 1.0 && d.condition.isPrecipitation && pop != null) pop = maxOf(pop, 40.0)
            else if (totalMm < 0.5 && !d.condition.isPrecipitation && pop != null && pop > 25.0) pop = 25.0
            val downgraded = (pop ?: 0.0) < 30.0 && totalMm < 1.0 && d.condition.isPrecipitation
            val cond = if (downgraded) WeatherCondition.overcast else d.condition
            d.copy(precipitationProbability = pop, condition = cond, summary = if (downgraded) null else d.summary)
        }
        // Then the ensembles' share goes into the hourly chance; after the days on purpose (days
        // scored worse with it). See ModelBlend.ensembleChanceModels.
        return copy(hourly = ModelBlend.applyingEnsembleChance(calHours), daily = calDays)
    }

    @Serializable
    data class RelayBundle(
        val weights: RelayWeights? = null,
        val learned: LearnedCorrections? = null,
        val nowcast: RelayNowcast? = null,
        val google_hourly: RelayGoogleHourly? = null,
        val mosmix: RelayMosmixHourly? = null,
        val reports: ReportsListing? = null,
    ) {
        @Serializable
        data class ReportsListing(val reports: List<ReportWire> = emptyList())

        fun parsedReports(): List<ConditionReport>? = reports?.reports?.mapNotNull { it.report() }
    }

    data class LoadedBundle(
        val weights: Map<String, Double>?,
        val nowcast: RelayNowcast?,
        val googleHourly: RelayGoogleHourly?,
        val mosmixHourly: RelayMosmixHourly?,
        val reports: List<ConditionReport>?,
    )

    /**
     * Everything the relay adds for a spot. One `/v1/bundle` call when the relay has it; any part
     * it doesn't bring back readable (or the whole call, if it fails or is slow) is asked for from
     * its own endpoint instead, so one bad or missing part never costs the others. RainViewer's
     * radar motion gets its own short limit. Each stage is capped so the whole fits about 6 s.
     */
    suspend fun bundle(
        target: Coordinate,
        cold: Boolean = false,
        allowRadarMotion: Boolean = true,
        cacheDir: File? = null,
    ): LoadedBundle? = coroutineScope {
        val text = deadline(BUNDLE_SECONDS) {
            withContext(Dispatchers.IO) {
                runCatching {
                    val u = String.format(
                        Locale.US,
                        "https://weather-relay.khanofmilton.ca/v1/bundle?lat=%.4f&lon=%.4f&cold=%d&netatmo=0",
                        target.latitude, target.longitude, if (cold) 1 else 0,
                    )
                    val conn = (URL(u).openConnection() as HttpURLConnection).apply {
                        connectTimeout = 3000; readTimeout = 3000
                    }
                    try {
                        if (conn.responseCode != 200) null else conn.inputStream.bufferedReader().readText()
                    } finally {
                        conn.disconnect()
                    }
                }.getOrNull()
            }
        }
        val parsed = text?.let { parseBundle(it) }
        val raw = parsed?.first ?: RelayBundle()
        val failed = parsed?.second ?: BundlePart.entries.toSet()

        raw.weights?.let { w ->
            w.elevation?.let { ModelBlend.setTargetElevation(it, target) }
            w.diurnal_bias_3h?.takeIf { it.size == 8 }?.let { ModelBlend.setDiurnalBias(it, target) }
            if (w.weights.isNotEmpty()) ModelBlend.setRegionalWeights(w.weights, target, w.weights_d1, w.weights_d3)
        }
        raw.learned?.let { ModelBlend.setLearned(it, target) }
        cacheDir?.let { ModelBlend.saveCachedState(it) }

        // Parts to ask for one by one, alongside the radar-motion check.
        val weightsTask = async { if (BundlePart.WEIGHTS in failed) deadline(PART_SECONDS) { regionalWeights(target) } else null }
        val nowcastTask = async { if (BundlePart.NOWCAST in failed) deadline(PART_SECONDS) { relayNowcast(target, cold) } else null }
        val googleTask = async { if (BundlePart.GOOGLE in failed) deadline(PART_SECONDS) { googleHourly(target) } else null }
        val mosmixTask = async { if (BundlePart.MOSMIX in failed) deadline(PART_SECONDS) { mosmixHourly(target) } else null }
        val reportsTask = async { if (BundlePart.REPORTS in failed) deadline(PART_SECONDS) { Reports.nearby(target) } else null }
        // RainViewer motion only fills in where there's no national radar answer (motionMayReplace).
        val motionWanted = allowRadarMotion && (BundlePart.NOWCAST in failed || motionMayReplace(raw.nowcast))
        val motionTask = async { if (motionWanted) deadline(PART_SECONDS) { motionNowcast(target) } else null }

        val weights = raw.weights?.weights?.takeIf { it.isNotEmpty() } ?: weightsTask.await()
        var nc = raw.nowcast ?: nowcastTask.await()
        val google = raw.google_hourly ?: googleTask.await()
        val mosmix = raw.mosmix ?: mosmixTask.await()
        val reports = raw.parsedReports() ?: reportsTask.await()
        val motion = motionTask.await()
        if (motionMayReplace(nc) && motion != null && motion.slots.any { it.rain_mmh > 0 }) nc = motion
        if (weights == null && nc == null && google == null && mosmix == null && reports == null && raw.learned == null) {
            return@coroutineScope null
        }
        LoadedBundle(weights = weights, nowcast = nc, googleHourly = google, mosmixHourly = mosmix, reports = reports)
    }

    private const val BUNDLE_SECONDS = 3.0
    private const val PART_SECONDS = 2.5

    enum class BundlePart { WEIGHTS, NOWCAST, GOOGLE, MOSMIX, REPORTS }

    /**
     * Reads `/v1/bundle` part by part. A part the relay sent but the app can't read is listed as
     * failed (to be fetched on its own); a part left out or sent as null is just absent.
     */
    fun parseBundle(text: String): Pair<RelayBundle, Set<BundlePart>>? {
        val obj = runCatching { relayJson.parseToJsonElement(text) as? kotlinx.serialization.json.JsonObject }.getOrNull()
            ?: return null
        val failed = mutableSetOf<BundlePart>()
        fun <T> part(key: String, ser: kotlinx.serialization.KSerializer<T>, which: BundlePart?): T? {
            val el = obj[key] ?: return null
            if (el is kotlinx.serialization.json.JsonNull) return null
            return runCatching { relayJson.decodeFromJsonElement(ser, el) }.getOrElse {
                which?.let { failed.add(it) }
                null
            }
        }
        val bundle = RelayBundle(
            weights = part("weights", RelayWeights.serializer(), BundlePart.WEIGHTS),
            learned = part("learned", LearnedCorrections.serializer(), null),
            nowcast = part("nowcast", RelayNowcast.serializer(), BundlePart.NOWCAST),
            google_hourly = part("google_hourly", RelayGoogleHourly.serializer(), BundlePart.GOOGLE),
            mosmix = part("mosmix", RelayMosmixHourly.serializer(), BundlePart.MOSMIX),
            reports = part("reports", RelayBundle.ReportsListing.serializer(), BundlePart.REPORTS),
        )
        return bundle to failed
    }

    suspend fun full(target: Coordinate, observed: Observation?, radar: RadarNow?, cacheDir: File? = null): Forecast = coroutineScope {
        cacheDir?.let { ModelBlend.loadCachedState(it) }
        val knownTemp = observed?.temperature ?: ObservationMemory.last(target)?.temperature
        val likelyCold = knownTemp?.let { it <= 4.0 } ?: (kotlin.math.abs(target.latitude) >= 35.0)
        val bundleTask = async { bundle(target, cold = likelyCold, cacheDir = cacheDir) }
        val noaaMosTask = async { noaaMos(target) }
        val observedHighTask = async { observedHigh(target) }
        val satelliteTask = async { satellite(target) }
        val base = forecastProvider.forecast(target, regionalWeights = { bundleTask.await()?.weights }) { observed?.blendAnchor }
        observed?.let { ObservationMemory.remember(target, it) }
        val b = bundleTask.await()
        val reports = b?.reports?.let { ConditionReport.merged(Reports.mine(), it) } ?: Reports.mine()
        base.applyingMosmixHourly(b?.mosmixHourly)
            .applyingNoaaMos(noaaMosTask.await())
            .applyingGoogleHourly(b?.googleHourly)
            .applying(observed)
            .applyingRadar(radar)
            .applyingRadarNowcast(b?.nowcast, radar)
            .markingRadarNoReading(radarGaveNoReading(ECCCRadarProvider.covers(target), checkDone = true, relayDone = true,
                check = radar, relayHasFrames = !b?.nowcast?.slots.isNullOrEmpty()))
            .calibratingEnsemblePop()
            .agreeingNowWithNowcast()
            .applyingSatelliteSky(satelliteTask.await())
            .applyingReports(reports)
            .applyingObservedHigh(observedHighTask.await())
    }

    @Serializable
    data class RelayHazards(
        val generated: kotlin.Double? = null,
        val lightning: Lightning? = null,
        val hail: Hail? = null,
        val road: Road? = null,
    ) {
        @Serializable
        data class Lightning(val count: Int = 0, val distance_km: kotlin.Double? = null, val bearing: String? = null)
        @Serializable
        data class Hail(val distance_km: kotlin.Double? = null, val bearing: String? = null, val max_size_mm: kotlin.Double? = null)
        @Serializable
        data class Road(val surface: String? = null, val ice_mm: kotlin.Double? = null, val snow_mm: kotlin.Double? = null)
        data class Banner(val id: String, val kind: String, val text: String)

        fun banners(): List<Banner> {
            val out = mutableListOf<Banner>()
            lightning?.takeIf { it.count > 0 }?.let { l ->
                val dist = l.distance_km?.let { WeatherFormat.roughDistance(it) } ?: "nearby"
                val dir = l.bearing?.let { " $it" } ?: ""
                val plural = if (l.count == 1) "" else "s"
                out += Banner("lightning", "lightning", "Lightning $dist$dir (${l.count} recent strike$plural).")
            }
            hail?.let { h ->
                val dist = h.distance_km?.let { WeatherFormat.roughDistance(it) } ?: "nearby"
                val dir = h.bearing?.let { " $it" } ?: ""
                val size = if ((h.max_size_mm ?: 0.0) > 0.0) " (up to ${h.max_size_mm!!.roundToInt()} mm)" else ""
                out += Banner("hail", "hail", "Hail threat $dist$dir$size.")
            }
            road?.let { r ->
                val ice = r.ice_mm ?: 0.0
                val snow = r.snow_mm ?: 0.0
                val surf = (r.surface ?: "").lowercase()
                val wintry = ice >= 0.1 || snow >= 1.0 || listOf("ice", "snow", "slush", "freez").any { it in surf }
                if (wintry) {
                    val label = r.surface?.replaceFirstChar { it.uppercase() } ?: "Wintry roads"
                    val detail = when {
                        ice >= 0.1 -> String.format(Locale.US, " (%.1f mm ice)", ice)
                        snow >= 1.0 -> String.format(Locale.US, " (%.0f mm snow)", snow)
                        else -> ""
                    }
                    out += Banner("road", "road", "Roads: $label$detail.")
                }
            }
            return out
        }
    }

    @Serializable
    data class RelayConsensus(
        val generated: kotlin.Double? = null,
        val sources: List<Source> = emptyList(),
        val mean_temperature: kotlin.Double? = null,
    ) {
        @Serializable
        data class Source(
            val provider: String,
            val temperature: kotlin.Double,
            val feels_like: kotlin.Double? = null,
            val humidity: kotlin.Double? = null,
            val wind_kmh: kotlin.Double? = null,
            val high: kotlin.Double? = null,
            val low: kotlin.Double? = null,
            val condition: String? = null,
        )
    }

    suspend fun relayHazards(target: Coordinate, storms: Boolean, cold: Boolean): RelayHazards? {
        if (!storms && !cold) return null
        return deadline(6.0) {
            withContext(Dispatchers.IO) {
                runCatching {
                    val u = String.format(
                        Locale.US,
                        "https://weather-relay.khanofmilton.ca/v1/hazards?lat=%.4f&lon=%.4f&storms=%d&cold=%d",
                        target.latitude, target.longitude, if (storms) 1 else 0, if (cold) 1 else 0,
                    )
                    val conn = (URL(u).openConnection() as HttpURLConnection).apply {
                        connectTimeout = 5000; readTimeout = 5000
                    }
                    try {
                        if (conn.responseCode != 200) return@runCatching null
                        relayJson.decodeFromString(RelayHazards.serializer(), conn.inputStream.bufferedReader().readText())
                    } finally {
                        conn.disconnect()
                    }
                }.getOrNull()
            }
        }
    }

    suspend fun relayConsensus(target: Coordinate): RelayConsensus? = deadline(8.0) {
        withContext(Dispatchers.IO) {
            runCatching {
                val u = String.format(
                    Locale.US,
                    "https://weather-relay.khanofmilton.ca/v1/consensus?lat=%.4f&lon=%.4f",
                    target.latitude, target.longitude,
                )
                val conn = (URL(u).openConnection() as HttpURLConnection).apply {
                    connectTimeout = 6000; readTimeout = 6000
                }
                try {
                    if (conn.responseCode != 200) return@runCatching null
                    relayJson.decodeFromString(RelayConsensus.serializer(), conn.inputStream.bufferedReader().readText())
                } finally {
                    conn.disconnect()
                }
            }.getOrNull()
        }
    }

    suspend fun fetchTravel(
        originLat: Double,
        originLon: Double,
        destLat: Double,
        destLon: Double,
        viaLat: Double? = null,
        viaLon: Double? = null,
        departEpoch: Double? = null,
        compare: Boolean = true,
    ): TravelWeatherReport? = deadline(15.0) {
        withContext(Dispatchers.IO) {
            runCatching {
                val base = String.format(
                    Locale.US,
                    "https://weather-relay.khanofmilton.ca/v1/travel?o_lat=%.5f&o_lon=%.5f&d_lat=%.5f&d_lon=%.5f&compare=%d",
                    originLat, originLon, destLat, destLon, if (compare) 1 else 0,
                )
                val withVia = if (viaLat != null && viaLon != null) {
                    base + String.format(Locale.US, "&v_lat=%.5f&v_lon=%.5f", viaLat, viaLon)
                } else base
                val u = if (departEpoch != null) "$withVia&depart=${departEpoch.toLong()}" else withVia
                val conn = (URL(u).openConnection() as HttpURLConnection).apply {
                    connectTimeout = 10000; readTimeout = 15000
                }
                try {
                    if (conn.responseCode != 200) return@runCatching null
                    relayJson.decodeFromString(TravelWeatherReport.serializer(), conn.inputStream.bufferedReader().readText())
                } finally {
                    conn.disconnect()
                }
            }.getOrNull()
        }
    }
}

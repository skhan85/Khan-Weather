package com.khanweather.core

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.contentOrNull
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/**
 * Today's high, once the afternoon is over, corrected by how far off the models were at nearby
 * airports that recorded it. Same as the iPhone app's ObservedHigh.swift (see there for the
 * scoring: tools/score_dayhigh.py, 130 airports worldwide, MAE 0.96 -> 0.78°, better in every region).
 *
 *     high = forecast high + Σ w·k(d)·(recorded high − models' high there) / Σ w,   w = 1/d²
 */
data class ObservedHighCorrection(val delta: Double, val windowEnd: Epoch, val airports: List<Airport>) {
    data class Airport(val icao: String, val distanceKm: Double, val recorded: Double, val forecast: Double)
}

object ObservedHigh {
    /** Share of an airport's error taken, by its distance (km), fitted on all regions. */
    val bandK: List<Pair<Double, Double>> = listOf(20.0 to 0.7, 35.0 to 0.55, 50.0 to 0.45, 80.0 to 0.25)
    const val maxKm = 80.0
    val windowHours = 10..18
    val models = listOf("gfs_seamless", "ecmwf_ifs025", "ecmwf_aifs025_single", "icon_seamless",
        "ukmo_seamless", "gem_seamless")
    const val maxAirports = 6
    const val maxDelta = 4.0
    const val hourSlack = 20 * 60.0

    fun k(distanceKm: Double): Double = bandK.firstOrNull { distanceKm < it.first }?.second ?: 0.0

    /** The window's hours (UTC epochs, rounded to the hour) for the local solar day holding `now`. */
    fun windowEpochs(now: Epoch, longitude: Double): List<Double> {
        val shift = longitude / 15 * 3600
        val dayStart = floor((now + shift) / 86400) * 86400
        return windowHours.map { h -> ((dayStart + h * 3600 - shift) / 3600).rnd() * 3600 }
    }

    fun isReady(now: Epoch, longitude: Double): Boolean =
        now >= windowEpochs(now, longitude).last() + hourSlack + 300

    fun delta(airports: List<Pair<Double, Double>>): Double? {
        val use = airports.filter { it.first < maxKm }
        if (use.isEmpty()) return null
        val w = use.map { 1 / Math.pow(max(it.first, 1.0), 2.0) }
        val d = w.zip(use).sumOf { (wi, a) -> wi * k(a.first) * a.second } / w.sum()
        return min(maxDelta, max(-maxDelta, d))
    }

    data class MetarStation(val icao: String, val coordinate: Coordinate, val reports: List<Pair<Double, Double>>)

    private fun num(e: JsonElement?): Double? = (e as? JsonPrimitive)?.doubleOrNull

    fun parseMetars(text: String): List<MetarStation> {
        val list = runCatching { Json.parseToJsonElement(text) as JsonArray }.getOrNull() ?: return emptyList()
        val by = LinkedHashMap<String, Triple<Coordinate, MutableList<Pair<Double, Double>>, Unit>>()
        for (e in list) {
            val o = e as? JsonObject ?: continue
            val id = (o["icaoId"] as? JsonPrimitive)?.contentOrNull ?: continue
            val lat = num(o["lat"]) ?: continue
            val lon = num(o["lon"]) ?: continue
            val t = num(o["obsTime"]) ?: continue
            val temp = num(o["temp"]) ?: continue
            if (temp <= -70 || temp >= 60) continue
            by.getOrPut(id) { Triple(Coordinate(lat, lon), mutableListOf(), Unit) }.second.add(t to temp)
        }
        return by.map { (id, v) -> MetarStation(id, v.first, v.second) }
    }

    /** The warmest window hour from the report nearest each hour; null unless every hour has one. */
    fun recordedHigh(reports: List<Pair<Double, Double>>, window: List<Double>): Double? {
        val vals = window.map { h ->
            reports.filter { abs(it.first - h) <= hourSlack }.minByOrNull { abs(it.first - h) }?.second ?: return null
        }
        return vals.maxOrNull()
    }

    /** Per location, the mean of the models at each hour where at least four have a value. */
    fun parseModelMeans(text: String): List<Map<Double, Double>> {
        val root = runCatching { Json.parseToJsonElement(text) }.getOrNull() ?: return emptyList()
        val items = when (root) {
            is JsonArray -> root.mapNotNull { it as? JsonObject }
            is JsonObject -> listOf(root)
            else -> return emptyList()
        }
        return items.map { item ->
            val hourly = item["hourly"] as? JsonObject ?: return@map emptyMap()
            val times = hourly["time"] as? JsonArray ?: return@map emptyMap()
            val series = models.mapNotNull { hourly["temperature_2m_$it"] as? JsonArray }
            val out = HashMap<Double, Double>()
            times.forEachIndexed { i, t ->
                val epoch = num(t) ?: return@forEachIndexed
                val v = series.mapNotNull { s -> if (i < s.size) num(s[i]) else null }
                if (v.size >= 4) out[epoch] = v.sum() / v.size
            }
            out
        }
    }

    fun metarUrl(c: Coordinate, now: Epoch): String {
        val window = windowEpochs(now, c.longitude)
        val dLat = maxKm / 111
        val dLon = dLat / max(0.2, cos(Math.toRadians(c.latitude)))
        val bbox = listOf(c.latitude - dLat, c.longitude - dLon, c.latitude + dLat, c.longitude + dLon)
            .joinToString(",") { "%.3f".format(java.util.Locale.US, it) }
        val hours = min(30, ceil((now - window[0]) / 3600).toInt() + 1)
        return "https://aviationweather.gov/api/data/metar?bbox=$bbox&hours=$hours&format=json"
    }

    fun modelsUrl(points: List<Coordinate>): String {
        val la = points.joinToString(",") { "%.4f".format(java.util.Locale.US, it.latitude) }
        val lo = points.joinToString(",") { "%.4f".format(java.util.Locale.US, it.longitude) }
        return "https://api.open-meteo.com/v1/forecast?latitude=$la&longitude=$lo&hourly=temperature_2m" +
            "&models=${models.joinToString(",")}&past_days=1&forecast_days=1&timezone=GMT&timeformat=unixtime"
    }

    /** Fetches nearby airports' METARs and the models' high there; null before the window is done. */
    suspend fun correction(c: Coordinate, now: Epoch = nowEpoch(), loader: HttpLoader = defaultLoader): ObservedHighCorrection? {
        if (!isReady(now, c.longitude)) return null
        val window = windowEpochs(now, c.longitude)
        val metars = runCatching { String(loader.get(metarUrl(c, now), null, 8000)) }.getOrNull() ?: return null
        val stations = parseMetars(metars).mapNotNull { s ->
            val d = distanceKm(c, s.coordinate)
            if (d >= maxKm) return@mapNotNull null
            val hi = recordedHigh(s.reports, window) ?: return@mapNotNull null
            Triple(s, d, hi)
        }.sortedBy { it.second }.take(maxAirports)
        if (stations.isEmpty()) return null
        val text = runCatching { String(loader.get(modelsUrl(stations.map { it.first.coordinate }), null, 8000)) }.getOrNull()
            ?: return null
        val means = parseModelMeans(text)
        if (means.size != stations.size) return null
        val airports = stations.mapIndexedNotNull { i, (s, d, hi) ->
            val v = window.mapNotNull { means[i][it] }
            if (v.size != window.size) null else ObservedHighCorrection.Airport(s.icao, d, hi, v.max())
        }
        val delta = delta(airports.map { it.distanceKm to (it.recorded - it.forecast) }) ?: return null
        return ObservedHighCorrection(delta, window.last(), airports)
    }
}

/**
 * Today's high, after the afternoon, moved by [correction]. Today's past hours are capped at the new
 * high so the day screen never peaks above it. Never below "now". Same as iOS `applyingObservedHigh`.
 */
fun Forecast.applyingObservedHigh(correction: ObservedHighCorrection?): Forecast {
    if (correction == null || abs(correction.delta) < 0.05) return this
    val calendar = Cal(timeZoneIdentifier)
    val i = daily.indexOfFirst { calendar.isSameDay(it.date, correction.windowEnd) }
    if (i < 0 || !calendar.isSameDay(current.time, correction.windowEnd)) return this
    val old = daily[i]
    val high = max(old.high + correction.delta, current.temperature)
    val shift = high - old.high
    val newDaily = daily.toMutableList()
    newDaily[i] = old.copy(high = high, feelsLikeHigh = old.feelsLikeHigh?.plus(shift))
    val newHourly = if (shift < 0) hourly.map { h ->
        if (!calendar.isSameDay(h.time, correction.windowEnd) || h.time > current.time || h.temperature <= high) h
        else {
            val cut = h.temperature - high
            h.copy(temperature = high, feelsLike = h.feelsLike?.minus(cut))
        }
    } else hourly
    return copy(daily = newDaily, hourly = newHourly)
}

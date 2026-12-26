package com.khanweather.core

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlin.math.cos
import kotlin.math.max

/**
 * Rain or snow that two or more airports around the spot reported earlier today, for today's row when
 * the app never saw it. Same rule and scoring as iOS `TodayReports` (tools/score_today_wet.py: 97%
 * right when it fires, snow 96%; one airport alone never counts).
 */
@Serializable
data class ReportedToday(
    val day: String,
    val condition: WeatherCondition,
    val stations: List<String>,
)

object TodayReports {
    const val maxKm = 40.0
    const val minStations = 2
    const val minHours = 2

    private fun isWet(wx: String) = listOf("DZ", "RA", "SN", "SG", "PL", "UP").any { it in wx }
    private fun isSnow(wx: String) = listOf("SN", "SG", "PL").any { it in wx } && listOf("RA", "DZ").none { it in wx }

    fun evaluate(text: String, c: Coordinate, cal: Cal, now: Epoch): ReportedToday? {
        val list = runCatching { Json.parseToJsonElement(text) as JsonArray }.getOrNull() ?: return null
        val start = cal.startOfDay(now)
        val wet = HashMap<String, MutableSet<Int>>()
        val snow = HashMap<String, MutableSet<Int>>()
        val km = HashMap<String, Double>()
        for (e in list) {
            val o = e as? JsonObject ?: continue
            val id = (o["icaoId"] as? JsonPrimitive)?.contentOrNull ?: continue
            val lat = (o["lat"] as? JsonPrimitive)?.doubleOrNull ?: continue
            val lon = (o["lon"] as? JsonPrimitive)?.doubleOrNull ?: continue
            val t = (o["obsTime"] as? JsonPrimitive)?.doubleOrNull ?: continue
            if (t < start || t > now + 600) continue
            val d = distanceKm(c, Coordinate(lat, lon))
            if (d > maxKm) continue
            km[id] = d
            val wx = ((o["wxString"] as? JsonPrimitive)?.contentOrNull ?: "").uppercase()
            if (!isWet(wx)) continue
            val hour = ((t - start) / 3600).toInt()
            wet.getOrPut(id) { mutableSetOf() } += hour
            if (isSnow(wx)) snow.getOrPut(id) { mutableSetOf() } += hour
        }
        val reporting = wet.filter { it.value.size >= minHours }.keys.sortedBy { km[it] ?: 0.0 }
        if (reporting.size < minStations) return null
        val wetHours = reporting.sumOf { wet[it]?.size ?: 0 }
        val snowHours = reporting.sumOf { snow[it]?.size ?: 0 }
        return ReportedToday(
            FellToday.dayKey(now, cal),
            if (snowHours * 2 >= wetHours) WeatherCondition.snowShowers else WeatherCondition.rainShowers,
            reporting,
        )
    }

    /** The last 26 hours of METARs around `c`: enough for any local day so far. */
    fun url(c: Coordinate): String {
        val dLat = maxKm / 111
        val dLon = dLat / max(0.2, cos(Math.toRadians(c.latitude)))
        val bbox = listOf(c.latitude - dLat, c.longitude - dLon, c.latitude + dLat, c.longitude + dLon)
            .joinToString(",") { "%.3f".format(java.util.Locale.US, it) }
        return "https://aviationweather.gov/api/data/metar?bbox=$bbox&hours=26&format=json"
    }

    suspend fun fetch(c: Coordinate, loader: HttpLoader = defaultLoader): String? =
        runCatching { String(loader.get(url(c), null, 8000)) }.getOrNull()
}

/** This forecast with airports' reports of rain or snow earlier today (`TodayReports`). */
fun Forecast.applyingReportedToday(r: ReportedToday?): Forecast = if (r == null) this else copy(reportedToday = r)

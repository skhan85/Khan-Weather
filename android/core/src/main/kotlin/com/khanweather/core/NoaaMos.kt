package com.khanweather.core

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import java.time.Instant

/**
 * NOAA's station forecasts for the nearest US airport: LAMP (hourly, to 25 h) and then GFS MOS
 * (every 3 hours, filled in hour by hour) out to 72 h. Same numbers as the iOS app's NoaaMos.swift:
 * blended at 35% today, 30% tomorrow and 25% the day after, full weight within 8 km of the
 * airport, fading to nothing at 16 km (tools/score_national.py).
 */
data class NoaaMosForecast(val station: String, val distanceKm: Double, val hours: List<Hour>) {
    data class Hour(val epoch: Double, val temp: Double)
}

object NoaaMos {
    /** Weight by hours ahead of now: up to 24 h, 48 h, 72 h. */
    val bandWeights: List<Pair<Double, Double>> = listOf(24.0 to 0.35, 48.0 to 0.30, 72.0 to 0.25)
    const val fullWeightKm = 8.0
    const val zeroWeightKm = 16.0

    fun taper(distanceKm: Double): Double {
        if (distanceKm <= fullWeightKm) return 1.0
        return maxOf(0.0, (zeroWeightKm - distanceKm) / (zeroWeightKm - fullWeightKm))
    }

    internal data class Station(val icao: String, val coordinate: Coordinate)

    internal val stations: List<Station> by lazy {
        NOAA_MOS_STATIONS.split(';').mapNotNull { row ->
            val p = row.trim().split(' ')
            if (p.size != 3) return@mapNotNull null
            val la = p[1].toDoubleOrNull() ?: return@mapNotNull null
            val lo = p[2].toDoubleOrNull() ?: return@mapNotNull null
            Station(p[0], Coordinate(la, lo))
        }
    }

    /** The nearest airport with NOAA station forecasts, if it's close enough to count. */
    fun nearest(c: Coordinate): Pair<String, Double>? {
        var best: Pair<String, Double>? = null
        for (s in stations) {
            if (kotlin.math.abs(s.coordinate.latitude - c.latitude) >= 0.3 ||
                kotlin.math.abs(s.coordinate.longitude - c.longitude) >= 0.4) continue
            val d = distanceKm(c, s.coordinate)
            if (d < (best?.second ?: Double.POSITIVE_INFINITY)) best = s.icao to d
        }
        return best?.takeIf { it.second < zeroWeightKm }
    }

    /** {hour epoch: °C} from IEM's MOS JSON (`data[]` rows with `ftime` in UTC and `tmp` in °F). */
    fun parse(text: String): Map<Long, Double> {
        val rows = runCatching {
            (Json.parseToJsonElement(text) as JsonObject)["data"]?.jsonArray
        }.getOrNull() ?: return emptyMap()
        val out = HashMap<Long, Double>()
        for (r in rows) {
            val o = r as? JsonObject ?: continue
            val ft = (o["ftime"] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: continue
            if (ft.length < 13) continue
            val f = (o["tmp"] as? JsonPrimitive)?.doubleOrNull ?: continue
            if (f <= -80 || f >= 140) continue
            val stamp = ft.replace(' ', 'T').take(13) + ":00:00Z"
            val t = runCatching { Instant.parse(stamp).epochSecond }.getOrNull() ?: continue
            out[t] = (f - 32) * 5 / 9
        }
        return out
    }

    /** Straight-line hourly values between steps no more than `maxGapHours` apart. */
    fun fill(pts: Map<Long, Double>, maxGapHours: Int): Map<Long, Double> {
        val keys = pts.keys.sorted()
        val out = HashMap<Long, Double>()
        for ((a, b) in keys.zipWithNext()) {
            val gap = ((b - a) / 3600).toInt()
            if (gap < 1 || gap > maxGapHours) continue
            val va = pts.getValue(a); val vb = pts.getValue(b)
            for (k in 0 until gap) out[a + k * 3600L] = va + (vb - va) * k / gap
        }
        keys.lastOrNull()?.let { out[it] = pts.getValue(it) }
        return out
    }

    /** LAMP where it has the hour, else GFS MOS; hours from an hour ago to 72 h ahead. */
    fun combine(lamp: Map<Long, Double>, gfs: Map<Long, Double>, now: Double): List<NoaaMosForecast.Hour> {
        val all = HashMap(fill(gfs, 3))
        all.putAll(fill(lamp, 3))
        val lo = now - 3600; val hi = now + 72 * 3600
        return all.keys.sorted().filter { it >= lo && it <= hi }
            .map { NoaaMosForecast.Hour(it.toDouble(), all.getValue(it)) }
    }

    fun url(icao: String, model: String) =
        "https://mesonet.agron.iastate.edu/api/1/mos.json?station=$icao&model=$model"
}

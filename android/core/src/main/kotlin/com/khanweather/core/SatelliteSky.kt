package com.khanweather.core

import kotlinx.serialization.Serializable
import java.time.Instant
import java.time.ZoneOffset
import kotlin.math.PI
import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * What the weather satellites saw over this spot in the last half hour: how much of a clear
 * sky's sunshine reached the ground (Open-Meteo's satellite archive, 20-30 minutes late).
 * Same as SatelliteSky.swift.
 */
@Serializable
data class SatelliteSky(
    /** End of the satellite step. */
    val time: Epoch,
    /** Sunlight on the ground over a clear sky's (Ineichen, Linke turbidity 3). */
    val clearSkyIndex: Double,
    /** Direct sun over a clear sky's, when the satellite gives it. */
    val directIndex: Double?,
    /** Sun's height (°) in the middle of the step. */
    val sunElevation: Double,
) {
    /**
     * An equivalent cloud cover (%) on the app's own sky edges (ModelBlend.skyCondition: 15, 30,
     * 70, 88), so the three scored classes are kept exactly and split into five levels.
     */
    val cloudCover: Double
        get() {
            val k = clearSkyIndex
            return when {
                k >= clearAtOrAbove + clearMargin -> 10.0
                k >= clearAtOrAbove -> 20.0
                k >= cloudyBelow -> 50.0
                k >= cloudyBelow - overcastMargin -> 80.0
                else -> 95.0
            }
        }

    /** The sky the satellite says, or null with the sun too low. */
    val condition: WeatherCondition?
        get() = if (sunElevation < minSunElevation) null else ModelBlend.skyCondition(cloudCover)

    companion object {
        // Scored settings (tools/score_satellite.py; see SatelliteSky.swift): right 71% vs the
        // forecast's 60% at 80 airports, held out, better in every region.
        val regions: Set<String> = setOf("na_east", "na_west", "europe_alps", "europe", "sw_asia",
            "east_asia", "oceania", "global")
        const val clearAtOrAbove = 0.92
        const val cloudyBelow = 0.90
        const val clearMargin = 0.08
        const val overcastMargin = 0.30
        const val minSunElevation = 15.0
        const val maxAge = 75.0 * 60

        private fun dayOfYear(t: Epoch): Int = Instant.ofEpochSecond(t.toLong()).atZone(ZoneOffset.UTC).dayOfYear

        /** The sun's height above the horizon (°), NOAA's simplified formulas. */
        fun sunElevation(t: Epoch, latitude: Double, longitude: Double): Double {
            val z = Instant.ofEpochSecond(t.toLong()).atZone(ZoneOffset.UTC)
            val doy = z.dayOfYear.toDouble()
            val hour = z.hour + z.minute / 60.0 + z.second / 3600.0
            val g = 2 * PI / 365 * (doy - 1 + (hour - 12) / 24)
            val eqt = 229.18 * (0.000075 + 0.001868 * cos(g) - 0.032077 * sin(g) -
                0.014615 * cos(2 * g) - 0.040849 * sin(2 * g))
            val decl = 0.006918 - 0.399912 * cos(g) + 0.070257 * sin(g) - 0.006758 * cos(2 * g) +
                0.000907 * sin(2 * g) - 0.002697 * cos(3 * g) + 0.00148 * sin(3 * g)
            val tst = hour * 60 + eqt + 4 * longitude
            val ha = (tst / 4 - 180) * PI / 180
            val la = latitude * PI / 180
            val cz = sin(la) * sin(decl) + cos(la) * cos(decl) * cos(ha)
            return asin(max(-1.0, min(1.0, cz))) * 180 / PI
        }

        /** (sunlight, direct sun) in W/m² under a clear sky, or null with the sun below 2°. */
        fun clearSky(t: Epoch, latitude: Double, longitude: Double, elevation: Double): Pair<Double, Double>? {
            val e = sunElevation(t, latitude, longitude)
            if (e < 2) return null
            val zDeg = 90 - e
            val cz = cos(zDeg * PI / 180)
            val am = 1 / (cz + 0.50572 * (96.07995 - zDeg).pow(-1.6364))
            val i0 = 1361 * (1 + 0.033 * cos(2 * PI * dayOfYear(t) / 365))
            val h = max(0.0, elevation)
            val fh1 = exp(-h / 8000)
            val fh2 = exp(-h / 1250)
            val cg1 = 5.09e-5 * h + 0.868
            val cg2 = 3.92e-5 * h + 0.0387
            val tl = 3.0
            val ghi = cg1 * i0 * cz * exp(-cg2 * am * (fh1 + fh2 * (tl - 1)))
            val b = 0.664 + 0.163 / fh1
            val dni = min(b * i0 * exp(-0.09 * am * (tl - 1)), ghi / cz)
            return ghi to dni
        }
    }
}

class SatelliteSkyProvider(private val loader: HttpLoader = defaultLoader) {
    suspend fun latest(c: Coordinate, now: Epoch = nowEpoch()): SatelliteSky? {
        if (!covers(c, now)) return null
        val r = c.rounded
        val url = buildUrl(
            "https://satellite-api.open-meteo.com/v1/archive",
            "latitude" to dstr(r.latitude), "longitude" to dstr(r.longitude),
            "hourly" to "shortwave_radiation,direct_normal_irradiance",
            "models" to "satellite_radiation_seamless", "temporal_resolution" to "native",
            "timezone" to "GMT", "timeformat" to "unixtime", "past_days" to "1",
        )
        val data = runCatching { loader.fetch(url) }.getOrNull() ?: return null
        return parse(data, c, now)
    }

    companion object {
        /** Only asked where it's scored to help and the sun is up. */
        fun covers(c: Coordinate, now: Epoch = nowEpoch()): Boolean =
            BlendRegion.at(c).id in SatelliteSky.regions &&
                SatelliteSky.sunElevation(now, c.latitude, c.longitude) >= SatelliteSky.minSunElevation

        /** The newest step with sunlight in it, as indices against a clear sky. */
        fun parse(data: ByteArray, c: Coordinate, now: Epoch): SatelliteSky? {
            val root = runCatching { parseJson(data) }.getOrNull() ?: return null
            val hourly = root["hourly"] ?: return null
            val times = hourly["time"].doubles()
            val ghi = hourly["shortwave_radiation"].doubles()
            val dni = hourly["direct_normal_irradiance"].doubles()
            val elevation = root["elevation"].num ?: 0.0
            val i = times.indices.lastOrNull { idx -> ghi.at(idx) != null && (times[idx] ?: Double.MAX_VALUE) <= now } ?: return null
            val end = times[i] ?: return null
            if (now - end > SatelliteSky.maxAge) return null
            val step = if (i > 0) end - (times[i - 1] ?: (end - 600)) else 600.0
            val mid = end - step / 2
            val g = ghi.at(i) ?: return null
            val cs = SatelliteSky.clearSky(mid, c.latitude, c.longitude, elevation) ?: return null
            if (cs.first < 20) return null
            val n = dni.at(i)
            return SatelliteSky(
                time = end, clearSkyIndex = g / cs.first,
                directIndex = if (n != null && cs.second > 20) n / cs.second else null,
                sunElevation = SatelliteSky.sunElevation(mid, c.latitude, c.longitude),
            )
        }
    }
}

/**
 * By day, where no station within 10 km reports the sky, the satellite's view of how much sun is
 * getting through sets "now"'s sky. Rain, snow, fog and storms are left alone. Runs after the
 * radar and before family reports, so a report still wins. The first hour follows `current`.
 */
fun Forecast.applyingSatelliteSky(sky: SatelliteSky?, now: Epoch = nowEpoch()): Forecast {
    if (sky == null || !current.isDay) return this
    val condition = sky.condition ?: return this
    if (now - sky.time > SatelliteSky.maxAge) return this
    if (observation?.condition != null || radar != null || !current.condition.isDrySky) return this
    val copy = deepCopy()
    copy.current.condition = condition
    copy.observation?.conditionText = null
    val minutes = max(0, ((now - sky.time) / 60).roundToInt())
    copy.skySource = "the weather satellite, $minutes min ago"
    return copy
}

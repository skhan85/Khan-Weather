package com.khanweather.core

import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.asin
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * "A storm is heading for you": a heavy radar echo upwind of one spot, moving towards it with the
 * wind that steers storms (about 3 km up, the 700 hPa level), and when it should arrive.
 */
data class StormHeadsUp(
    val kind: Kind,
    val source: Source,
    val arrival: Epoch,
    val distanceKm: Double? = null,
    val bearing: Double? = null,
    val speedKmh: Double? = null,
) {
    enum class Kind { thunderstorm, heavyRain, snowSquall }
    enum class Source { radar, forecast }

    val title: String
        get() = when {
            kind == Kind.thunderstorm && source == Source.forecast -> "Thunderstorms possible"
            kind == Kind.thunderstorm -> "Thunderstorm heading your way"
            kind == Kind.heavyRain -> "Heavy rain heading your way"
            else -> "Snow squall heading your way"
        }

    private val noun: String
        get() = when (kind) {
            Kind.thunderstorm -> "A thunderstorm"
            Kind.heavyRain -> "Heavy rain"
            Kind.snowSquall -> "A snow squall"
        }

    private fun shortTime(epoch: Epoch, zoneId: String): String {
        val f = DateTimeFormatter.ofPattern("h:mm a", Locale.US).withZone(Cal.zoneOf(zoneId))
        return f.format(Instant.ofEpochSecond(epoch.toLong())).replace("AM", "am").replace("PM", "pm")
    }

    /** "Heavy rain about 25 km west of you, moving east at 40 km/h. Likely here around 4:10 pm." */
    fun body(
        now: Epoch = nowEpoch(),
        zoneId: String,
        distance: (Double) -> String = StormWatch::roundedDistance,
        speed: (Double) -> String = StormWatch::roundedSpeed,
    ): String {
        val whenStr = shortTime(arrival, zoneId)
        if (source != Source.radar || distanceKm == null || bearing == null) {
            return "Forecast models show thunderstorms here around $whenStr. Open the radar for the latest."
        }
        var text = "$noun about ${distance(max(5.0, distanceKm))} ${StormWatch.compassWord(bearing)} of you"
        if (speedKmh != null) {
            text += ", moving ${StormWatch.compassWord(bearing + 180)} at ${speed(speedKmh)}"
        }
        val minutes = ((arrival - now) / 60.0).toInt()
        text += if (minutes <= 20) ". Likely here within 20 minutes." else ". Likely here around $whenStr."
        return text
    }

    /** One line for the radar card: "Heavy rain 25 km west, here around 4:10 pm". */
    fun shortText(
        zoneId: String,
        distance: (Double) -> String = StormWatch::roundedDistance,
    ): String {
        val whenStr = shortTime(arrival, zoneId)
        if (source != Source.radar || distanceKm == null || bearing == null) {
            return "Thunderstorms possible around $whenStr"
        }
        val what = when (kind) {
            Kind.thunderstorm -> "Thunderstorm"
            Kind.heavyRain -> "Heavy rain"
            Kind.snowSquall -> "Snow squall"
        }
        return "$what ${distance(max(5.0, distanceKm))} ${StormWatch.compassWord(bearing)}, here around $whenStr"
    }
}

data class StormContext(
    val steeringSpeed: Double? = null,
    val steeringFrom: Double? = null,
    val cape: Double? = null,
    val thunderAt: Epoch? = null,
    val maxChance: Double? = null,
    val temperature: Double? = null,
) {
    val worthScanning: Boolean
        get() = thunderAt != null || (cape ?: 0.0) >= StormWatch.scanCape || (maxChance ?: 0.0) >= 30.0
}

data class StormSample(
    val alongKm: Double,
    val acrossKm: Double,
    val coordinate: Coordinate,
    val rain: Double,
    val snow: Double,
)

data class StormScanPoint(
    val alongKm: Double,
    val acrossKm: Double,
    val coordinate: Coordinate,
)

object StormWatch {
    fun roundedDistance(km: Double): String {
        val unit = UnitSettings.current.distance
        return "${((unit.convert(km) / 5.0).rndInt() * 5)} ${if (unit == DistanceUnit.km) "km" else "miles"}"
    }

    fun roundedSpeed(kmh: Double): String {
        val unit = UnitSettings.current.wind
        return "${max(5, (unit.convert(kmh) / 5.0).rndInt() * 5)} ${unit.label}"
    }

    const val heavyRain = 10.0
    const val squallSnow = 2.0
    const val thunderCape = 300.0
    const val scanCape = 200.0
    const val minSpeed = 15.0
    const val lookAhead = 75.0 * 60
    const val quietPeriod = 3.0 * 3600

    private val along = listOf(8.0, 16.0, 26.0, 38.0, 52.0)
    private val across = listOf(-6.0, 0.0, 6.0)

    fun scanPoints(spot: Coordinate, context: StormContext): List<StormScanPoint>? {
        val from = context.steeringFrom ?: return null
        val points = mutableListOf<StormScanPoint>()
        for (a in along) {
            for (x in across) {
                val upwind = destination(spot, from, a)
                val c = if (x == 0.0) upwind else destination(upwind, from + if (x > 0) 90.0 else -90.0, abs(x))
                points += StormScanPoint(a, x, c)
            }
        }
        return points
    }

    fun assess(
        samples: List<StormSample>,
        overhead: RadarNow?,
        context: StormContext,
        now: Epoch = nowEpoch(),
    ): StormHeadsUp? {
        if (overhead != null && (overhead.rainMmPerHour >= heavyRain || overhead.snowCmPerHour >= squallSnow)) return null
        val unstable = context.thunderAt != null || (context.cape ?: 0.0) >= thunderCape
        val speed = max(context.steeringSpeed ?: 0.0, minSpeed)

        val hits = samples.filter { it.rain >= heavyRain || it.snow >= squallSnow }
        val nearest = hits.minByOrNull { it.alongKm }
        val from = context.steeringFrom
        if (nearest != null && from != null) {
            val travel = nearest.alongKm / speed * 3600.0
            if (travel > lookAhead) return null
            val snowy = nearest.snow >= squallSnow && (context.temperature ?: 0.0) <= 2.0
            val kind = when {
                snowy -> StormHeadsUp.Kind.snowSquall
                unstable -> StormHeadsUp.Kind.thunderstorm
                else -> StormHeadsUp.Kind.heavyRain
            }
            return StormHeadsUp(kind, StormHeadsUp.Source.radar, now + travel, nearest.alongKm, from, context.steeringSpeed)
        }

        val thunder = context.thunderAt
        if (thunder != null && thunder - now <= lookAhead &&
            (context.cape ?: thunderCape) >= thunderCape && (samples.isEmpty() || context.steeringFrom == null)
        ) {
            return StormHeadsUp(StormHeadsUp.Kind.thunderstorm, StormHeadsUp.Source.forecast, max(thunder, now))
        }
        return null
    }

    fun shouldNotify(
        storm: StormHeadsUp?,
        lastNotified: Epoch?,
        quietPeriod: Double = StormWatch.quietPeriod,
        now: Epoch = nowEpoch(),
    ): StormHeadsUp? {
        if (storm == null) return null
        if (lastNotified != null && now - lastNotified < quietPeriod) return null
        return storm
    }

    fun compassWord(degrees: Double): String {
        val names = listOf("north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west")
        val d = ((degrees % 360.0) + 360.0) % 360.0
        return names[(d / 45.0).rndInt() % 8]
    }

    fun destination(from: Coordinate, bearing: Double, km: Double): Coordinate {
        val r = 6371.0
        val d = km / r
        val b = bearing * PI / 180.0
        val lat1 = from.latitude * PI / 180.0
        val lon1 = from.longitude * PI / 180.0
        val lat2 = asin(sin(lat1) * cos(d) + cos(lat1) * sin(d) * cos(b))
        val lon2 = lon1 + atan2(sin(b) * sin(d) * cos(lat1), cos(d) - sin(lat1) * sin(lat2))
        return Coordinate(lat2 * 180.0 / PI, lon2 * 180.0 / PI)
    }
}

class StormWatchProvider(private val loader: HttpLoader = defaultLoader) {
    suspend fun check(spot: Coordinate, now: Epoch = nowEpoch()): StormHeadsUp? = coroutineScope {
        val ctx = runCatching { context(spot, now) }.getOrNull() ?: return@coroutineScope null
        if (!ctx.worthScanning) return@coroutineScope null
        val points = if (ECCCRadarProvider.covers(spot)) StormWatch.scanPoints(spot, ctx) else null
        if (points == null) {
            return@coroutineScope StormWatch.assess(emptyList(), null, ctx, now)
        }
        val radar = ECCCRadarProvider(loader)
        val t = ctx.temperature ?: 5.0
        val layers = when {
            t > 2.0 -> listOf("RADAR_1KM_RRAI")
            t < -1.0 -> listOf("RADAR_1KM_RSNO")
            else -> listOf("RADAR_1KM_RRAI", "RADAR_1KM_RSNO")
        }
        val overhead = runCatching { radar.now(spot) }.getOrNull()
        val samples = points.map { p ->
            async {
                var rain = 0.0
                var snow = 0.0
                var read = false
                for (layer in layers) {
                    val s = runCatching { radar.reading(layer, p.coordinate) }.getOrNull() ?: continue
                    if (now - s.second >= 30 * 60) continue
                    read = true
                    if (layer.endsWith("RRAI")) rain = s.first else snow = s.first
                }
                if (!read) null else StormSample(p.alongKm, p.acrossKm, p.coordinate, rain, snow)
            }
        }.mapNotNull { it.await() }
        StormWatch.assess(samples, overhead, ctx, now)
    }

    private suspend fun context(spot: Coordinate, now: Epoch): StormContext =
        parse(loader.fetch(url(spot), timeoutSeconds = 20), now)

    companion object {
        fun url(c: Coordinate): String = buildUrl(
            "https://api.open-meteo.com/v1/forecast",
            "latitude" to fmt("%.4f", c.latitude),
            "longitude" to fmt("%.4f", c.longitude),
            "hourly" to "temperature_2m,precipitation_probability,weather_code,cape,wind_speed_700hPa,wind_direction_700hPa",
            "timeformat" to "unixtime",
            "past_hours" to "1",
            "forecast_hours" to "4",
        )

        fun parse(data: ByteArray, now: Epoch): StormContext {
            val h = parseJson(data)["hourly"]
            val times = h["time"].doubles().mapNotNull { it }
            val temps = h["temperature_2m"].doubles()
            val pops = h["precipitation_probability"].doubles()
            val codes = h["weather_code"].doubles()
            val capes = h["cape"].doubles()
            val speeds = h["wind_speed_700hPa"].doubles()
            val dirs = h["wind_direction_700hPa"].doubles()

            val window = times.indices.filter { times[it] + 3600 > now && times[it] <= now + 3 * 3600 }
            var u = 0.0
            var v = 0.0
            var n = 0.0
            for (i in window.take(3)) {
                val s = speeds.at(i) ?: continue
                val d = dirs.at(i) ?: continue
                u += s * sin(d * PI / 180.0)
                v += s * cos(d * PI / 180.0)
                n += 1.0
            }
            var speed: Double? = null
            var from: Double? = null
            if (n > 0) {
                u /= n; v /= n
                speed = sqrt(u * u + v * v)
                from = ((atan2(u, v) * 180.0 / PI) + 360.0) % 360.0
            }
            val thunderAt = window.firstOrNull { (codes.at(it) ?: 0.0) >= 95.0 }?.let { times[it] }
            val temp = window.firstOrNull()?.let { temps.at(it) }
            val maxCape = window.mapNotNull { capes.at(it) }.maxOrNull()
            val maxChance = window.mapNotNull { pops.at(it) }.maxOrNull()
            return StormContext(speed, from, maxCape, thunderAt, maxChance, temp)
        }
    }
}

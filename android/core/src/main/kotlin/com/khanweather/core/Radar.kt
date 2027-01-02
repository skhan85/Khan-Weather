package com.khanweather.core

import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.serialization.Serializable
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.max

/** What the radar sees over one point right now. */
@Serializable
data class RadarNow(
    /** Rain rate, mm/h. */
    var rainMmPerHour: Double,
    /** Snow rate, cm/h. */
    var snowCmPerHour: Double,
    val time: Epoch,
) {
    val isSnowing: Boolean get() = snowCmPerHour >= snowThreshold
    val isRaining: Boolean get() = rainMmPerHour >= rainThreshold
    val isPrecipitating: Boolean get() = isSnowing || isRaining

    /** Snow wins when both show. */
    val condition: WeatherCondition?
        get() = when {
            isSnowing -> WeatherCondition.snow
            isRaining -> if (rainMmPerHour < 0.5) WeatherCondition.drizzle else WeatherCondition.rain
            else -> null
        }

    /**
     * The rain and snow layers are the same echo read both ways, so the type comes from here: rain at
     * 3°C and above, snow at -2°C and below, in between the models' rain-or-snow vote for the hour,
     * else snow at or below 1°C. Snow takes the snow layer's rate (26 Nov, Milton: a 3.2 mm/h rain echo
     * at 0° showed as "Heavy snow" while it was raining). The thresholds are on the wet-bulb temperature
     * when the humidity is known (7 Dec, 4 pm in Milton: flurries at 3.8° and 64-79%, the card said
     * "Cloudy"). Snow reported within 40 km decides it at a wet-bulb of 2° or below.
     */
    fun typed(celsius: Double?, models: PrecipitationKind? = null, humidity: Double? = null, snowNearby: Boolean = false): RadarNow {
        if (celsius == null || !isPrecipitating) return this
        val snow = isSnow(celsius, humidity, models, snowNearby)
        val r = copy()
        if (snow) {
            r.snowCmPerHour = if (snowCmPerHour > 0) snowCmPerHour else rainMmPerHour
            r.rainMmPerHour = 0.0
        } else {
            r.rainMmPerHour = if (rainMmPerHour > 0) rainMmPerHour else snowCmPerHour
            r.snowCmPerHour = 0.0
        }
        return r
    }

    /** "Light snow", "Moderate rain", using Environment Canada's rate bands. */
    val description: String?
        get() {
            if (isSnowing) return snowDescription(snowCmPerHour)
            if (isRaining) {
                val r = rainMmPerHour
                return (if (r < 2.5) "Light" else if (r < 7.6) "Moderate" else "Heavy") + " rain"
            }
            return null
        }

    companion object {
        const val rainThreshold = 0.1
        const val snowThreshold = 0.05
        /** Snow reported nearby makes it snow here when the wet-bulb is at or below this (°C). */
        const val snowWetBulb = 2.0
        const val flurriesRate = 0.2

        /**
         * Whether precipitation falling now is snow: on the wet-bulb temperature when the humidity is
         * known (same as iOS `RadarNow.isSnow`).
         */
        fun isSnow(celsius: Double, humidity: Double?, models: PrecipitationKind?, snowNearby: Boolean = false): Boolean {
            val t = humidity?.let { wetBulb(celsius, it) } ?: celsius
            if (t >= 3) return false
            if (t <= -2) return true
            if (snowNearby && t <= snowWetBulb) return true
            if (models == PrecipitationKind.rain) return false
            if (models == PrecipitationKind.snow) return true
            return t <= (if (humidity != null) 1.3 else 1.0)
        }

        /** Wet-bulb temperature (°C), Stull (2011). */
        fun wetBulb(t: Double, humidity: Double): Double {
            if (!humidity.isFinite() || !t.isFinite()) return t
            val rh = humidity.coerceIn(1.0, 100.0)
            return t * kotlin.math.atan(0.151977 * kotlin.math.sqrt(rh + 8.313659)) + kotlin.math.atan(t + rh) -
                kotlin.math.atan(rh - 1.676331) + 0.00391838 * Math.pow(rh, 1.5) * kotlin.math.atan(0.023101 * rh) - 4.686035
        }

        /** "Flurries" below 0.2 cm/h, then Environment Canada's light/moderate/heavy bands. */
        fun snowDescription(s: Double): String =
            if (s < flurriesRate) "Flurries" else (if (s < 0.5) "Light" else if (s < 1) "Moderate" else "Heavy") + " snow"
    }
}

/** Environment Canada's North American 1 km radar mosaic (MSC GeoMet WMS). */
class ECCCRadarProvider(private val loader: HttpLoader = defaultLoader) {
    private val maxAge = 30.0 * 60

    suspend fun now(coordinate: Coordinate): RadarNow? = coroutineScope {
        val rain = async { neighbourhood("RADAR_1KM_RRAI", coordinate) }
        val snow = async { neighbourhood("RADAR_1KM_RSNO", coordinate) }
        val r = rain.await()
        val s = snow.await()
        val time = listOfNotNull(r?.second, s?.second).maxOrNull() ?: return@coroutineScope null
        if (nowEpoch() - time >= maxAge) return@coroutineScope null
        RadarNow(r?.first ?: 0.0, s?.first ?: 0.0, time)
    }

    suspend fun reading(layer: String, coordinate: Coordinate): Pair<Double, Epoch>? = sample(layer, coordinate)

    private suspend fun sample(layer: String, c: Coordinate): Pair<Double, Epoch>? = parse(loader.fetch(url(layer, c)))

    /**
     * The median of the spot and four points about 2 km around it. One bright pixel over the spot
     * (ground clutter, worst on cold, clear nights) is outvoted by its dry neighbours, while real
     * rain or snow covers all five and still counts.
     */
    private suspend fun neighbourhood(layer: String, c: Coordinate): Pair<Double, Epoch>? = coroutineScope {
        val points = neighbourhoodPoints(c)
        val jobs = points.map { p -> async { runCatching { sample(layer, p) }.getOrNull() } }
        val readings = jobs.map { it.await() }
        val centre = readings[0]
        val anchor = centre ?: readings.filterNotNull().maxByOrNull { it.second } ?: return@coroutineScope null
        val sameFrame = readings.filterNotNull().filter { abs(it.second - anchor.second) < 60 }.map { it.first }
        if (centre == null && sameFrame.size < 3) return@coroutineScope null
        if (sameFrame.size < 3) anchor else median(sameFrame) to anchor.second
    }

    companion object {
        fun covers(c: Coordinate): Boolean = c.latitude in 24.0..70.0 && c.longitude in -168.0..-50.0

        /** Wider than one 1 km pixel, narrower than any real band of rain or snow. */
        const val neighbourOffsetKm = 2.0

        fun neighbourhoodPoints(c: Coordinate): List<Coordinate> {
            val dLat = neighbourOffsetKm / 111.0
            val dLon = neighbourOffsetKm / (111.0 * max(0.2, cos(c.latitude * PI / 180)))
            return listOf(
                c,
                Coordinate(c.latitude + dLat, c.longitude),
                Coordinate(c.latitude - dLat, c.longitude),
                Coordinate(c.latitude, c.longitude + dLon),
                Coordinate(c.latitude, c.longitude - dLon),
            )
        }

        fun median(values: List<Double>): Double {
            val v = values.sorted()
            if (v.isEmpty()) return 0.0
            return if (v.size % 2 == 1) v[v.size / 2] else (v[v.size / 2 - 1] + v[v.size / 2]) / 2
        }

        fun url(layer: String, coordinate: Coordinate): String {
            val c = coordinate.rounded
            val d = 0.01
            return buildUrl("https://geo.weather.gc.ca/geomet",
                "service" to "WMS", "version" to "1.3.0", "request" to "GetFeatureInfo",
                "layers" to layer, "query_layers" to layer, "crs" to "EPSG:4326",
                "bbox" to ECCC.bbox(c.latitude - d, c.longitude - d, c.latitude + d, c.longitude + d, digits = 4),
                "width" to "3", "height" to "3", "i" to "1", "j" to "1", "info_format" to "application/json")
        }

        fun parse(data: ByteArray): Pair<Double, Epoch>? {
            val p = parseJson(data)["features"].arr?.firstOrNull()?.get("properties") ?: return null
            val time = p["time"].str?.let { parseIsoDate(it) } ?: return null
            return (p["value"].numOnly ?: 0.0) to time
        }
    }
}

/** Radar rain lighter than this (mm/h) is overruled by dry local rain gauges. */
const val gaugeVetoRate = 1.0

/** The models' rain-or-snow call for the hour holding `time`, when that hour has rain or snow in it. */
fun Forecast.modelPrecipitationKind(time: Epoch): PrecipitationKind? {
    val h = hourly.lastOrNull { it.time <= time } ?: return null
    if (time - h.time >= 3600 || ((h.rain ?: 0.0) <= 0 && (h.snowfall ?: 0.0) <= 0)) return null
    return h.precipitationKind
}

/** A station's rain 3 km away or more loses to a dry radar over the spot (drizzle stays: radar misses it). */
const val radarBeatsStationKm = 3.0

val Forecast.skyStationBeyondRadarReach: Boolean
    get() {
        val o = observation ?: return false
        if (current.condition == WeatherCondition.drizzle || current.condition == WeatherCondition.freezingDrizzle) return false
        val km = if (o.skyStationName == null) o.distanceKm else o.skyDistanceKm
        return (km ?: 0.0) >= radarBeatsStationKm
    }

/** How far the station reporting the sky is. */
val Forecast.stationRainKm: Double?
    get() {
        val o = observation ?: return null
        return if (o.skyStationName == null) o.distanceKm else o.skyDistanceKm
    }

/** In saturated air, a station this close (km) reporting rain under a dry radar means drizzle here. */
const val stationRainUnderDryRadarKm = 25.0

/** In air this damp (%), a light radar echo (0.1-0.5 mm/h) is reaching the ground. */
const val dampEchoHumidity = 90.0

/** The weakest extrapolated snow echo (cm/h) that counts as snow on its way. */
const val snowEchoFloor = 0.2

/** Minimum snow echo rate (cm/h) expected to reach the ground rather than sublimate as virga. */
fun snowEchoMinRate(
    humidity: Double?,
    condition: WeatherCondition,
    snowNearby: Boolean,
    modelsWet: Boolean,
    radarSnowingNow: Boolean = false
): Double {
    if (snowNearby) return snowEchoFloor
    val rh = humidity ?: 100.0
    if (rh < 55.0) return 0.50
    if (condition == WeatherCondition.clear && rh < 75.0 && !radarSnowingNow) return 0.50
    if (rh < 80.0 && !modelsWet) return 0.50
    return snowEchoFloor
}

/** A station or airport within 40 km reported snow in the last 90 minutes. */
val Forecast.snowReportedNearby: Boolean get() = !observation?.nearbySnowStations.isNullOrEmpty()

/** Rain or snow falling now would be snow (`RadarNow.isSnow`). */
val Forecast.snowAirNow: Boolean
    get() = RadarNow.isSnow(current.temperature, current.humidity, modelPrecipitationKind(current.time), snowReportedNearby)

/** Air this damp (%) under low cloud can drizzle. */
const val drizzleHumidity = 88.0

/** Drizzle in damp air: radar beams pass over the low cloud it falls from, so a dry radar doesn't overrule it. */
val Forecast.drizzleRadarCantSee: Boolean
    get() {
        if (current.condition != WeatherCondition.drizzle && current.condition != WeatherCondition.freezingDrizzle) return false
        return (current.humidity?.toDouble() ?: 0.0) >= drizzleHumidity || observation?.nearbyDrizzleStation != null
    }

/** When the radar shows rain or snow falling here now, say so even if the model says cloudy. */
fun Forecast.applyingRadar(radarNow: RadarNow?): Forecast {
    val radar = radarNow?.typed(current.temperature, modelPrecipitationKind(current.time),
        current.humidity, snowReportedNearby) ?: return this
    // Virga guard: in dry surface air, weak overhead radar (< 1.0 mm/h) evaporates before reaching
    // the ground, and below 0.5 mm/h it can be clutter. In saturated air (RH >= 90%) nothing evaporates
    // on the way down: a light echo there is drizzle or light rain, so it counts. Snow has its own,
    // looser rule (7 Dec, 4 pm in Milton: flurries were dropped as evaporating rain).
    val damp = (current.humidity?.toDouble() ?: 0.0) >= dampEchoHumidity
    val groundConfirmed = rainReportsHere.isNotEmpty() || observation?.nearbyDrizzleStation != null
    if (!(groundConfirmed && radar.rainMmPerHour >= 0.2)) {
        if (!radar.isSnowing && current.temperature >= 3.0 && !damp && radar.isPrecipitating &&
            (radar.rainMmPerHour < 0.5 || (radarNow?.rainMmPerHour ?: 0.0) < 0.5)) return this
        // Flurries in sub-saturated air stay snow only when nearby stations or models confirm them,
        // or the echo is >= 0.5 cm/h; otherwise weak echoes (< 0.5 cm/h) below 80% RH are virga.
        if (radar.isSnowing && !groundConfirmed && snowReportsHere.isEmpty()) {
            val modelsWet = (modelWetShareNow ?: 0.0) >= modelsWetDrizzleShare
            val minRate = snowEchoMinRate(current.humidity?.toDouble(), current.condition,
                snowNearby = false, modelsWet = modelsWet)
            if (radar.snowCmPerHour < minRate || (radar.snowCmPerHour < RadarNow.flurriesRate && !modelsWet)) return this
        }
        val rh = current.humidity?.toDouble()
        if (rh != null && radar.isRaining && !radar.isSnowing && current.temperature > 1.0 &&
            (observation?.rainLastHourMm ?: 0.0) < 0.1 &&
            ((rh < 80.0 && radar.rainMmPerHour < 1.0) || (!damp && radar.rainMmPerHour < 0.5))
        ) return this
    }
    val condition = radar.condition
    if (condition == null) {
        if (current.temperature <= 1 || !current.condition.isRainLike ||
            ((observation?.skyIsLocal ?: false) && !skyStationBeyondRadarReach) || drizzleRadarCantSee) return this
        val copy = deepCopy()
        // 27 Nov, 7:48 pm in Mississauga: Pearson (9 km) reported light rain, the air was at 92%, the
        // radar was dry and it drizzled. In saturated air a nearby station's rain is drizzle below the beam.
        val km = stationRainKm
        if (km != null && km <= stationRainUnderDryRadarKm && (current.humidity?.toDouble() ?: 0.0) >= dampEchoHumidity) {
            val name = WeatherFormat.plainStationName(observation?.skyStationName ?: observation?.stationName ?: "")
            copy.current.condition = WeatherCondition.drizzle
            copy.observation?.conditionText = "Drizzle"
            copy.skySource = "light rain reported at $name, ${WeatherFormat.roughDistance(km)} away (radar can't see drizzle)"
            return copy
        }
        copy.current.condition = WeatherCondition.overcast
        copy.observation?.conditionText = null
        copy.skySource = "radar over this spot (dry)"
        return copy
    }
    if (observation?.gaugesSayDry == true && !radar.isSnowing && radar.rainMmPerHour < gaugeVetoRate) return this
    val copy = deepCopy()
    copy.current.condition = condition
    copy.observation?.conditionText = radar.description
    copy.radar = radar
    copy.skySource = "radar over this spot"
    if (flurriesOnlyPossible(radar)) {
        copy.observation?.conditionText = flurriesPossibleText
        copy.skySource = "a faint radar echo over this spot, with no model snowing this hour"
    }
    return copy
}

/** A snow echo fainter than this (cm/h) is the lightest level the radar shows. */
const val faintSnowRate = 0.25

const val flurriesPossibleText = "Flurries possible"

/**
 * The lightest snow echo, while every model is dry this hour and nothing within
 * `Observation.localRadiusKm` reports snow, is a coin flip: "Flurries possible", not "Flurries"
 * (iOS `flurriesOnlyPossible`). 1 Jan 2027 in Milton: "Flurries" at 7:43 pm and 9:22 pm from
 * 0.1-0.24 cm/h echoes while it was dry. At 21 US airports over two winters (tools/score_faint_echo.py)
 * a METAR reported snow for 42% of such new echoes when no model had any, 79% when some did, 97% when
 * half or more did.
 */
fun Forecast.flurriesOnlyPossible(radar: RadarNow): Boolean {
    if (!radar.isSnowing || radar.snowCmPerHour >= faintSnowRate) return false
    val share = modelWetShareNow ?: return false
    if (share != 0.0) return false
    if (rainReportsHere.isNotEmpty() || observation?.nearbyDrizzleStation != null) return false
    return !snowReportedClose
}

/** A station or airport within `Observation.localRadiusKm` reports snow. */
val Forecast.snowReportedClose: Boolean
    get() {
        val o = observation ?: return false
        val snow = o.nearbySnowStations
        if (snow.isNullOrEmpty()) return false
        val km = (o.stationReports ?: emptyList()).filter { it.name in snow }.minOfOrNull { it.distanceKm }
        return km != null && km <= Observation.localRadiusKm
    }

/** The Now card hedges its flurries (`flurriesOnlyPossible`). */
val Forecast.showsFlurriesPossible: Boolean get() = observation?.conditionText == flurriesPossibleText

package com.khanweather.core

import kotlinx.serialization.Serializable
import kotlin.math.abs
import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

@Serializable
data class NeighbourReading(
    val stationName: String,
    val observedAt: Epoch,
    val temperature: Double,
    val distanceKm: Double,
    val coordinate: Coordinate,
    val modelAtStation: Double? = null,
)

/** A real measurement from a weather station, as opposed to a model estimate. */
@Serializable
data class Observation(
    var stationName: String,
    var observedAt: Epoch,
    var temperature: Double,
    var feelsLike: Double? = null,
    var feelsLikeKind: FeelsLikeKind? = null,
    var humidity: Double? = null,
    var windSpeed: Double? = null,
    var windDirection: Double? = null,
    var windGusts: Double? = null,
    var condition: WeatherCondition? = null,
    var conditionText: String? = null,
    var distanceKm: Double? = null,
    /** For a reading made from several home stations: how far the farthest one used is ("4–7 km away"). */
    var farthestKm: Double? = null,
    /** Who runs the station when it isn't ECCC itself, e.g. "ON-MTO" or "NETATMO". */
    var dataProvider: String? = null,
    /** When the sky (condition) came from a different station than the readings. */
    var skyStationName: String? = null,
    var skyDataProvider: String? = null,
    var skyDistanceKm: Double? = null,
    var rainGauges: Int? = null,
    var rainLastHourMm: Double? = null,
    /** Each home rain gauge's last hour, nearest first, for the Stations list. */
    var rainGaugeReadings: List<GaugeReading>? = null,
    /** Home stations only: each nearby station's reading, nearest first. */
    var stationTemperatures: List<Double>? = null,
    /** Home stations only: the official station they disagree with by more than the tie-break gap. */
    var officialTemperature: Double? = null,
    var officialStationName: String? = null,
    var officialDistanceKm: Double? = null,
    var officialProvider: String? = null,
    /** Where the station is, when the service says. */
    var stationCoordinate: Coordinate? = null,
    /** The model blend at the station's own spot at `observedAt`, for a station beyond `localRadiusKm`. */
    var modelAtStation: Double? = null,
    /** Nearby stations beyond `localRadiusKm` (up to `neighbourMaxKm`) for IDW bias correction. */
    var neighbourReadings: List<NeighbourReading>? = null,
    /** A station or airport within `drizzleReachKm` reporting drizzle (radar can't see it). */
    var nearbyDrizzleStation: String? = null,
    var nearbyDrizzleKm: Double? = null,
    /**
     * Stations and airports within `drizzleReachKm` reporting rain or drizzle now (not snow, which the
     * radar sees), nearest first. Two or more under a dry radar is widespread light rain from low cloud.
     */
    var nearbyWetStations: List<String>? = null,
    /**
     * How far the nearest of `nearbyWetStations` is. Past `localRadiusKm`, a report of rain loses to
     * home rain gauges here that caught nothing in the last hour (`Forecast.rainReportsHere`).
     */
    var nearbyWetKm: Double? = null,
    /** Stations and airports within `drizzleReachKm` reporting snow now, nearest first (snow showers the radar may not be sure of). */
    var nearbySnowStations: List<String>? = null,
    /** Each station or airport within `drizzleReachKm` reporting rain, drizzle or snow, for the Stations list. */
    var stationReports: List<StationReport>? = null,
    /** What the home stations read when the models sided with the official station instead (`tieBroken`). */
    var setAsideHomeTemperature: Double? = null,
) {
    /** Notes another report's drizzle or rain when it is close enough to count. */
    fun noteDrizzle(station: String, km: Double?, condition: WeatherCondition?, observedAt: Epoch? = null, now: Epoch = nowEpoch()) {
        if (condition == null || km == null || km > drizzleReachKm) return
        if (observedAt != null && now - observedAt > 5400) return
        val name = WeatherFormat.plainStationName(station)
        if (condition.isRainLike && (nearbyWetStations ?: emptyList()).none { it == name }) {
            nearbyWetStations = (nearbyWetStations ?: emptyList()) + name
        }
        if (condition.isRainLike) nearbyWetKm = minOf(nearbyWetKm ?: km, km)
        val snowy = condition == WeatherCondition.snow || condition == WeatherCondition.snowShowers || condition == WeatherCondition.snowGrains
        if (snowy && (nearbySnowStations ?: emptyList()).none { it == name }) {
            nearbySnowStations = (nearbySnowStations ?: emptyList()) + name
        }
        if ((condition.isRainLike || snowy) && (stationReports ?: emptyList()).none { it.name == name }) {
            stationReports = (stationReports ?: emptyList()) + StationReport(name, km, condition, observedAt)
        }
        if (nearbyDrizzleStation != null || (condition != WeatherCondition.drizzle && condition != WeatherCondition.freezingDrizzle)) return
        nearbyDrizzleStation = name
        nearbyDrizzleKm = km
    }

    /** Copies another observation's nearby reports into this one. */
    fun mergeNearbyReports(other: Observation?) {
        if (other == null) return
        if (nearbyDrizzleStation == null) {
            nearbyDrizzleStation = other.nearbyDrizzleStation
            nearbyDrizzleKm = other.nearbyDrizzleKm
        }
        for (name in other.nearbyWetStations ?: emptyList()) {
            if ((nearbyWetStations ?: emptyList()).none { it == name }) nearbyWetStations = (nearbyWetStations ?: emptyList()) + name
        }
        other.nearbyWetKm?.let { km -> nearbyWetKm = minOf(nearbyWetKm ?: km, km) }
        for (name in other.nearbySnowStations ?: emptyList()) {
            if ((nearbySnowStations ?: emptyList()).none { it == name }) nearbySnowStations = (nearbySnowStations ?: emptyList()) + name
        }
        for (r in other.stationReports ?: emptyList()) {
            if ((stationReports ?: emptyList()).none { it.name == r.name }) stationReports = (stationReports ?: emptyList()) + r
        }
    }

    /** Whether the sky (rain, snow, cloud) was reported within `localRadiusKm`. */
    val skyIsLocal: Boolean
        get() = if (skyStationName == null) isLocal else (skyDistanceKm ?: Double.POSITIVE_INFINITY) <= localRadiusKm

    /** Local gauges report and none caught a drop in the last hour. */
    val gaugesSayDry: Boolean get() = (rainGauges ?: 0) > 0 && (rainLastHourMm ?: 1.0) == 0.0

    val isLocal: Boolean get() = (distanceKm ?: 0.0) <= localRadiusKm

    /** Degrees to shift the spot's "now" by, from stations beyond `localRadiusKm` (IDW across
     *  available `neighbourReadings` when multiple are present, else the single primary station). */
    val neighbourShift: Double?
        get() {
            if (isLocal || dataProvider == "NETATMO") return null
            val readings = neighbourReadings
            if (!readings.isNullOrEmpty()) {
                val valid = readings.filter {
                    it.temperature.isFinite() && it.distanceKm > localRadiusKm && it.distanceKm <= neighbourMaxKm &&
                        it.modelAtStation != null && abs(it.temperature - it.modelAtStation) <= neighbourMaxGap
                }
                val useIdwShares = valid.size >= 2
                var weightedSum = 0.0
                var totalWeight = 0.0
                for (r in valid) {
                    val m = r.modelAtStation ?: continue
                    val gap = r.temperature - m
                    val k = if (useIdwShares) neighbourIdwShare(r.distanceKm) else neighbourShare(r.distanceKm)
                    if (k <= 0) continue
                    val ageFactor = max(0.3, 1.0 - max(0.0, observedAt - r.observedAt) / 7200.0)
                    val w = (1.0 / max(1.0, r.distanceKm * r.distanceKm)) * ageFactor
                    weightedSum += k * gap * w
                    totalWeight += w
                }
                if (totalWeight > 0.0) return weightedSum / totalWeight
            }
            val m = modelAtStation ?: return null
            val d = distanceKm ?: return null
            if (!temperature.isFinite()) return null
            val gap = temperature - m
            val k = neighbourShare(d)
            if (k <= 0 || abs(gap) > neighbourMaxGap) return null
            return k * gap
        }

    /** The temperature that may re-weight the first hours of the model blend. */
    val blendAnchor: ModelBlend.Anchor?
        get() = if (!isLocal || !temperature.isFinite()) null else ModelBlend.Anchor(temperature, observedAt, dataProvider == "NETATMO")

    /**
     * Home stations wobble by a few tenths; averages this reading with the previous one for the
     * same spot when that one is recent and close. Official stations are left alone.
     */
    fun smoothed(previous: Observation?, now: Epoch = nowEpoch()): Observation {
        if (previous == null || dataProvider != "NETATMO" || previous.dataProvider != "NETATMO" ||
            now - previous.observedAt >= smoothingWindow || abs(temperature - previous.temperature) >= smoothingLimit) return this
        return copy(temperature = ((temperature + previous.temperature) / 2 * 10).rnd() / 10)
    }

    companion object {
        /** Stations closer than this stand in for the user's own spot. */
        const val localRadiusKm = 10.0
        /** Farther than this, a station's reading isn't used for the temperature at all. */
        const val neighbourMaxKm = 80.0
        /** Tiered airport radius for regional convective/freezing present-weather codes. */
        const val skyFallbackMaxKm = 75.0
        /** Shares fitted at ~90 airports worldwide, held out by region (tools/score_neighbours.py). */
        val neighbourShares = listOf(0.60, 0.40, 0.35, 0.25)
        val neighbourIdwShares = listOf(0.75, 0.55, 0.40, 0.25)
        const val neighbourMaxGap = 6.0
        const val neighbourFadeHours = 12.0

        /** How much of the models' error at a station beyond `localRadiusKm` is carried to the spot. */
        fun neighbourShare(d: Double): Double = when {
            d < localRadiusKm -> 0.0
            d < 20 -> neighbourShares[0]
            d < 35 -> neighbourShares[1]
            d < 50 -> neighbourShares[2]
            d <= neighbourMaxKm -> neighbourShares[3]
            else -> 0.0
        }

        fun neighbourIdwShare(d: Double): Double = when {
            d < localRadiusKm -> 0.0
            d < 20 -> neighbourIdwShares[0]
            d < 35 -> neighbourIdwShares[1]
            d < 50 -> neighbourIdwShares[2]
            d <= neighbourMaxKm -> neighbourIdwShares[3]
            else -> 0.0
        }
        const val drizzleReachKm = 40.0
        const val smoothingWindow = 45.0 * 60
        const val smoothingLimit = 1.5
    }
}

interface ObservationProvider {
    suspend fun observation(near: Coordinate): Observation?
}

fun distanceKm(a: Coordinate, b: Coordinate): Double {
    val r = 6371.0
    val dLat = (b.latitude - a.latitude) * Math.PI / 180
    val dLon = (b.longitude - a.longitude) * Math.PI / 180
    val h = sin(dLat / 2) * sin(dLat / 2) +
        cos(a.latitude * Math.PI / 180) * cos(b.latitude * Math.PI / 180) * sin(dLon / 2) * sin(dLon / 2)
    return 2 * r * asin(min(1.0, sqrt(h)))
}

/** By day, home stations more than this above the forecast are taken to be in the sun. */
private const val sunWarmLimit = 2.5
/** Under sunny, light-wind conditions, home sensors without radiation shields warm faster. */
private const val solarSunWarmLimit = 1.8
private const val solarDampThreshold = 1.2
private const val solarLightWindMaxKmh = 12.0
/** At night, a home station more than this above the forecast is taken to be by a warm wall. */
private const val nightWarmLimit = 4.0
/** How long a station reading keeps pulling the forecast toward it. */
private const val nudgeHours = 6.0

fun median(values: List<Double>): Double? {
    if (values.isEmpty()) return null
    val v = values.sorted()
    return if (v.size % 2 == 1) v[v.size / 2] else (v[v.size / 2 - 1] + v[v.size / 2]) / 2
}

/**
 * Replaces the model's "now" with a station observation where the station has data, and eases
 * the next few forecast hours toward it.
 */
fun Forecast.applying(observation: Observation?): Forecast {
    val o = observation?.let { tieBroken(it) }?.copy() ?: return this
    val copy = deepCopy()
    val c = current.copy()
    // A sky reported by a station far away says nothing about the sky here, except regional storms/freezing precip.
    if (!o.skyIsLocal) {
        val skyKm = if (o.skyStationName == null) (o.distanceKm ?: Double.POSITIVE_INFINITY) else (o.skyDistanceKm ?: Double.POSITIVE_INFINITY)
        val keepRegionalSevere = skyKm <= Observation.skyFallbackMaxKm &&
            (o.condition == WeatherCondition.thunderstorm || o.condition == WeatherCondition.thunderstormHail ||
                o.condition == WeatherCondition.freezingRain || o.condition == WeatherCondition.freezingDrizzle)
        if (!keepRegionalSevere) {
            o.noteDrizzle(o.skyStationName ?: o.stationName, if (o.skyStationName == null) o.distanceKm else o.skyDistanceKm, o.condition)
            o.condition = null
            o.conditionText = null
        }
    }
    copy.observation = o
    if (o.condition != null) {
        val name = o.skyStationName ?: o.stationName
        val km = if (o.skyStationName == null) o.distanceKm else o.skyDistanceKm
        copy.skySource = WeatherFormat.plainStationName(name) +
            (km?.let { ", ${WeatherFormat.roughDistance(it)} away" } ?: "")
    }
    val sunnyLightWind = current.isDay &&
        (current.windSpeed ?: 99.0) < solarLightWindMaxKmh &&
        (current.condition == WeatherCondition.clear || current.condition == WeatherCondition.mainlyClear ||
            current.condition == WeatherCondition.partlyCloudy)
    // A home sensor in the sun can read 5-13° high; by day drop stations well above the forecast.
    val temps = o.stationTemperatures
    if (o.dataProvider == "NETATMO" && temps != null && temps.isNotEmpty()) {
        val limit = if (!current.isDay) nightWarmLimit else if (sunnyLightWind) solarSunWarmLimit else sunWarmLimit
        val shaded = temps.filter { it <= current.temperature + limit }
        if (shaded.isEmpty()) {
            o.temperature = Double.POSITIVE_INFINITY
        } else if (shaded.size < temps.size) {
            val mid = median(shaded.take(3))
            if (mid != null) o.temperature = (mid * 10).rnd() / 10
        }
    }
    if (o.dataProvider == "NETATMO" && sunnyLightWind && o.officialTemperature == null &&
        o.temperature.isFinite() && o.temperature > current.temperature + solarDampThreshold) {
        val excess = o.temperature - (current.temperature + solarDampThreshold)
        o.temperature = ((current.temperature + solarDampThreshold + 0.5 * excess) * 10).rnd() / 10
    }
    val pwsLimit = if ((o.stationTemperatures?.size ?: 0) >= 2) 5.0 else 2.5
    val implausible = o.dataProvider == "NETATMO" && !(abs(o.temperature - current.temperature) <= pwsLimit)
    if (!o.isLocal || implausible) {
        c.condition = o.condition ?: c.condition
        // A distant station still tells how far off the models are around here right now.
        val shift = o.neighbourShift
        val base = forecastTemperature(o.observedAt)
        if (!implausible && shift != null && base != null) {
            c.temperature += shift
            c.feelsLike += shift
            copy.current = c
            copy.hourly = nudged(Observation("", o.observedAt, base + shift), Observation.neighbourFadeHours)
            copy.daily = copy.dailyIncluding(c, c.time)
            return copy.dryIfGaugesSay(o)
        }
        copy.current = c
        return copy.dryIfGaugesSay(o)
    }
    c.temperature = o.temperature
    // Wind chill from the stronger of the station's wind and the forecast wind for this spot.
    val chillWind = max(o.windSpeed ?: 0.0, current.windSpeed ?: 0.0)
    val chill = FeelsLike.windChill(o.temperature, chillWind)
    val feels = o.feelsLike
    val kind = o.feelsLikeKind
    if (chill != null) {
        c.feelsLike = chill
        c.feelsLikeKind = FeelsLikeKind.windChill
    } else if (feels != null && kind != null && kind != FeelsLikeKind.windChill) {
        c.feelsLike = feels
        c.feelsLikeKind = kind
    } else {
        c.feelsLike = o.temperature
    }
    c.humidity = o.humidity ?: c.humidity
    c.windSpeed = o.windSpeed ?: c.windSpeed
    c.windGusts = o.windGusts ?: c.windGusts
    c.windDirection = o.windDirection ?: c.windDirection
    o.rainLastHourMm?.let { c.precipitation = it }
    c.condition = o.condition ?: c.condition
    c.time = o.observedAt
    copy.current = c
    copy.hourly = nudged(o)
    copy.daily = copy.dailyIncluding(c, o.observedAt)
    return copy.dryIfGaugesSay(o)
}

/**
 * Home stations may stand against a road-weather station up to 4.5° away, but as a group they run
 * warm on clear, still nights. Past `HyperlocalObservationProvider.tieBreakGap`, the side the
 * models' middle (midpoint of their spread at the reading's time) is closer to wins.
 */
fun Forecast.tieBroken(o: Observation): Observation {
    val official = o.officialTemperature
    if (o.dataProvider != "NETATMO" || official == null ||
        abs(o.temperature - official) <= HyperlocalObservationProvider.tieBreakGap) return o
    // A close group of home stations is the reading right here; an official station more than
    // `officialFarKm` away is somewhere else (12 Dec, 1:18 am in Milton: home stations 3-6 km away
    // all near 1-2° lost to Campbellville, 8 km away, at 0° because the models sat at -0.1°).
    // Only a loose group, where one may sit by a wall or in the sun, goes to the models.
    if (HyperlocalObservationProvider.isCloseGroup(o.stationTemperatures) &&
        (o.officialDistanceKm ?: 0.0) > HyperlocalObservationProvider.officialFarKm) return o
    val low = forecastValue(o.observedAt) { it.modelLow }
    val high = forecastValue(o.observedAt) { it.modelHigh }
    val models = (if (low != null && high != null) (low + high) / 2 else forecastTemperature(o.observedAt)) ?: return o
    if (abs(official - models) >= abs(o.temperature - models)) return o
    return o.copy(
        temperature = official, stationName = o.officialStationName ?: o.stationName,
        // One official station now, so the home stations' farthest distance no longer applies
        // (11 Dec, 10:32 pm: "Campbellville, 8–5 km away").
        distanceKm = o.officialDistanceKm, farthestKm = null, dataProvider = o.officialProvider,
        stationTemperatures = null, humidity = null, officialTemperature = null,
        setAsideHomeTemperature = o.temperature,
    )
}

/** Rain from a distant station or the model, when the rain gauges here are dry, becomes cloud. */
fun Forecast.dryIfGaugesSay(o: Observation): Forecast {
    if (!o.gaugesSayDry || current.temperature <= 1 || !current.condition.isRainLike) return this
    val copy = deepCopy()
    copy.current.condition = WeatherCondition.overcast
    copy.observation?.conditionText = null
    return copy
}

/** Today's high and low widened to take in the reading and the eased hours. */
fun Forecast.dailyIncluding(now: CurrentConditions, time: Epoch): List<DailyForecast> = daily.map { day ->
    val hours = hoursOn(day)
    if (hours.none { abs(it.time - time) < 3600 }) return@map day
    val d = day.copy()
    val temps = hours.map { it.temperature } + now.temperature
    val feels = hours.mapNotNull { it.feelsLike } + now.feelsLike
    if (hours.size >= 18) {
        val hiAllow = if (extremesIncludePeak == true) ModelBlend.highAllowance else 0.0
        val loAllow = if (extremesIncludePeak == true) ModelBlend.lowAllowance else 0.0
        d.high = max(hours.maxOf { it.temperature } + hiAllow, now.temperature)
        d.low = min(hours.minOf { it.temperature } - loAllow, now.temperature)
        if (d.feelsLikeHigh != null) d.feelsLikeHigh = feels.max()
        if (d.feelsLikeLow != null) d.feelsLikeLow = feels.min()
    } else {
        d.high = max(d.high, temps.max())
        d.low = min(d.low, temps.min())
        d.feelsLikeHigh = d.feelsLikeHigh?.let { max(it, feels.max()) }
        d.feelsLikeLow = d.feelsLikeLow?.let { min(it, feels.min()) }
    }
    d
}

/** Linearly interpolates a numeric hourly field at `time`. */
private fun Forecast.forecastValue(time: Epoch, extract: (HourlyForecast) -> Double?): Double? {
    val i = hourly.indexOfLast { it.time <= time }
    if (i < 0) return hourly.firstOrNull()?.let(extract)
    val a = hourly[i]
    val va = extract(a) ?: return null
    if (i + 1 >= hourly.size) return va
    val vb = extract(hourly[i + 1]) ?: return va
    val span = hourly[i + 1].time - a.time
    if (span <= 0) return va
    val f = min(1.0, max(0.0, (time - a.time) / span))
    return va + (vb - va) * f
}

/** The hourly forecast's temperature at `time`, read between the two hours around it. */
fun Forecast.forecastTemperature(time: Epoch): Double? = forecastValue(time) { it.temperature }

/**
 * Nudges temperature, feels-like, dew point, humidity and wind over the next `nudgeHours`
 * toward the observation, so the hourly curve starts where the station is.
 */
fun Forecast.nudged(observation: Observation, fadeHours: Double = nudgeHours): List<HourlyForecast> {
    val time = observation.observedAt
    val baseTemp = forecastTemperature(time) ?: return hourly
    val tempGap = observation.temperature - baseTemp

    val obsHumidity = observation.humidity?.let { min(100.0, max(0.0, it)) }
    val obsDewPoint = obsHumidity?.let { FeelsLike.dewPoint(observation.temperature, it) }
    val baseHumidity = forecastValue(time) { it.humidity }
    val baseDewPoint = forecastValue(time) { it.dewPoint }
    val humidityGap = if (obsHumidity != null && baseHumidity != null) obsHumidity - baseHumidity else null
    val dewPointGap = if (obsDewPoint != null && baseDewPoint != null) obsDewPoint - baseDewPoint else null

    // Home wind sensors are usually sheltered and read low, so only an official station's wind steers.
    val officialWind = observation.dataProvider != "NETATMO"
    val baseWind = forecastValue(time) { it.windSpeed }
    val windGap = if (officialWind && observation.windSpeed != null && baseWind != null) observation.windSpeed!! - baseWind else null
    val baseGusts = forecastValue(time) { it.windGusts }
    val gustsGap = if (officialWind && observation.windGusts != null && baseGusts != null) observation.windGusts!! - baseGusts else null

    return hourly.map { hour ->
        val hoursAhead = (hour.time - time) / 3600
        if (hoursAhead <= -1) return@map hour
        val share = max(0.0, 1 - max(hoursAhead, 0.0) / fadeHours)
        if (share <= 0) return@map hour
        val h = hour.copy()
        val regimeShift = if (current.isDay != hour.isDay) 0.5 else 1.0
        val tempShare = share * regimeShift
        h.temperature += tempGap * tempShare
        h.feelsLike = h.feelsLike?.let { it + tempGap * tempShare }
        h.modelLow = h.modelLow?.let { it + tempGap * tempShare }
        h.modelHigh = h.modelHigh?.let { it + tempGap * tempShare }
        val dp = h.dewPoint
        val hum = h.humidity
        if (dewPointGap != null && dp != null) {
            val nudgedDP = min(h.temperature, dp + dewPointGap * share)
            h.dewPoint = nudgedDP
            h.humidity = FeelsLike.relativeHumidity(h.temperature, nudgedDP)
        } else if (humidityGap != null && hum != null) {
            val nudgedHum = min(100.0, max(0.0, hum + humidityGap * share))
            h.humidity = nudgedHum
            if (h.dewPoint != null) h.dewPoint = FeelsLike.dewPoint(h.temperature, nudgedHum)
        }
        val w = h.windSpeed
        if (windGap != null && w != null) h.windSpeed = max(0.0, w + windGap * share)
        val g = h.windGusts
        if (gustsGap != null && g != null) h.windGusts = max(h.windSpeed ?: 0.0, g + gustsGap * share)
        h
    }
}

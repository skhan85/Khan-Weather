package com.khanweather.core

import kotlinx.serialization.Serializable
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** A point on Earth. Rounded to 4 decimals (about 11 m) before it is sent to any provider. */
@Serializable
data class Coordinate(val latitude: Double, val longitude: Double) {
    val rounded: Coordinate
        get() = Coordinate((latitude * 10_000).rnd() / 10_000, (longitude * 10_000).rnd() / 10_000)

    companion object {
        /** Used when location access is denied or not yet available. */
        val fallback = Coordinate(43.6532, -79.3832) // Toronto
    }
}

@Serializable
data class CurrentConditions(
    var time: Epoch,
    var temperature: Double,
    var feelsLike: Double,
    var feelsLikeKind: FeelsLikeKind,
    var humidity: Double? = null,
    var windSpeed: Double? = null,      // km/h
    var windDirection: Double? = null,  // degrees
    var precipitation: Double? = null,  // mm
    var condition: WeatherCondition,
    var isDay: Boolean,
    /** Sea-level pressure, hPa. */
    var pressure: Double? = null,
    var windGusts: Double? = null,      // km/h
)

@Serializable
data class HourlyForecast(
    var time: Epoch,
    var temperature: Double,
    var feelsLike: Double? = null,
    var precipitationProbability: Double? = null,
    /** Precipitation in the hour, mm. */
    var precipitation: Double? = null,
    var condition: WeatherCondition,
    /** False between sunset and sunrise, so clear hours show a moon instead of a sun. */
    var isDay: Boolean = true,
    var humidity: Double? = null,
    var dewPoint: Double? = null,
    var windSpeed: Double? = null,
    var windGusts: Double? = null,
    var windDirection: Double? = null,
    var uvIndex: Double? = null,
    /** mm */
    var rain: Double? = null,
    /** cm */
    var snowfall: Double? = null,
    /** metres */
    var visibility: Double? = null,
    var pressure: Double? = null,
    /** Coldest and warmest model temperature, °C (North America only). */
    var modelLow: Double? = null,
    var modelHigh: Double? = null,
    var modelCount: Int? = null,
    var modelsWet: Int? = null,
    var modelsFreezing: Int? = null,
    /** Each model's rain or snow this hour, mm, keyed by `WeatherModel.raw` (the Models list). */
    var modelPrecipitation: Map<String, Double>? = null,
    /** Each model's temperature this hour, °C, keyed by `WeatherModel.raw`. */
    var modelTemperatures: Map<String, Double>? = null,
    /** Share of ensemble runs wet (0-100) and its weight, used once by ModelBlend.applyingEnsembleChance. */
    var ensembleWetShare: Double? = null,
    var ensembleWeight: Double? = null,
) {
    /** What a precipitation chance for this hour would be. */
    val precipitationKind: PrecipitationKind
        get() = PrecipitationKind.guess(rain, snowfall, condition, temperature, temperature)

    /** True when both rain and snow are expected in meaningful amounts this hour. */
    val isMixedPrecipitation: Boolean
        get() = condition.isPrecipitation && (rain ?: 0.0) >= 0.2 && (snowfall ?: 0.0) >= 0.2

    /**
     * Makes this hour's rain and snow match `type`: pure rain/snow moves all water to one side;
     * `mixed` splits water between rain (mm) and snow (cm) by `snowShare`. Freezing rain is left alone.
     */
    fun setPrecipitationType(type: PrecipitationKind, snowShare: Double? = null) {
        if (condition == WeatherCondition.freezingRain || condition == WeatherCondition.freezingDrizzle) return
        val water = max(precipitation ?: 0.0, (rain ?: 0.0) + (snowfall ?: 0.0) * 0.7)
        if (type == PrecipitationKind.mixed) {
            val share = min(0.8, max(0.2, snowShare ?: 0.5))
            condition = condition.converted(if (share >= 0.5) PrecipitationKind.snow else PrecipitationKind.rain)
            if (water <= 0) return
            snowfall = (water * share) / 0.7
            rain = water * (1.0 - share)
            return
        }
        condition = condition.converted(type)
        if (water <= 0) return
        if (type == PrecipitationKind.snow) {
            snowfall = water / 0.7; rain = 0.0
        } else {
            rain = water; snowfall = 0.0
        }
    }

    /** Upgrades dry sky conditions when ensemble precipitation is likely (avoids cloud + high PoP). */
    fun promoteLikelyPrecipitation(snowShare: Double? = null) {
        if (condition.isWetOrStorm) return
        val pop = precipitationProbability ?: 0.0
        val precip = max(precipitation ?: 0.0, (rain ?: 0.0) + (snowfall ?: 0.0) * 0.7)
        if (pop < 50.0 && !(precip >= 0.2 && pop >= 35.0)) return
        condition = when (precipitationKind) {
            PrecipitationKind.snow -> WeatherCondition.snow
            PrecipitationKind.rain -> WeatherCondition.rain
            PrecipitationKind.mixed -> {
                val share = snowShare ?: if (temperature <= 1.5) 0.5 else 0.0
                if (share >= 0.5) WeatherCondition.snow else WeatherCondition.rain
            }
        }
    }
}

@Serializable
data class DailyForecast(
    var date: Epoch,
    var high: Double,
    var low: Double,
    var feelsLikeHigh: Double? = null,
    var feelsLikeLow: Double? = null,
    var precipitationProbability: Double? = null,
    var condition: WeatherCondition,
    /** Total rain and showers for the day, in mm. */
    var rainSum: Double? = null,
    /** Total snowfall for the day, in cm. */
    var snowfallSum: Double? = null,
    /** "Rain then snow" and the like. */
    var summary: String? = null,
    var sunrise: Epoch? = null,
    var sunset: Epoch? = null,
    var uvIndexMax: Double? = null,
    var windSpeedMax: Double? = null,
    var windGustsMax: Double? = null,
    var windDirectionDominant: Double? = null,
    var precipitationHours: Double? = null,
    /** How far apart the blended models are over the day, on average, °C. */
    var modelSpread: Double? = null,
    var phaseHighLift: Double? = null,
    var phaseLowDrop: Double? = null,
    /** How far below and above the shown high (and low) the models' own highs (lows) reach, °C,
     *  from `ModelBlend.likelySpread`. null without a blend. */
    var highRangeDown: Double? = null,
    var highRangeUp: Double? = null,
    var lowRangeDown: Double? = null,
    var lowRangeUp: Double? = null,
) {
    /** The likely high, `high` widened by the models' spread: (lowest, highest) in °C. */
    val likelyHigh: Pair<Double, Double>?
        get() { val a = highRangeDown ?: return null; val b = highRangeUp ?: return null; return (high - a) to (high + b) }

    /** The likely low, the same way. */
    val likelyLow: Pair<Double, Double>?
        get() { val a = lowRangeDown ?: return null; val b = lowRangeUp ?: return null; return (low - a) to (low + b) }

    /** "High 3° to 6°, low -2° to 0°": the parts whose ends differ by at least 2° as shown, or null. */
    fun likelyRangeText(unit: TemperatureUnit = UnitSettings.current.temperature): String? {
        fun part(name: String, r: Pair<Double, Double>?): String? {
            r ?: return null
            if (unit.convert(r.second).rndInt() - unit.convert(r.first).rndInt() < 2) return null
            return "$name ${WeatherFormat.temperature(r.first, unit)} to ${WeatherFormat.temperature(r.second, unit)}"
        }
        val parts = listOfNotNull(part("high", likelyHigh), part("low", likelyLow))
        if (parts.isEmpty()) return null
        return parts.joinToString(", ").replaceFirstChar { it.uppercase() }
    }

    /** Sure when the models are within about 2°, unsure past about 4°. */
    val confidence: ForecastConfidence?
        get() {
            val s = modelSpread ?: return null
            if (s <= 2.5) return ForecastConfidence.sure
            if (s <= 4.5) return ForecastConfidence.fair
            return ForecastConfidence.unsure
        }

    val precipitationKind: PrecipitationKind
        get() = PrecipitationKind.guess(rainSum, snowfallSum, condition, low, high)

    /** True when the day brings both rain and snow. */
    val isMixedPrecipitation: Boolean
        get() = condition.isPrecipitation && (((rainSum ?: 0.0) >= 0.2 && (snowfallSum ?: 0.0) >= 0.2) || summary != null)
}

/** Snow and the water it melts to. The app counts 0.7 mm of water per cm of snow (about 14:1),
 *  what Great Lakes airports measured on snow days at or below 0 °C (13.8:1 over 360 days,
 *  tools/score_snow_ratio.py). Open-Meteo's snowfall is 7:1 (0.7 cm per mm of water), half that,
 *  so its centimetres are converted when they come in. The models' rain-or-snow vote still reads
 *  their own snowfall. */
object SnowWater {
    const val MM_PER_CM = 0.7
    /** Open-Meteo snowfall (cm at 7:1) as the app's snow (cm at 14:1). */
    fun fromOpenMeteo(cm: Double): Double = cm / 0.7 / MM_PER_CM
    fun fromOpenMeteo(cm: Double?): Double? = cm?.let { fromOpenMeteo(it) }
}

/** Fifteen minutes of precipitation from the short-range forecast. */
@Serializable
data class PrecipitationSlot(
    val time: Epoch,
    /** Total precipitation in mm (water equivalent). */
    val precipitation: Double,
    /** Rain in mm. */
    val rain: Double = 0.0,
    /** Snowfall in cm. */
    val snowfall: Double = 0.0,
) {
    val isWet: Boolean get() = precipitation >= wetThreshold || snowfall >= 0.1

    /**
     * Rain makes up most of the slot (snow as water, 1 cm to 0.7 mm, no more than the rain). Open-Meteo
     * puts a trace of snow into wet slots near freezing; that doesn't make it snow that dry home gauges could have missed.
     */
    val isMostlyRain: Boolean get() = snowfall * 0.7 <= rain

    /** Rain, snow, or both by water share: mixed only when each is at least 30%. */
    val kind: PrecipitationKind get() = kindOf(rain, snowfall)

    /**
     * How hard it's coming down, 0..1, in thirds matching Environment Canada's bands and the chart's
     * Light / Moderate / Heavy lines: rain heavy from 7.6 mm/h, snow heavy from 1 cm/h.
     */
    val intensity: Double
        get() {
            fun scale(rate: Double, moderate: Double, heavy: Double): Double = when {
                rate <= 0 -> 0.0
                rate < moderate -> rate / moderate / 3
                rate < heavy -> 1.0 / 3 + (rate - moderate) / (heavy - moderate) / 3
                else -> kotlin.math.min(1.0, 2.0 / 3 + (rate - heavy) / heavy / 3)
            }
            val rainRate = kotlin.math.max(rain, if (snowfall > 0) 0.0 else precipitation) * 4
            return kotlin.math.max(scale(rainRate, 2.5, 7.6), scale(snowfall * 4, 0.5, 1.0))
        }

    companion object {
        const val wetThreshold = 0.1

        fun kindOf(rain: Double, snowfall: Double): PrecipitationKind {
            val snowWater = snowfall * 0.7
            val total = rain + snowWater
            if (total <= 0) return PrecipitationKind.rain
            val share = snowWater / total
            return if (share >= 0.7) PrecipitationKind.snow else if (share <= 0.3) PrecipitationKind.rain else PrecipitationKind.mixed
        }
    }
}

class ForecastException(message: String) : Exception(message)

@Serializable
data class Forecast(
    var location: Coordinate,
    var timeZoneIdentifier: String,
    var current: CurrentConditions,
    var hourly: List<HourlyForecast>,
    var daily: List<DailyForecast>,
    var source: String,
    var fetchedAt: Epoch,
    /** Set when `current` comes from a real station observation rather than the forecast model. */
    var observation: Observation? = null,
    /** The next couple of hours in 15-minute steps. */
    var minutely: List<PrecipitationSlot> = emptyList(),
    /** Set when the radar changed "now". */
    var radar: RadarNow? = null,
    /** Where "now"'s sky came from, for the caption. nil means the forecast. */
    var skySource: String? = null,
    /** The model's own hours from yesterday 00:00 through today, unblended. */
    var recentHours: List<HourlyForecast>? = null,
    /** True when the daily highs and lows include the between-hours allowance. */
    var extremesIncludePeak: Boolean? = null,
    /** What radar, the models and reports each said about the next two hours (chips under Next 2 hours). */
    var nowcastEvidence: NowcastEvidence? = null,
    /** Rain or snow the Now card showed here earlier today (`FellToday`), for today's row. */
    var fellToday: FellToday? = null,
    /** Rain or snow two or more airports nearby reported earlier today (`TodayReports`). */
    var reportedToday: ReportedToday? = null,
) {
    /** A copy whose lists and nested values can be changed without touching this one. */
    fun deepCopy(): Forecast = copy(
        current = current.copy(),
        hourly = hourly.map { it.copy() },
        daily = daily.map { it.copy() },
        observation = observation?.copy(),
    )

    val cal: Cal get() = Cal(timeZoneIdentifier)

    /** The next `count` hours, starting with the hour that contains `date`. */
    fun upcomingHours(date: Epoch = nowEpoch(), count: Int = 24): List<HourlyForecast> =
        hourly.filter { it.time + 3600 > date }.take(count)

    /** The hours left today in the forecast's time zone, from the current one (for when to wear sunscreen and today's UV peak). */
    fun restOfTodayHours(date: Epoch = nowEpoch()): List<HourlyForecast> =
        upcomingHours(date, 24).filter { cal.isSameDay(it.time, date) }

    /**
     * The next hours, with the first one showing current conditions (the same numbers as the
     * "now" card) instead of the forecast for that hour.
     */
    fun hoursStartingNow(date: Epoch = nowEpoch(), count: Int = 24,
                         unit: TemperatureUnit = UnitSettings.current.temperature): List<HourlyForecast> {
        val hours = upcomingHours(date, maxOf(count, 48)).map { it.copy() }
        if (hours.isEmpty()) return hours
        val c = current
        val h0 = hours[0]
        h0.temperature = c.temperature
        h0.feelsLike = c.feelsLike
        h0.condition = c.condition
        h0.isDay = c.isDay
        h0.humidity = c.humidity ?: h0.humidity
        h0.windSpeed = c.windSpeed ?: h0.windSpeed
        h0.windDirection = c.windDirection ?: h0.windDirection
        h0.windGusts = c.windGusts ?: h0.windGusts
        val aligned = alignDisplayedExtremes(hours, date, skipFirst = true)
        return withoutRoundingBlips(aligned, unit, dayExtremeTimes(date)).take(count)
    }

    /** The hours of `day` as displayed on the Day screen, smoothed with the same extreme protections. */
    fun displayHours(day: DailyForecast, date: Epoch = nowEpoch(),
                     unit: TemperatureUnit = UnitSettings.current.temperature): List<HourlyForecast> {
        val hrs = hoursOn(day).map { it.copy() }
        if (hrs.isEmpty()) return hrs
        if (abs(current.time - date) < 3600) {
            val h0 = hrs.firstOrNull { it.time <= date && it.time + 3600 > date }
            if (h0 != null) {
                val c = current
                h0.temperature = c.temperature
                h0.feelsLike = c.feelsLike
                h0.condition = c.condition
                h0.isDay = c.isDay
                h0.humidity = c.humidity ?: h0.humidity
                h0.windSpeed = c.windSpeed ?: h0.windSpeed
                h0.windDirection = c.windDirection ?: h0.windDirection
                h0.windGusts = c.windGusts ?: h0.windGusts
            }
        }
        val aligned = alignDisplayedExtremes(hrs, date, skipFirst = false)
        return withoutRoundingBlips(aligned, unit, dayExtremeTimes(date))
    }

    /**
     * Aligns each day's warmest displayed hour with `day.high` when `extremesIncludePeak` is true
     * so the Now summary, hourly curve, and daily rows agree.
     */
    private fun alignDisplayedExtremes(hours: List<HourlyForecast>, date: Epoch, skipFirst: Boolean): List<HourlyForecast> {
        if (extremesIncludePeak != true || hours.isEmpty()) return hours
        val out = hours.map { it.copy() }
        val hasActiveNow = abs(current.time - date) < 3600
        fun isLockedNow(idx: Int): Boolean {
            if (skipFirst && idx == 0) return true
            return hasActiveNow && out[idx].time <= date && out[idx].time + 3600 > date
        }
        val extremes = dayExtremeTimes(date)
        for (day in displayDaily(date)) {
            val dayHours = hoursOn(day)
            val dayTimes = dayHours.map { it.time }.toSet()
            val peak = highHours(day).maxByOrNull { it.temperature }
            if (peak != null) {
                val idx = out.indexOfFirst { it.time == peak.time }
                if (idx >= 0 && !isLockedNow(idx)) {
                    val delta = day.high - out[idx].temperature
                    if (delta > 0 && delta <= 2.5) {
                        // Lift the hours either side too, tapering off, so the peak meets the day's
                        // high without a one-hour spike; the day's other extremes and "now" stay.
                        for ((offset, share) in PEAK_LIFT_SHARES) {
                            val j = idx + offset
                            if (j !in out.indices || out[j].time !in dayTimes || isLockedNow(j)) continue
                            if (offset != 0 && out[j].time in extremes) continue
                            out[j].temperature += delta * share
                            out[j].feelsLike = out[j].feelsLike?.let { it + delta * share }
                        }
                        out[idx].temperature = day.high
                    }
                }
            }
        }
        // The same for tonight's low: the coldest hour tonight meets the Now card's low, so the
        // sentence and the curve agree with "L: -1°". Only the between-hours allowance.
        val tonight = tonightHours(date)
        val tonightTimes = tonight.map { it.time }.toSet()
        val low = displayDay(date)?.low
        val trough = tonight.minByOrNull { it.temperature }
        if (low != null && trough != null) {
            val idx = out.indexOfFirst { it.time == trough.time }
            if (idx >= 0 && !isLockedNow(idx)) {
                val delta = out[idx].temperature - low
                if (delta > 0 && delta <= ModelBlend.lowAllowance + 0.5) {
                    for ((offset, share) in PEAK_LIFT_SHARES) {
                        val j = idx + offset
                        if (j !in out.indices || out[j].time !in tonightTimes || isLockedNow(j)) continue
                        if (offset != 0 && out[j].time in extremes) continue
                        out[j].temperature -= delta * share
                        out[j].feelsLike = out[j].feelsLike?.let { it - delta * share }
                    }
                    out[idx].temperature = low
                }
            }
        }
        return out
    }

    /** How much of the lift to the day's high each hour around the peak gets (`alignDisplayedExtremes`). */
    private val PEAK_LIFT_SHARES: List<Pair<Int, Double>> get() = listOf(-2 to 0.3, -1 to 0.65, 0 to 1.0, 1 to 0.65, 2 to 0.3)

    /** The hour of each day's highest and lowest temperature, and of tonight's low. */
    fun dayExtremeTimes(date: Epoch = nowEpoch()): Set<Epoch> {
        val calendar = cal
        // Group by day, looking up a day's bounds only when an hour falls outside the last ones.
        val byDay = linkedMapOf<Epoch, MutableList<HourlyForecast>>()
        var dayStart = Double.POSITIVE_INFINITY
        var dayEnd = Double.NEGATIVE_INFINITY
        for (h in hourly) {
            if (h.time < dayStart || h.time >= dayEnd) {
                dayStart = calendar.startOfDay(h.time)
                dayEnd = calendar.addingDays(dayStart, 1)
            }
            byDay.getOrPut(dayStart) { mutableListOf() }.add(h)
        }
        val out = mutableSetOf<Epoch>()
        for (hours in byDay.values) {
            hours.maxByOrNull { it.temperature }?.let { out.add(it.time) }
            highSubset(hours, calendar).maxByOrNull { it.temperature }?.let { out.add(it.time) }
            hours.minByOrNull { it.temperature }?.let { out.add(it.time) }
        }
        tonightHours(date).minByOrNull { it.temperature }?.let { out.add(it.time) }
        return out
    }

    /** The forecast hour that contains `date`. */
    fun hour(date: Epoch = nowEpoch()): HourlyForecast? = upcomingHours(date, 1).firstOrNull()

    /** Today's row of the daily forecast, in the place's time zone. */
    fun day(date: Epoch = nowEpoch()): DailyForecast? {
        val calendar = cal
        return daily.firstOrNull { calendar.isSameDay(it.date, date) } ?: daily.firstOrNull()
    }

    private fun tonightHours(date: Epoch): List<HourlyForecast> {
        val calendar = cal
        val startOfToday = calendar.startOfDay(date)
        val start: Epoch
        val end: Epoch
        if (calendar.hour(date) < 6) {
            start = date
            end = startOfToday + 9 * 3600
        } else {
            start = max(date, startOfToday + 18 * 3600)
            end = startOfToday + 33 * 3600
        }
        val from = start - 3599
        if (abs(current.time - date) < 3600) {
            val future = hourly.filter { it.time > max(date, from) && it.time <= end }
            if (future.isNotEmpty()) return future
        }
        return hourly.filter { it.time >= from && it.time <= end }
    }

    /**
     * Lowest forecast temperature tonight: from 6 PM (or `date`, if later) through 9 AM tomorrow.
     * Before 6 AM "tonight" is the night we're in, so the window is `date` through 9 AM today.
     */
    fun tonightLow(date: Epoch = nowEpoch()): Double? =
        tonightHours(date).map { it.temperature }.minOrNull()

    /**
     * A saved forecast shown later: "now" moves to the forecast hour for `date`, since the old
     * station reading and radar no longer describe it.
     */
    fun rolledForward(date: Epoch = nowEpoch()): Forecast {
        if (date - current.time <= 3600) return this
        val h = hour(date) ?: return this
        val copy = deepCopy()
        copy.current = CurrentConditions(date, h.temperature, h.feelsLike ?: h.temperature, FeelsLikeKind.apparent,
            h.humidity, h.windSpeed, h.windDirection, h.precipitation, h.condition, h.isDay, null, h.windGusts)
        copy.observation = null
        copy.radar = null
        copy.skySource = null
        return copy
    }

    /**
     * The daily rows as every screen and the widget show them: today's low is tonight's low,
     * never above today's high.
     */
    /** Tomorrow's high and low as the daily list shows them, written down for "How we did". */
    fun appTomorrow(date: Epoch = nowEpoch()): Pair<Double, Double>? {
        val i = todayIndex(date) ?: return null
        val rows = displayDaily(date)
        if (i + 1 >= rows.size) return null
        return rows[i + 1].high to rows[i + 1].low
    }

    /** The likely snow for a row of `displayDaily` ("2–5 cm" where the models differ), from the
     *  hours still to come that day: `ModelBlend.likelySnow`. */
    fun likelySnow(row: DailyForecast, date: Epoch = nowEpoch()): Pair<Double, Double>? {
        val snow = row.snowfallSum ?: return null
        if (snow < 1) return null
        val hours = hoursOn(row).filter { it.time + 3600 > date }
        if (hours.isEmpty() || hours.any { it.modelPrecipitation == null }) return null
        val totals = mutableMapOf<String, Double>(); val counts = mutableMapOf<String, Int>()
        for (h in hours) for ((m, mm) in h.modelPrecipitation ?: emptyMap()) {
            totals[m] = (totals[m] ?: 0.0) + mm
            counts[m] = (counts[m] ?: 0) + 1
        }
        val full = totals.filter { counts[it.key] == hours.size }.values.toList()
        val water = hours.sumOf { it.precipitation ?: 0.0 }
        return ModelBlend.likelySnow(snow, water, full)
    }

    fun displayDaily(date: Epoch = nowEpoch()): List<DailyForecast> {
        val todayIndex = todayIndex(date) ?: return daily
        val rows = daily.map { it.copy() }.toMutableList()
        // A mild night left over from yesterday isn't the day's high (see `highHours`).
        for (i in rows.indices) {
            val daytime = highHours(rows[i])
            if (daytime.size >= hoursOn(rows[i]).size) continue
            val warmest = daytime.maxOfOrNull { it.temperature } ?: continue
            val allowance = if (extremesIncludePeak == true) ModelBlend.highAllowance else 0.0
            rows[i].high = min(rows[i].high, warmest + allowance)
        }
        rows[todayIndex] = restOfToday(rows[todayIndex], date)
        // What's falling now, or fell here earlier today, is part of today (iOS, 25 Dec flurries).
        val fallingNow = if (kotlin.math.abs(current.time - date) < 7200 && current.condition.isPrecipitation)
            current.condition else null
        val wet = fallingNow ?: fellToday?.takeIf { it.covers(this, date) }?.condition
            ?: reportedToday?.takeIf { it.day == FellToday.dayKey(date, cal) }?.condition
        if (wet != null && !rows[todayIndex].condition.isPrecipitation) {
            rows[todayIndex].condition = when (wet) {
                WeatherCondition.snow, WeatherCondition.snowGrains -> WeatherCondition.snowShowers
                WeatherCondition.rain -> WeatherCondition.rainShowers
                else -> wet
            }
        }
        val tonight = tonightLow(date)
        if (tonight != null) {
            val allowance = if (extremesIncludePeak == true) ModelBlend.lowAllowance else 0.0
            var low = tonight - allowance
            if (abs(current.time - date) < 7200) {
                low = min(low, current.temperature)
            }
            val endOfToday = cal.addingDays(cal.startOfDay(date), 1)
            val from = if (abs(current.time - date) < 3600) date + 1.0 else date - 3599
            val remMin = hourly.filter { it.time >= from && it.time <= endOfToday }.map { it.temperature }.minOrNull()
            if (remMin != null) {
                low = min(low, remMin - allowance)
            }
            rows[todayIndex].low = min(low, rows[todayIndex].high)
        }
        return rows
    }

    /**
     * Today's row counts only what's left of today, from the hour we're in, like the Today and
     * tonight cards and the hourly curve. Without this, rain or snow that ended before you looked
     * kept today's chance high: on 15 Dec 2026 at 7:33 AM Milton's list said 77% and 2 mm of
     * snow for today, from flurries that ended by 1 AM, while Morning to Overnight and the
     * hourly Rain tab showed a dry, cloudy day. The chance is the day recipe (`dailyChance`)
     * over the rest of the day's model totals, never below the wettest hour left; the amounts
     * drop what fell in the past hours; the icon is re-picked from the hours left.
     */
    internal fun restOfToday(day: DailyForecast, date: Epoch): DailyForecast {
        val all = hoursOn(day)
        val rest = all.filter { it.time + 3600 > date }
        if (rest.isEmpty() || rest.size >= all.size) return day
        val past = all.filter { it.time + 3600 <= date }
        val d = day.copy()
        val peak = rest.mapNotNull { it.precipitationProbability }.maxOrNull()
        val totals = mutableMapOf<String, Double>()
        val counts = mutableMapOf<String, Int>()
        for (h in rest) {
            for ((model, mm) in h.modelPrecipitation ?: emptyMap()) {
                totals[model] = (totals[model] ?: 0.0) + mm
                counts[model] = (counts[model] ?: 0) + 1
            }
        }
        val full = totals.filter { counts[it.key] == rest.size }
        ModelBlend.dailyChance(peak, full.values.count { it >= ModelBlend.wetDayMm }, full.size, 0)?.let { blended ->
            var chance = blended
            day.precipitationProbability?.let { chance = min(chance, it) }
            peak?.let { chance = max(chance, it) }
            d.precipitationProbability = chance
        }
        d.rainSum?.let { rain -> d.rainSum = max(0.0, rain - past.sumOf { it.rain ?: 0.0 }) }
        d.snowfallSum?.let { snow -> d.snowfallSum = max(0.0, snow - past.sumOf { it.snowfall ?: 0.0 }) }
        d.precipitationHours?.let { wet ->
            d.precipitationHours = max(0.0, wet - past.count { (it.precipitation ?: 0.0) >= 0.1 })
        }
        return headline(d, rest)
    }

    fun displayDay(date: Epoch = nowEpoch()): DailyForecast? {
        val rows = displayDaily(date)
        return todayIndex(date)?.let { rows[it] } ?: rows.firstOrNull()
    }

    private fun todayIndex(date: Epoch): Int? {
        val calendar = cal
        val i = daily.indexOfFirst { calendar.isSameDay(it.date, date) }
        return if (i >= 0) i else null
    }

    /** The hours that fall on `day`'s date in the forecast's time zone. */
    fun hoursOn(day: DailyForecast): List<HourlyForecast> {
        val calendar = cal
        // Two calendar lookups for the day's bounds, not one per hour: this runs for every day row
        // on every redraw, and with 14 days of hours a per-hour lookup made the app lag.
        val start = calendar.startOfDay(day.date)
        val end = calendar.addingDays(start, 1)
        return hourly.filter { it.time >= start && it.time < end }
    }

    /**
     * The hours a day's high is read from: all of them, except when the hours before 6 am were
     * warmer than all of the daytime (mild air left over from yesterday ahead of a cold front).
     * Then the high is the daytime high (7 Dec 2026: 13° at midnight, 5° all day, "H: 14°").
     */
    fun highHours(day: DailyForecast): List<HourlyForecast> = highSubset(hoursOn(day), cal)

    private fun highSubset(hours: List<HourlyForecast>, calendar: Cal): List<HourlyForecast> {
        // `hours` are one day's, so daytime is everything from that day's 6 am.
        val first = hours.firstOrNull() ?: return hours
        val sixAM = calendar.settingHour(first.time, DAYTIME_START_HOUR)
        val daytime = hours.filter { it.time >= sixAM }
        val dayMax = daytime.maxOfOrNull { it.temperature } ?: return hours
        val nightMax = hours.filter { it.time < sixAM }.maxOfOrNull { it.temperature } ?: return hours
        return if (nightMax > dayMax + 0.5) daytime else hours
    }

    private val DAYTIME_START_HOUR: Int get() = 6

    /** Open-Meteo's daily weather code is the worst hour of the day; re-pick each day's headline. */
    fun withDailyHeadlines(): Forecast {
        val copy = deepCopy()
        copy.daily = daily.map { headline(it, hoursOn(it)) }
        return copy
    }

    /**
     * One day's headline and "Rain then snow" summary, picked from `hours` (the day's, or for
     * today's displayed row the hours left).
     */
    internal fun headline(day: DailyForecast, hours: List<HourlyForecast>): DailyForecast {
        val d = day.copy(summary = null)
        if (!d.condition.isWetOrStorm || hours.isEmpty()) return d
        val wetHours = hours.count { (it.precipitation ?: 0.0) >= 0.1 }
        // The amounts come from the hours themselves where they carry them: on 27 Dec today's row
        // showed snow at 21% while Afternoon and Evening were dry clouds at 15% and 11%, because
        // the day's snow total, less what the past hours had, left more than the hours to come held.
        val dayTotal = (d.rainSum ?: 0.0) + (d.snowfallSum ?: 0.0) * 0.7
        val total = if (hours.any { it.rain != null || it.snowfall != null })
            minOf(dayTotal, hours.sumOf { (it.rain ?: 0.0) + (it.snowfall ?: 0.0) * 0.7 })
        else dayTotal
        val substantial = total >= 1 || wetHours >= 3
        if ((d.precipitationProbability ?: 100.0) < headlineChance && !substantial) {
            d.condition = dryHeadline(hours)
            return d
        }
        val wet = hours.filter { (it.precipitation ?: 0.0) >= 0.1 || (it.snowfall ?: 0.0) > 0 || (it.rain ?: 0.0) > 0 }
        val kinds = wet.map { h ->
            when {
                (h.snowfall ?: 0.0) > 0 && (h.rain ?: 0.0) <= 0 -> PrecipitationKind.snow
                (h.rain ?: 0.0) > 0 && (h.snowfall ?: 0.0) <= 0 -> PrecipitationKind.rain
                else -> if (h.temperature <= 1) PrecipitationKind.snow else PrecipitationKind.rain
            }
        }
        val first = kinds.firstOrNull() ?: return d
        val last = kinds.last()
        val hasRain = PrecipitationKind.rain in kinds
        val hasSnow = PrecipitationKind.snow in kinds
        if (hasRain && hasSnow) {
            d.summary = when {
                first == PrecipitationKind.rain && last == PrecipitationKind.snow -> "Rain then snow"
                first == PrecipitationKind.snow && last == PrecipitationKind.rain -> "Snow then rain"
                else -> "Rain and snow"
            }
            val snowHours = kinds.count { it == PrecipitationKind.snow }
            d.condition = if (snowHours * 2 > kinds.size) WeatherCondition.snow else WeatherCondition.rain
        } else if (hasRain && (d.condition == WeatherCondition.snow || d.condition == WeatherCondition.snowShowers ||
                    d.condition == WeatherCondition.snowGrains)) {
            d.condition = WeatherCondition.rain
        } else if (hasSnow && (d.condition == WeatherCondition.rain || d.condition == WeatherCondition.rainShowers ||
                    d.condition == WeatherCondition.drizzle)) {
            d.condition = WeatherCondition.snow
        }
        return d
    }

    companion object {
        /** Below this chance a day isn't headlined as rain or snow. */
        const val headlineChance = 35.0

        /**
         * A flat 6.4°, 6.5°, 6.4° reads "6°, 7°, 6°". When an hour's rounded value differs from two
         * neighbours that agree, and is within half a degree of them, it takes their average.
         * Hours in `keep` (a day's high or low) are never changed.
         */
        fun withoutRoundingBlips(hours: List<HourlyForecast>, unit: TemperatureUnit,
                                 keep: Set<Epoch> = emptySet()): List<HourlyForecast> {
            if (hours.size < 3) return hours
            val out = hours.map { it.copy() }
            for (i in 1 until hours.size - 1) {
                if (hours[i].time in keep) continue
                val a = unit.convert(hours[i - 1].temperature)
                val b = unit.convert(hours[i].temperature)
                val c = unit.convert(hours[i + 1].temperature)
                if (!(a.rnd() == c.rnd() && b.rnd() != a.rnd() && abs(b - (a + c) / 2) < 0.6)) continue
                val fixed = (hours[i - 1].temperature + hours[i + 1].temperature) / 2
                val shift = fixed - hours[i].temperature
                out[i].temperature = fixed
                out[i].feelsLike = out[i].feelsLike?.let { it + shift }
            }
            return out
        }

        /** The most common sky among the day's daylight hours, ignoring the odd wet one. */
        private fun dryHeadline(hours: List<HourlyForecast>): WeatherCondition {
            val pool = if (hours.none { it.isDay }) hours else hours.filter { it.isDay }
            return mostCommon(pool.filter { !it.condition.isPrecipitation }.map { it.condition }) ?: WeatherCondition.overcast
        }

        /** Highest count; ties go to the alphabetically first name, as in the iOS app. */
        fun mostCommon(list: List<WeatherCondition>): WeatherCondition? {
            if (list.isEmpty()) return null
            val counts = list.groupingBy { it }.eachCount()
            return counts.entries.sortedWith(compareByDescending<Map.Entry<WeatherCondition, Int>> { it.value }
                .thenBy { it.key.name }).first().key
        }
    }
}

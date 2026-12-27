package com.khanweather.core

import java.util.Locale
import kotlin.math.ceil

/**
 * Winter heads-ups for where you are: freezing rain or drizzle in the next day, and snow due
 * overnight. Twin of `WinterHeadsUp.swift`; the wording is checked by parity-cases.json
 * (`winterHeadsUp`). Both apps post them under the "Freezing rain and snow tonight" switch.
 */
object WinterHeadsUp {
    /**
     * Freezing rain or drizzle somewhere in the next hours: first icy hour's start, last one's end,
     * whether it's only drizzle, the coldest temperature (°C) and highest chance in those hours, and
     * when to post it (null = now; found overnight for later in the morning, it waits until 7 AM).
     */
    data class Ice(
        val start: Epoch, val end: Epoch, val drizzleOnly: Boolean,
        val coldest: Double, val chance: Double, val fireAt: Epoch?,
    )

    /** Snow tonight (cm) from the evening to 8 AM; [dayKey] is the evening's day; [fireAt] null = now. */
    data class SnowTonight(val centimetres: Double, val start: Epoch, val end: Epoch, val dayKey: String, val fireAt: Epoch?)

    /**
     * Rain on the roads, then a freeze: end of the last rainy hour, first hour at or below
     * [refreezeTemperature] after it, and the coldest temperature (°C) in the 8 hours from then.
     */
    data class Refreeze(val wetUntil: Epoch, val freezeAt: Epoch, val coldest: Double)

    /** Below this much snow overnight there's nothing to clear. */
    const val snowTonightMinimum = 2.0
    private const val namedIceChance = 40.0
    private const val rainBelowZeroChance = 50.0
    private const val refreezeRain = 0.2
    private const val refreezeChance = 50.0
    private const val refreezeTemperature = -1.0
    private const val refreezeWithinHours = 8.0

    /**
     * Whether an hour has freezing rain or drizzle: the forecast names it, or rain (not snow) is
     * due with the temperature at or below 0 °C and at least half the models agree it's freezing.
     */
    fun isIcy(h: HourlyForecast): Boolean {
        val pop = h.precipitationProbability ?: 0.0
        if (h.condition == WeatherCondition.freezingRain || h.condition == WeatherCondition.freezingDrizzle) return pop >= namedIceChance
        val rain = h.rain ?: 0.0
        if (rain < 0.2 || pop < rainBelowZeroChance || h.temperature > 0) return false
        if (PrecipitationSlot.kindOf(rain, h.snowfall ?: 0.0) != PrecipitationKind.rain) return false
        val n = h.modelCount
        val cold = h.modelsFreezing
        if (n != null && n >= 3 && cold != null) return cold >= ceil(n * 0.5)
        return true
    }

    /** Freezing rain or drizzle in the next [hours] (an hour already under way counts). */
    fun ice(forecast: Forecast, now: Epoch = nowEpoch(), hours: Int = 18): Ice? {
        val icy = forecast.hourly.filter { it.time > now - 3600 && it.time <= now + hours * 3600.0 && isIcy(it) }
        val first = icy.firstOrNull() ?: return null
        val last = icy.last()
        val cal = forecast.cal
        val hour = cal.hour(now)
        var fireAt: Epoch? = null
        // Late at night, ice that's still hours off waits for 7 AM rather than waking anyone.
        if ((hour >= 23 || hour < 6) && first.time - now >= 3 * 3600) {
            val seven = cal.settingHour(now, 7)
            val at = if (seven > now) seven else cal.addingDays(seven, 1)
            if (at < first.time) fireAt = at
        }
        return Ice(
            start = maxOf(first.time, now), end = last.time + 3600,
            drizzleOnly = icy.all { it.condition == WeatherCondition.freezingDrizzle },
            coldest = icy.minOf { it.temperature },
            chance = icy.mapNotNull { it.precipitationProbability }.maxOrNull() ?: 0.0,
            fireAt = fireAt,
        )
    }

    /**
     * Rain (from up to 6 hours ago) followed within 8 hours by the temperature dropping to -1 °C or
     * lower, with at least half the models at or below 0 °C, in the next [hours]. Nothing when
     * freezing rain is due in between. Late at night (11 PM to 6 AM) only a freeze within 3 hours
     * counts. Same as iPhone.
     */
    fun refreeze(forecast: Forecast, now: Epoch = nowEpoch(), hours: Int = 18): Refreeze? {
        val window = forecast.hourly.filter { it.time >= now - 6 * 3600 && it.time <= now + hours * 3600.0 }
        fun wet(h: HourlyForecast) =
            (h.rain ?: 0.0) >= refreezeRain && h.temperature > 0 && (h.precipitationProbability ?: 0.0) >= refreezeChance
        fun freezing(h: HourlyForecast): Boolean {
            if (h.temperature > refreezeTemperature) return false
            val n = h.modelCount
            val cold = h.modelsFreezing
            if (n != null && n >= 3 && cold != null) return cold >= ceil(n * 0.5)
            return true
        }
        var lastWet: HourlyForecast? = null
        for (h in window) {
            if (wet(h)) { lastWet = h; continue }
            val w = lastWet ?: continue
            if (h.time <= w.time || h.time < now - 3600) continue
            if (h.time - w.time > refreezeWithinHours * 3600) { lastWet = null; continue }
            if (!freezing(h)) continue
            if (window.any { it.time > w.time && it.time <= h.time && isIcy(it) }) return null
            val hour = forecast.cal.hour(now)
            if ((hour >= 23 || hour < 6) && h.time - now > 3 * 3600) return null
            val coldest = window.filter { it.time >= h.time && it.time < h.time + 8 * 3600 }
                .minOfOrNull { it.temperature } ?: h.temperature
            return Refreeze(wetUntil = w.time + 3600, freezeAt = maxOf(h.time, now), coldest = coldest)
        }
        return null
    }

    /**
     * Snow tonight (6 PM, or now if later, to 8 AM) of at least [snowTonightMinimum] cm, in hours
     * with at least a 40% chance. Nothing after 10 PM: by then it's no longer a heads-up.
     */
    fun snowTonight(forecast: Forecast, now: Epoch = nowEpoch()): SnowTonight? {
        val cal = forecast.cal
        if (cal.hour(now) > 22) return null
        val six = cal.settingHour(now, 18)
        val eight = cal.addingDays(cal.settingHour(now, 8), 1)
        val from = maxOf(six, now - 3600)
        val snowy = forecast.hourly.filter {
            it.time >= from && it.time < eight && (it.snowfall ?: 0.0) > 0 && (it.precipitationProbability ?: 0.0) >= 40
        }
        val total = snowy.sumOf { it.snowfall ?: 0.0 }
        if (total < snowTonightMinimum || snowy.isEmpty()) return null
        return SnowTonight(
            centimetres = total, start = maxOf(snowy.first().time, now), end = snowy.last().time + 3600,
            dayKey = AccuracyLog.dayString(now, cal.zone), fireAt = if (now < six) six else null,
        )
    }

    // Wording

    /** "6 cm" or "2.4 in": a night's total, whole centimetres or tenths of an inch. */
    fun snowTotal(cm: Double, unit: PrecipitationUnit = UnitSettings.current.precipitation): String =
        if (unit == PrecipitationUnit.inches) String.format(Locale.US, "%.1f in", cm / 2.54) else "${cm.rndInt()} cm"

    fun iceTitle(ice: Ice): String {
        val what = if (ice.drizzleOnly) "Freezing drizzle" else "Freezing rain"
        return if (ice.chance >= 70) "$what likely" else "$what possible"
    }

    /** [start] and [end] are clock times as the app shows them ("3 AM"), [coldest] a temperature ("-2°"). */
    fun iceBody(start: String, end: String, coldest: String, startsNow: Boolean): String {
        val whenText = if (startsNow) "Now until about $end" else "From about $start to $end"
        return "$whenText, with the temperature at $coldest. Roads, sidewalks and steps can turn to ice."
    }

    const val refreezeTitle = "Icy roads possible"

    /** [wetUntil] and [freezeAt] are clock times as the app shows them, [coldest] a temperature. */
    fun refreezeBody(wetUntil: String, freezeAt: String, coldest: String, rainOver: Boolean): String {
        val lead = if (rainOver) "After the rain, the temperature drops" else "Rain until about $wetUntil, then the temperature drops"
        return "$lead below freezing by about $freezeAt, down to $coldest. Wet roads, sidewalks and driveways can freeze."
    }

    fun snowTitle(snow: SnowTonight, unit: PrecipitationUnit = UnitSettings.current.precipitation): String =
        "About ${snowTotal(snow.centimetres, unit)} of snow tonight"

    /** [start] and [end] are clock times as the app shows them. */
    fun snowBody(start: String, end: String): String =
        "Snow from about $start to $end. Leave time to clear the driveway in the morning."
}

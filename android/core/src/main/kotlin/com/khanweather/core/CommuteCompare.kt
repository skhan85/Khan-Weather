package com.khanweather.core

import kotlin.math.abs
import kotlin.math.roundToInt

/** Compact side-by-side comparison between the active location and a pinned commute/saved place. */
object CommuteCompare {
    data class Summary(
        val primaryName: String,
        val primaryTemp: Double,
        val primaryCondition: WeatherCondition,
        val primaryIsDay: Boolean,
        val primaryPrecipChance: Double?,
        val compareName: String,
        val compareTemp: Double,
        val compareCondition: WeatherCondition,
        val compareIsDay: Boolean,
        val comparePrecipChance: Double?,
        val tempDelta: Double,
        val headline: String,
    )

    fun summarize(
        primaryName: String,
        primary: Forecast,
        compareName: String,
        compare: Forecast,
        now: Epoch,
        temperatureUnit: TemperatureUnit = UnitSettings.current.temperature,
    ): Summary {
        val horizon = now + 4.0 * 3600.0
        val primaryPop = primary.hourly
            .filter { it.time >= now && it.time <= horizon }
            .mapNotNull { it.precipitationProbability }
            .maxOrNull()
        val comparePop = compare.hourly
            .filter { it.time >= now && it.time <= horizon }
            .mapNotNull { it.precipitationProbability }
            .maxOrNull()
        val delta = compare.current.temperature - primary.current.temperature
        val scale = if (temperatureUnit == TemperatureUnit.fahrenheit) 1.8 else 1.0
        val rounded = (delta * scale).roundToInt()
        val headline = when {
            abs(rounded) >= 2 -> {
                val dir = if (rounded > 0) "warmer" else "cooler"
                "$compareName is ${abs(rounded)}° $dir"
            }
            comparePop != null && comparePop >= 40.0 && comparePop - (primaryPop ?: 0.0) >= 20.0 ->
                "$compareName has ${comparePop.roundToInt()}% precip next 4h"
            else -> "Similar conditions at $compareName"
        }
        return Summary(
            primaryName = primaryName,
            primaryTemp = primary.current.temperature,
            primaryCondition = primary.current.condition,
            primaryIsDay = primary.current.isDay,
            primaryPrecipChance = primaryPop,
            compareName = compareName,
            compareTemp = compare.current.temperature,
            compareCondition = compare.current.condition,
            compareIsDay = compare.current.isDay,
            comparePrecipChance = comparePop,
            tempDelta = delta,
            headline = headline,
        )
    }
}

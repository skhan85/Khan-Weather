package com.khanweather.core

import kotlin.math.abs

/** Plain-English attribution explaining why the blended/learned forecast differs from raw models. */
object ForecastAttribution {
    fun bullets(
        learned: LearnedCorrections?,
        observation: Observation?,
        appHigh: Double?,
        modelHighs: List<Double>,
        temperatureUnit: TemperatureUnit = UnitSettings.current.temperature,
    ): List<String> {
        val out = mutableListOf<String>()

        if (learned != null) {
            out.add(learned.summary)
        }

        if (observation != null) {
            val sb = StringBuilder("Anchored to ${observation.stationName}")
            observation.distanceKm?.let { km ->
                sb.append(" (${km.rndInt()} km away)")
            }
            observation.dataProvider?.takeIf { it.isNotEmpty() }?.let { provider ->
                sb.append(" via $provider")
            }
            sb.append(".")
            out.add(sb.toString())
        }

        if (appHigh != null && modelHighs.isNotEmpty()) {
            val avg = modelHighs.sum() / modelHighs.size
            val diffC = appHigh - avg
            if (abs(diffC) >= 0.8) {
                val scale = if (temperatureUnit == TemperatureUnit.fahrenheit) 1.8 else 1.0
                val shown = (abs(diffC) * scale).rndInt()
                if (shown > 0) {
                    val dir = if (diffC > 0) "warmer" else "cooler"
                    out.add("App high is $shown° $dir than the raw model average.")
                }
            }
        }

        return out
    }
}

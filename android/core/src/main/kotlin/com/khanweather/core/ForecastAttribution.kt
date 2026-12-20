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
        appPrecipMm: Double? = null,
        modelPrecipsMm: List<Double> = emptyList(),
        precipitationUnit: PrecipitationUnit = UnitSettings.current.precipitation,
        elevationAdjustmentC: Double? = null,
        elevationMeters: Double? = null,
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

        if (appPrecipMm != null && modelPrecipsMm.isNotEmpty()) {
            val avg = modelPrecipsMm.sum() / modelPrecipsMm.size
            val diffMm = appPrecipMm - avg
            if (abs(diffMm) >= 1.0) {
                val dir = if (diffMm > 0) "more" else "less"
                if (precipitationUnit == PrecipitationUnit.inches) {
                    val inches = abs(diffMm) / 25.4
                    if (inches >= 0.05) {
                        out.add(String.format(java.util.Locale.US, "App precip blend is %.2f in %s than the raw model average.", inches, dir))
                    }
                } else {
                    val shown = abs(diffMm).rndInt()
                    if (shown > 0) {
                        out.add("App precip blend is $shown mm $dir than the raw model average.")
                    }
                }
            }
        }

        if (elevationAdjustmentC != null && abs(elevationAdjustmentC) >= 0.8) {
            val scale = if (temperatureUnit == TemperatureUnit.fahrenheit) 1.8 else 1.0
            val shown = (abs(elevationAdjustmentC) * scale).rndInt()
            if (shown > 0) {
                val dir = if (elevationAdjustmentC > 0) "warmer" else "cooler"
                if (elevationMeters != null) {
                    out.add("Adjusted $shown° $dir for ${elevationMeters.rndInt()} m elevation.")
                } else {
                    out.add("Adjusted $shown° $dir for local elevation.")
                }
            }
        }

        return out
    }
}

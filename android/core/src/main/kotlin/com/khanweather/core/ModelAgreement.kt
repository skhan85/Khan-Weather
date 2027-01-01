package com.khanweather.core

import kotlinx.serialization.Serializable
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Forecast confidence and model-agreement explanations for hourly and daily forecasts.
 * Port of ModelAgreement.swift; keep the two in step.
 */
object ModelAgreement {
    @Serializable
    enum class UncertaintyKind(val label: String) {
        low("Models agree"),
        outlier("Outlier model differs"),
        normalSpread("Normal model spread"),
        genuinelyUncertain("Genuinely uncertain weather"),
    }

    @Serializable
    data class ConfidenceDetail(
        val level: ForecastConfidence,
        val score: Int,
        val temperatureLevel: ForecastConfidence,
        val precipitationLevel: ForecastConfidence,
        val explanation: String,
        val uncertaintyKind: UncertaintyKind = UncertaintyKind.low,
        val outlierModels: List<String> = emptyList(),
    )

    private fun tempConfidence(spread: Double): Pair<ForecastConfidence, Int> {
        if (spread <= 2.5) {
            val s = max(75, min(98, (98 - spread * 8).roundToInt()))
            return ForecastConfidence.sure to s
        }
        if (spread <= 4.5) {
            val s = max(50, min(74, (74 - (spread - 2.5) * 12).roundToInt()))
            return ForecastConfidence.fair to s
        }
        val s = max(20, min(49, (49 - (spread - 4.5) * 6).roundToInt()))
        return ForecastConfidence.unsure to s
    }

    private fun precipConfidence(wet: Int, total: Int): Triple<ForecastConfidence, Int, String> {
        val consensus = max(wet, total - wet)
        val ratio = consensus.toDouble() / total.toDouble()
        val wetMajority = wet > total - wet
        val call = when {
            wet == 0 -> "dry"
            wet == total -> "rain/snow"
            wetMajority -> "wet"
            else -> "dry"
        }
        val desc = when {
            wet == 0 -> "all $total models dry"
            wet == total -> "all $total models wet"
            ratio >= 0.75 -> "$consensus of $total models call it $call"
            else -> "models split on rain ($wet of $total wet)"
        }
        return when {
            ratio >= 0.75 -> Triple(ForecastConfidence.sure, (ratio * 95).roundToInt(), desc)
            ratio >= 0.6 -> Triple(ForecastConfidence.fair, (ratio * 85).roundToInt(), desc)
            else -> Triple(ForecastConfidence.unsure, max(25, (ratio * 80).roundToInt()), desc)
        }
    }

    private fun worseLevel(a: ForecastConfidence, b: ForecastConfidence): ForecastConfidence = when {
        a == ForecastConfidence.unsure || b == ForecastConfidence.unsure -> ForecastConfidence.unsure
        a == ForecastConfidence.fair || b == ForecastConfidence.fair -> ForecastConfidence.fair
        else -> ForecastConfidence.sure
    }

    fun confidence(hour: HourlyForecast, unit: TemperatureUnit = UnitSettings.current.temperature): ConfidenceDetail? {
        val temps = hour.modelTemperatures
        val anomaly = if (temps != null && temps.size >= 4) ModelBlend.detectAnomalies(temps) else null
        val lo = hour.modelLow
        val hi = hour.modelHigh
        val rawSpread = if (lo != null && hi != null) max(0.0, hi - lo) else null
        val outliers = anomaly?.outliers?.sorted() ?: emptyList()
        val spread = anomaly?.coreSpread ?: rawSpread
        val total = hour.modelCount ?: 0
        val wet = hour.modelsWet
        val hasPrecip = total >= 2 && wet != null
        if (spread == null && !hasPrecip) return null

        val parts = mutableListOf<String>()
        var tLevel = ForecastConfidence.sure
        var tScore = 85
        if (spread != null) {
            val (lvl, sc) = tempConfidence(spread)
            tLevel = lvl
            tScore = sc
            val shownSpread = if (unit == TemperatureUnit.fahrenheit) spread * 1.8 else spread
            val unitSym = if (unit == TemperatureUnit.fahrenheit) "°F" else "°C"
            if (outliers.isNotEmpty()) {
                val noun = if (outliers.size == 1) "1 outlier model differs" else "${outliers.size} outlier models differ"
                parts.add(fmt("%s; core temps within %.1f%s", noun, shownSpread, unitSym))
            } else {
                parts.add(fmt("temps within %.1f%s", shownSpread, unitSym))
            }
        }

        var pLevel = ForecastConfidence.sure
        var pScore = 85
        if (hasPrecip && wet != null) {
            val (lvl, sc, desc) = precipConfidence(wet, total)
            pLevel = lvl
            pScore = sc
            parts.add(desc)
        }

        val uncertaintyKind = when {
            outliers.isNotEmpty() && (spread ?: 0.0) <= 2.5 && pLevel != ForecastConfidence.unsure -> UncertaintyKind.outlier
            (spread ?: 0.0) > 4.5 || (tLevel != ForecastConfidence.sure && pLevel == ForecastConfidence.unsure) -> UncertaintyKind.genuinelyUncertain
            tLevel != ForecastConfidence.sure || pLevel != ForecastConfidence.sure -> UncertaintyKind.normalSpread
            else -> UncertaintyKind.low
        }

        val level = worseLevel(tLevel, pLevel)
        val score = if (spread != null && hasPrecip) (tScore + pScore) / 2 else if (spread != null) tScore else pScore
        var text = parts.joinToString("; ")
        if (uncertaintyKind == UncertaintyKind.genuinelyUncertain && text.isNotEmpty()) {
            text = "genuinely uncertain: $text"
        }
        val explanation = if (text.isEmpty()) level.label else text.replaceFirstChar { it.uppercase() }
        return ConfidenceDetail(level, score, tLevel, pLevel, explanation, uncertaintyKind, outliers)
    }

    /** The large widget's one-line note when today's models really disagree (spread over 4.5°, or a
     *  wide spread with the models split on rain). null on ordinary days, as on iPhone. */
    fun widgetNote(day: DailyForecast, hours: List<HourlyForecast> = emptyList()): String? =
        if (confidence(day, hours)?.uncertaintyKind == UncertaintyKind.genuinelyUncertain) "Models disagree today" else null

    fun confidence(
        day: DailyForecast,
        hours: List<HourlyForecast> = emptyList(),
        unit: TemperatureUnit = UnitSettings.current.temperature,
    ): ConfidenceDetail? {
        val spread = day.modelSpread ?: return null
        val (tLevel, tScore) = tempConfidence(spread)
        val shownSpread = if (unit == TemperatureUnit.fahrenheit) spread * 1.8 else spread
        val unitSym = if (unit == TemperatureUnit.fahrenheit) "°F" else "°C"
        val parts = mutableListOf(fmt("temps within %.1f%s", shownSpread, unitSym))

        var pLevel = ForecastConfidence.sure
        var pScore = tScore
        val wetHours = hours.filter { (it.modelCount ?: 0) >= 2 && it.modelsWet != null }
        if (wetHours.isNotEmpty()) {
            val worst = wetHours.minBy { h ->
                val w = h.modelsWet!!
                val n = h.modelCount!!
                max(w, n - w).toDouble() / n.toDouble()
            }
            val (lvl, sc, desc) = precipConfidence(worst.modelsWet!!, worst.modelCount!!)
            pLevel = lvl
            pScore = sc
            parts.add(desc)
        }

        val uncertaintyKind = when {
            spread > 4.5 || (tLevel != ForecastConfidence.sure && pLevel == ForecastConfidence.unsure) -> UncertaintyKind.genuinelyUncertain
            tLevel != ForecastConfidence.sure || pLevel != ForecastConfidence.sure -> UncertaintyKind.normalSpread
            else -> UncertaintyKind.low
        }

        val level = worseLevel(tLevel, pLevel)
        val score = if (wetHours.isEmpty()) tScore else (tScore + pScore) / 2
        var text = parts.joinToString("; ")
        if (uncertaintyKind == UncertaintyKind.genuinelyUncertain) {
            text = "genuinely uncertain: $text"
        }
        val explanation = text.replaceFirstChar { it.uppercase() }
        return ConfidenceDetail(level, score, tLevel, pLevel, explanation, uncertaintyKind)
    }

    // Heads-ups that fire only when most of the blended models agree.
    fun wetAgrees(hourly: List<HourlyForecast>, now: Epoch = nowEpoch(), hours: Int = 2): Boolean {
        val window = hourly.filter { it.time + 3600 > now && it.time < now + hours * 3600.0 }
        val counted = window.mapNotNull { h ->
            val n = h.modelCount
            val wet = h.modelsWet
            if (n != null && n > 0 && wet != null) wet.toDouble() / n else null
        }
        val best = counted.maxOrNull() ?: return true
        return best >= 0.5
    }

    data class Frost(val agreeing: Int, val total: Int, val time: Epoch)

    fun frost(forecast: Forecast, now: Epoch = nowEpoch(), hours: Int = 16): Frost? {
        if (forecast.current.temperature <= 0.5) return null
        val window = forecast.hourly.filter { it.time > now && it.time <= now + hours * 3600.0 }
        var best: Frost? = null
        for (h in window) {
            val n = h.modelCount ?: continue
            val cold = h.modelsFreezing ?: continue
            if (n < 3 || cold < kotlin.math.ceil(n * 0.6)) continue
            val b = best
            if (b == null || cold.toDouble() / n > b.agreeing.toDouble() / b.total) best = Frost(cold, n, h.time)
        }
        return best
    }
}

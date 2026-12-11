package com.khanweather.core

import kotlinx.serialization.Serializable
import kotlin.math.abs

/**
 * What the relay learned about the forecast at one place (GET /v1/learned, tools/learn/learner.py):
 * the blend's own error there by 3-hour block of the day, and how often it really rains when the
 * chance says it might. A correction is `enabled` only once it has beaten the plain forecast on the
 * last 14 days, each day corrected with what was known before it.
 */
@Serializable
data class LearnedCorrections(
    val status: String? = null,
    val days: Int? = null,
    val temperature: Temperature? = null,
    val rain: Rain? = null,
    val models: Models? = null,
) {
    @Serializable
    data class Temperature(
        val enabled: Boolean = false,
        /** °C to subtract, 8 blocks of 3 hours from 00 UTC (positive = forecast runs warm here). */
        val bias_3h: List<Double>? = null,
        val mae_raw: Double? = null,
        val mae_learned: Double? = null,
        val checked_days: Int? = null,
        val truth: String? = null,
        /** Calm, clear hours' own set and the other hours' set, used instead of `bias_3h` when proven. */
        val calm_enabled: Boolean? = null,
        val bias_3h_calm: List<Double>? = null,
        val bias_3h_other: List<Double>? = null,
        val mae_single: Double? = null,
        val mae_calm_split: Double? = null,
    ) {
        val provenBins: List<Double>?
            get() = bias_3h?.takeIf { enabled && valid(it) }

        val provenRegimes: Pair<List<Double>, List<Double>>?
            get() {
                val c = bias_3h_calm
                val o = bias_3h_other
                if (!enabled || calm_enabled != true || c == null || o == null || !valid(c) || !valid(o)) return null
                return c to o
            }

        private fun valid(b: List<Double>) = b.size == 8 && b.all { v -> v.isFinite() && abs(v) <= 3 }
    }

    /** Each model's track record here: multipliers on its temperature weight for the next day
     * (`short`) and days 2-5 (`long`), and on its vote in the share of models calling rain (`rain`),
     * keyed by the blend's model names ("canadaHighRes", ...). Used only when `enabled` / `rain_enabled`. */
    @Serializable
    data class Models(
        val enabled: Boolean = false,
        val short: Map<String, Double>? = null,
        val long: Map<String, Double>? = null,
        val mae_raw: Double? = null,
        val mae_learned: Double? = null,
        val rain_enabled: Boolean? = null,
        val rain: Map<String, Double>? = null,
        val brier_raw: Double? = null,
        val brier_learned: Double? = null,
    )

    @Serializable
    data class Rain(
        val enabled: Boolean = false,
        val pop_factor: Double? = null,
        val brier_raw: Double? = null,
        val brier_learned: Double? = null,
        val wet_hours: Int? = null,
        val timing: Timing? = null,
        val truth: String? = null,
    ) {
        @Serializable
        data class Timing(
            val best_shift_h: Int? = null,
            val note: String? = null,
        )
    }

    /** One or two plain sentences for the compare screen. */
    val summary: String
        get() {
            val d = days ?: 0
            val parts = mutableListOf<String>()
            val t = temperature
            if (t != null && t.enabled && t.mae_raw != null && t.mae_learned != null && t.bias_3h != null) {
                val worst = t.bias_3h.maxByOrNull { abs(it) } ?: 0.0
                val way = if (worst > 0) "warm" else "cold"
                val k = if (UnitSettings.current.temperature == TemperatureUnit.fahrenheit) 1.8 else 1.0
                parts += fmt("temperatures here ran up to %.1f° %s at some hours, now corrected (checked error %.1f° → %.1f°)",
                    abs(worst) * k, way, t.mae_raw * k, t.mae_learned * k)
            }
            if (t?.provenRegimes != null) parts += "clear, calm nights get their own correction"
            val m = models
            if (m != null && m.enabled && m.mae_raw != null && m.mae_learned != null) {
                val k = if (UnitSettings.current.temperature == TemperatureUnit.fahrenheit) 1.8 else 1.0
                parts += fmt("models that have been closer here count for more (checked error %.1f° → %.1f°)",
                    m.mae_raw * k, m.mae_learned * k)
            }
            if (m?.rain_enabled == true) {
                parts += "models whose rain calls were right here more often count for more in the chance of rain"
            }
            val r = rain
            if (r != null && r.enabled && r.pop_factor != null) {
                parts += if (r.pop_factor < 1) "rain came less often than the chance said, so chances here are scaled down"
                else "rain came more often than the chance said, so chances here are scaled up"
            }
            val shift = r?.timing?.best_shift_h
            if (shift != null && shift != 0) {
                val dir = if (shift > 0) "later" else "earlier"
                parts += "rain here tends to arrive ~${abs(shift)} h $dir than forecast"
            }
            if (parts.isEmpty()) {
                return if (d < 10) "Learning this place: $d of 10 days so far. Nothing is corrected until it proves itself."
                else "Checked over $d days here: no correction has proven itself yet, so the forecast is left as is."
            }
            return "Learned here over $d days: " + parts.joinToString("; ") + "."
        }
}

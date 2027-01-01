package com.khanweather.core

import kotlin.math.roundToInt

/** User-configured weather thresholds (wind gusts, muggy dew point, AQHI) evaluated against the next 12 hours. */
object ThresholdAlerts {
    data class Rules(
        val gustKmh: Double? = null,
        val dewPointC: Double? = null,
        val aqhi: Double? = null,
    )

    data class Hit(
        val kind: String,
        val title: String,
        val body: String,
    )

    fun evaluate(
        forecast: Forecast,
        airQuality: AirQuality? = null,
        rules: Rules,
        now: Epoch,
        hourText: (Epoch) -> String,
    ): List<Hit> {
        val hits = mutableListOf<Hit>()
        val horizon = now + 12.0 * 3600.0
        val upcoming = forecast.hourly.filter { it.time >= now && it.time <= horizon }

        val minGust = rules.gustKmh
        if (minGust != null && minGust > 0) {
            val match = upcoming.firstOrNull { (it.windGusts ?: 0.0) >= minGust }
            val gust = match?.windGusts
            if (match != null && gust != null) {
                hits.add(Hit(
                    kind = "gust",
                    title = "Strong gusts ahead",
                    body = "Gusts reaching ${WeatherFormat.wind(gust)} around ${hourText(match.time)}.",
                ))
            }
        }

        val minDew = rules.dewPointC
        if (minDew != null) {
            val match = upcoming.firstOrNull { (it.dewPoint ?: -999.0) >= minDew }
            val dew = match?.dewPoint
            if (match != null && dew != null) {
                hits.add(Hit(
                    kind = "dewPoint",
                    title = "Muggy air ahead",
                    body = "Dew point reaching ${WeatherFormat.temperature(dew)} around ${hourText(match.time)}.",
                ))
            }
        }

        val minAqhi = rules.aqhi
        val currentAqhi = airQuality?.aqhi
        if (minAqhi != null && minAqhi > 0 && currentAqhi != null && currentAqhi >= minAqhi) {
            hits.add(Hit(
                kind = "aqhi",
                title = "Air quality alert",
                body = "AQHI is ${currentAqhi.roundToInt()} right now.",
            ))
        }

        return hits
    }
}

/** Overnight quiet hours helper shared between iPhone and Android. */
object QuietHours {
    fun isQuiet(hour: Int, enabled: Boolean, startHour: Int = 22, endHour: Int = 7): Boolean {
        if (!enabled || startHour == endHour) return false
        return if (startHour > endHour) {
            hour >= startHour || hour < endHour
        } else {
            hour >= startHour && hour < endHour
        }
    }
}

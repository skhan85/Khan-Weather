package com.khanweather.core

import kotlin.math.abs

enum class ActivityKind(val label: String) {
    runBike("Run / Bike"),
    walk("Walk"),
    patio("Patio"),
}

enum class ActivityRating(val label: String) {
    great("Great"),
    fair("Fair"),
    poor("Poor"),
}

data class ActivityWindow(
    val kind: ActivityKind,
    val start: Epoch,
    val end: Epoch,
    val score: Int,
    val rating: ActivityRating,
    val note: String,
)

object ActivityWindows {
    /** Finds the best 2-hour daytime (06:00–22:00 local) window in the next 24 hours for each activity. */
    fun best(
        forecast: Forecast,
        airQuality: AirQuality? = null,
        date: Epoch = nowEpoch(),
    ): List<ActivityWindow> {
        val calendar = forecast.cal
        val upcoming = forecast.hoursStartingNow(date, 24)
        val daytime = upcoming.filter {
            val h = calendar.hour(it.time)
            h in 6 until 22
        }
        val candidates = daytime.ifEmpty { upcoming }
        if (candidates.isEmpty()) return emptyList()

        return ActivityKind.entries.mapNotNull { kind ->
            bestWindow(kind, candidates, airQuality, calendar, date)
        }
    }

    /** Scores a single forecast hour (0–100) for `kind` and returns the dominant reason if penalized. */
    fun scoreHour(
        h: HourlyForecast,
        kind: ActivityKind,
        airQuality: AirQuality? = null,
        isToday: Boolean = true,
    ): Pair<Int, String?> {
        var score = 100
        var topPenalty = 0
        var topReason: String? = null

        fun penalize(amount: Int, reason: String) {
            score -= amount
            if (amount > topPenalty) {
                topPenalty = amount
                topReason = reason
            }
        }

        val pop = h.precipitationProbability ?: 0.0
        val precip = h.precipitation ?: 0.0
        if (h.condition.isPrecipitation || precip >= 0.5 || pop >= 60.0) {
            val label = if (h.precipitationKind == PrecipitationKind.snow) "Snow" else "Rain"
            penalize(55, label)
        } else if (pop >= 30.0) {
            penalize(20, "Chance of rain")
        }

        val gust = h.windGusts ?: h.windSpeed ?: 0.0
        when (kind) {
            ActivityKind.runBike, ActivityKind.patio -> {
                if (gust >= 45.0) penalize(35, "Windy")
                else if (gust >= 30.0) penalize(15, "Breezy")
            }
            ActivityKind.walk -> {
                if (gust >= 50.0) penalize(30, "Windy")
                else if (gust >= 35.0) penalize(10, "Breezy")
            }
        }

        val temp = h.feelsLike ?: h.temperature
        when (kind) {
            ActivityKind.runBike -> {
                if (temp < 0.0) penalize(30, "Freezing")
                else if (temp > 30.0) penalize(30, "Very hot")
                else if (temp < 8.0) penalize(12, "Chilly")
                else if (temp > 24.0) penalize(12, "Warm")
            }
            ActivityKind.walk -> {
                if (temp < -10.0) penalize(30, "Very cold")
                else if (temp > 32.0) penalize(30, "Very hot")
                else if (temp < 5.0) penalize(10, "Chilly")
                else if (temp > 26.0) penalize(10, "Warm")
            }
            ActivityKind.patio -> {
                if (temp < 0.0) penalize(65, "Freezing")
                else if (temp < 5.0) penalize(60, "Too cold")
                else if (temp < 10.0) penalize(40, "Too cool")
                else if (temp > 33.0) penalize(40, "Too hot")
                else if (temp < 15.0) penalize(15, "Cool")
                else if (temp > 28.0) penalize(15, "Hot")
            }
        }

        if ((h.uvIndex ?: 0.0) >= 8.0) {
            penalize(10, "High UV")
        }

        if (isToday && airQuality != null) {
            val aqi = airQuality.usAQI ?: 0.0
            val aqhi = airQuality.aqhi ?: 0.0
            if (aqi >= 150.0 || aqhi >= 7.0) {
                penalize(45, "Poor air")
            } else if (aqi >= 100.0 || aqhi >= 4.0) {
                penalize(20, "Moderate air")
            }
        }

        return score.coerceIn(0, 100) to topReason
    }

    private fun bestWindow(
        kind: ActivityKind,
        hours: List<HourlyForecast>,
        airQuality: AirQuality?,
        calendar: Cal,
        now: Epoch,
    ): ActivityWindow? {
        if (hours.isEmpty()) return null
        val scored = hours.map { h ->
            val sameDay = calendar.isSameDay(h.time, now)
            val (s, reason) = scoreHour(h, kind, airQuality, sameDay)
            Triple(h, s, reason)
        }

        if (scored.size == 1) {
            val (h, s, reason) = scored[0]
            return ActivityWindow(
                kind = kind,
                start = h.time,
                end = h.time + 3600.0,
                score = s,
                rating = rating(s),
                note = reason ?: "Ideal conditions",
            )
        }

        var bestIdx = 0
        var bestAvg = -1
        for (i in 0 until scored.size - 1) {
            val a = scored[i]
            val b = scored[i + 1]
            if (abs((b.first.time - a.first.time) - 3600.0) >= 60.0) continue
            val avg = (a.second + b.second) / 2
            if (avg > bestAvg) {
                bestAvg = avg
                bestIdx = i
            }
        }

        if (bestAvg < 0) {
            val best = scored.withIndex().maxWith { l, r ->
                if (l.value.second != r.value.second) l.value.second.compareTo(r.value.second)
                else r.index.compareTo(l.index)
            }.value
            val (h, s, reason) = best
            return ActivityWindow(
                kind = kind,
                start = h.time,
                end = h.time + 3600.0,
                score = s,
                rating = rating(s),
                note = reason ?: "Ideal conditions",
            )
        }

        val first = scored[bestIdx]
        val second = scored[bestIdx + 1]
        val note = first.third ?: second.third ?: "Ideal conditions"
        return ActivityWindow(
            kind = kind,
            start = first.first.time,
            end = second.first.time + 3600.0,
            score = bestAvg,
            rating = rating(bestAvg),
            note = note,
        )
    }

    fun rating(score: Int): ActivityRating = when {
        score >= 75 -> ActivityRating.great
        score >= 45 -> ActivityRating.fair
        else -> ActivityRating.poor
    }
}

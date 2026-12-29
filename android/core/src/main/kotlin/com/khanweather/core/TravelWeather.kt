package com.khanweather.core

import kotlinx.serialization.Serializable

/**
 * Travel weather + traffic report returned by relay `GET /v1/travel`.
 */
@Serializable
data class TravelWeatherReport(
    val generated: Double? = null,
    val provider: String? = null,
    val incidents_source: String? = null,
    val summary: Summary,
    val polyline: List<List<Double>> = emptyList(),
    val waypoints: List<Waypoint> = emptyList(),
    val alternatives: List<AlternativeRoute> = emptyList(),
    val incidents: List<Incident> = emptyList(),
    val weather_alerts: List<WeatherAlert> = emptyList(),
    val depart_options: List<DepartOption> = emptyList(),
) {
    @Serializable
    data class Summary(
        val distance_km: Double,
        val duration_s: Int,
        val static_duration_s: Int,
        val traffic_delay_s: Int,
        val worst_hazard_level: String,
        val headline: String,
        val incident_count: Int = 0,
    )

    @Serializable
    data class WaypointWeather(
        val time_epoch: Double? = null,
        val temperature_c: Double? = null,
        val feels_like_c: Double? = null,
        val dew_point_c: Double? = null,
        val precip_mm: Double? = null,
        val precip_prob: Double? = null,
        val snow_cm: Double? = null,
        val weather_code: Int? = null,
        val wind_kmh: Double? = null,
        val wind_gusts_kmh: Double? = null,
        val visibility_m: Double? = null,
    )

    @Serializable
    data class StationObs(
        val source: String,
        val station: String,
        val temperature_c: Double,
        val wind_kmh: Double? = null,
    )

    @Serializable
    data class WeatherAlert(
        val event: String,
        val severity: String = "moderate",
        val headline: String,
        val area: String = "",
    )

    @Serializable
    data class Waypoint(
        val index: Int,
        val name: String,
        val lat: Double,
        val lon: Double,
        val distance_km: Double,
        val eta_epoch: Double,
        val elevation_m: Int? = null,
        val weather: WaypointWeather? = null,
        val station_obs: StationObs? = null,
        val hazard_level: String = "clear",
        val hazard_tags: List<String> = emptyList(),
    )

    @Serializable
    data class Incident(
        val type: String,
        val criticality: String,
        val road_closed: Boolean = false,
        val description: String,
        val lat: Double,
        val lon: Double,
    )

    @Serializable
    data class DepartOption(
        val offset_hours: Int,
        val depart_epoch: Double,
        val duration_s: Int,
        val hazard_level: String,
        val hazard_tags: List<String> = emptyList(),
    )

    @Serializable
    data class AlternativeRoute(
        val index: Int,
        val label: String,
        val distance_km: Double,
        val duration_s: Int,
        val traffic_delay_s: Int,
        val worst_hazard_level: String,
        val headline: String,
        val polyline: List<List<Double>> = emptyList(),
        val waypoints: List<Waypoint> = emptyList(),
    )

    data class DepartureComparison(
        val offsetHours: Int,
        val arrivalDeltaMinutes: Int,
        val summary: String,
    )

    private fun hazardRank(level: String): Int = when (level.lowercase()) {
        "severe" -> 3
        "moderate" -> 2
        "caution" -> 1
        else -> 0
    }

    fun routeHazardSummary(): String? {
        val hazardous = waypoints.filter { hazardRank(it.hazard_level) > 0 }
        if (hazardous.isEmpty()) return null
        val tags = hazardous.flatMap { it.hazard_tags }.toSet().sorted()
        val places = hazardous.take(3).joinToString(", ") { it.name }
        val tagText = if (tags.isEmpty()) "weather hazard" else tags.joinToString(", ")
        return "${tagText.replaceFirstChar { it.uppercase() }} near $places"
    }

    fun departureComparisons(): List<DepartureComparison> {
        val baseDuration = summary.duration_s
        val baseRank = hazardRank(summary.worst_hazard_level)
        return depart_options.filter { it.offset_hours != 0 }.map { opt ->
            val deltaMin = kotlin.math.round((opt.duration_s - baseDuration) / 60.0).toInt()
            val rank = hazardRank(opt.hazard_level)
            val parts = mutableListOf<String>()
            when {
                deltaMin <= -2 -> parts.add("${-deltaMin}m faster")
                deltaMin >= 2 -> parts.add("+${deltaMin}m slower")
                else -> parts.add("similar drive time")
            }
            if (rank < baseRank) parts.add("lower hazard (${opt.hazard_level})")
            else if (rank > baseRank) parts.add("worse hazard (${opt.hazard_level})")
            DepartureComparison(opt.offset_hours, deltaMin, "Leave in ${opt.offset_hours}h: ${parts.joinToString(", ")}")
        }
    }
}

object TravelFormatting {
    fun durationText(seconds: Int): String {
        val mins = maxOf(1, (seconds + 30) / 60)
        val h = mins / 60
        val m = mins % 60
        return when {
            h == 0 -> "${m}m"
            m == 0 -> "${h}h"
            else -> "${h}h ${m}m"
        }
    }

    fun delayText(seconds: Int): String? {
        val mins = seconds / 60
        return if (mins >= 2) "+${mins}m traffic" else null
    }

    fun hazardRank(level: String): Int = when (level.lowercase()) {
        "severe" -> 3
        "moderate" -> 2
        "caution" -> 1
        else -> 0
    }
}

@Serializable
data class SavedTravelRoute(
    val id: String,
    val originName: String,
    val originLat: Double,
    val originLon: Double,
    val destName: String,
    val destLat: Double,
    val destLon: Double,
    val pinned: Boolean = false,
) {
    companion object {
        fun makeId(oLat: Double, oLon: Double, dLat: Double, dLon: Double): String =
            String.format(java.util.Locale.US, "%.3f,%.3f->%.3f,%.3f", oLat, oLon, dLat, dLon)
    }
}

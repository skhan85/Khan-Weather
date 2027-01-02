package com.khanweather.core

import kotlinx.serialization.Serializable
import kotlin.math.abs

/**
 * Rain or snow the Now card showed falling earlier today, so today's row in the daily list still shows
 * it after it stops (25 Dec 2026, Milton: morning flurries, a dry cloud on today's row by 6 pm).
 * Same as iOS `FellToday`.
 */
@Serializable
data class FellToday(
    /** The place's calendar day, "2026-12-25". */
    val day: String,
    val latitude: Double,
    val longitude: Double,
    val condition: WeatherCondition,
    /**
     * What showed it falling: the Now card's sky source (radar, a station, a report). null on
     * entries saved before 27 Dec, which don't count: they may be the forecast alone.
     */
    val sky: String? = null,
) {
    fun covers(f: Forecast, date: Epoch): Boolean =
        day == dayKey(date, f.cal) && distanceKm(f.location, Coordinate(latitude, longitude)) <= reachKm

    companion object {
        const val reachKm = 10.0
        const val maxPlaces = 12

        fun dayKey(date: Epoch, cal: Cal): String = cal.localDate(date).toString()

        /**
         * The list after `f` is shown at `date`: today's entries, this place's updated when its Now
         * card is wet and something saw it (radar, a station, a report). 27 Dec in Milton: no
         * airport, radar or station had snow all day, yet today's row kept a snow icon from a Now
         * card that only the forecast had made snowy.
         */
        fun updated(list: List<FellToday>, f: Forecast, date: Epoch = nowEpoch()): List<FellToday> {
            val today = dayKey(date, f.cal)
            val out = list.filter { it.day == today && it.sky != null }.toMutableList()
            // "Flurries possible" isn't snow that fell: about half of those echoes never reach the ground.
            if (abs(f.current.time - date) >= 7200 || !f.current.condition.isPrecipitation || f.showsFlurriesPossible) return out
            val sky = f.skySource ?: (if (f.radar != null) "radar over this spot" else null) ?: return out
            out.removeAll { it.covers(f, date) }
            out += FellToday(today, f.location.latitude, f.location.longitude, f.current.condition, sky)
            return out.takeLast(maxPlaces)
        }
    }
}

/** This forecast with what fell here earlier today, from the list `FellToday.updated` keeps. */
fun Forecast.noting(fellToday: List<FellToday>, date: Epoch = nowEpoch()): Forecast =
    copy(fellToday = fellToday.lastOrNull { it.sky != null && it.covers(this, date) })

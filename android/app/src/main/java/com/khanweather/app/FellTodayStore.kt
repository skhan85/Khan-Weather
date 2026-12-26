package com.khanweather.app

import com.khanweather.core.FellToday
import com.khanweather.core.Forecast
import com.khanweather.core.noting
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json

/**
 * Keeps `FellToday` on this phone: what the Now card showed falling at each place today. The open app
 * and the background check both note it, so morning flurries count even when the app was closed.
 * Same as iOS `FellTodayStore`.
 */
object FellTodayStore {
    private const val KEY = "fellToday"
    private val json = Json { ignoreUnknownKeys = true }
    private val ser = ListSerializer(FellToday.serializer())

    /** Notes `f`'s Now card and returns `f` with what fell here earlier today. */
    fun remember(f: Forecast): Forecast {
        val saved = runCatching { Prefs.prefs.getString(KEY, null)?.let { json.decodeFromString(ser, it) } }
            .getOrNull() ?: emptyList()
        val list = FellToday.updated(saved, f)
        if (list != saved) Prefs.prefs.edit().putString(KEY, json.encodeToString(ser, list)).apply()
        return f.noting(list)
    }
}

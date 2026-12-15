package com.khanweather.core

import java.time.format.TextStyle
import java.util.Locale

/**
 * A month on one page: each day's forecast high and low, while the 14-day forecast reaches it,
 * beside its usual high and low (`ClimateNormals`), so a warm or cold spell stands out at a glance.
 * Days the forecast doesn't reach show the usual high and low only.
 */
data class MonthCalendar(
    /** "December 2026" */
    val title: String,
    /** Empty cells before the 1st, in weeks that start on Sunday. */
    val leadingBlanks: Int,
    val days: List<Day>,
) {
    data class Day(
        val date: Epoch,
        val dayOfMonth: Int,
        /** The day's row from the daily list, when the forecast reaches it. */
        val forecast: DailyForecast?,
        /** 1991–2020 normal high and low, °C. */
        val normalHigh: Double?,
        val normalLow: Double?,
        val isToday: Boolean,
        val isPast: Boolean,
    ) {
        /** +1 warmer than usual, -1 colder, 0 about usual; null without both a forecast and a normal. */
        val trend: Int?
            get() {
                val f = forecast ?: return null
                val n = normalHigh ?: return null
                return NormalComparison.trend(f.high, n)
            }
    }

    /** One line over the grid: "4 forecast days warmer than usual and 2 colder." */
    val summary: String? get() = summary(days.mapNotNull { it.trend })

    companion object {
        fun summary(trends: List<Int>): String? {
            if (trends.isEmpty()) return null
            val warm = trends.count { it > 0 }
            val cold = trends.count { it < 0 }
            fun days(n: Int) = if (n == 1) "1 forecast day" else "$n forecast days"
            return when {
                warm == 0 && cold == 0 -> "Every forecast day this month looks about usual."
                cold == 0 -> "${days(warm)} warmer than usual, none colder."
                warm == 0 -> "${days(cold)} colder than usual, none warmer."
                else -> "${days(warm)} warmer than usual and $cold colder."
            }
        }
    }
}

/**
 * The month `monthOffset` months after today's (0 is this month), with the daily list's rows (the
 * same numbers as the 14-day list) and the usual high and low for every day.
 */
fun Forecast.monthCalendar(normals: ClimateNormals?, monthOffset: Int = 0, date: Epoch = nowEpoch()): MonthCalendar {
    val calendar = cal
    val today = calendar.localDate(date)
    val first = today.withDayOfMonth(1).plusMonths(monthOffset.toLong())
    val rows = displayDaily(date)
    val usable = normals?.takeIf { it.covers(location) }
    val days = (0 until first.lengthOfMonth()).map { offset ->
        val local = first.plusDays(offset.toLong())
        val day = local.atStartOfDay(calendar.zone).toEpochSecond().toDouble()
        val normal = usable?.normal(day, timeZoneIdentifier)
        MonthCalendar.Day(
            date = day, dayOfMonth = offset + 1,
            forecast = rows.firstOrNull { calendar.localDate(it.date) == local },
            normalHigh = normal?.first, normalLow = normal?.second,
            isToday = local == today, isPast = local.isBefore(today))
    }
    val title = first.month.getDisplayName(TextStyle.FULL, Locale.US) + " " + first.year
    // java.time: Monday is 1 and Sunday 7; weeks here start on Sunday.
    return MonthCalendar(title, first.dayOfWeek.value % 7, days)
}

package com.khanweather.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Today's row in the daily list counts only the rest of today, so it agrees with the Today and
 * tonight cards and the hourly curve (15 Dec 2026, Milton: 77% and 2 mm of snow on the list
 * from flurries that ended by 1 AM, while every card and hour after 7 AM was dry and cloudy).
 */
class RestOfTodayTest {
    private val midnight = torontoMidnight(2026, 12, 15)
    private val models = listOf("gem_seamless", "gfs_seamless", "ecmwf_ifs025", "icon_seamless", "ukmo_seamless", "hrrr")

    private data class Wet(val chance: Double, val mm: Double, val snow: Boolean)

    /** Two days of hours from midnight on the 15th. `wet(h)` gives an hour's chance, mm and kind. */
    private fun forecast(wet: (Int) -> Wet?): Forecast {
        val hours = (0 until 48).map { h ->
            val w = wet(h)
            HourlyForecast(
                time = midnight + h * 3600.0, temperature = 1.0,
                precipitationProbability = w?.chance ?: 2.0, precipitation = w?.mm ?: 0.0,
                condition = if (w == null) WeatherCondition.overcast else if (w.snow) WeatherCondition.snow else WeatherCondition.rain,
                isDay = (h % 24) in 7..16,
            ).apply {
                rain = w?.let { if (it.snow) 0.0 else it.mm } ?: 0.0
                snowfall = w?.let { if (it.snow) it.mm / SnowWater.MM_PER_CM else 0.0 } ?: 0.0
                modelPrecipitation = models.associateWith { w?.mm ?: 0.0 }
            }
        }
        val dayHours = hours.take(24)
        val current = CurrentConditions(midnight, 1.0, -2.0, FeelsLikeKind.apparent, condition = WeatherCondition.overcast, isDay = false)
        val today = DailyForecast(
            date = midnight, high = 4.0, low = -1.0, precipitationProbability = 77.0, condition = WeatherCondition.snow,
            rainSum = dayHours.sumOf { it.rain ?: 0.0 }, snowfallSum = dayHours.sumOf { it.snowfall ?: 0.0 },
            precipitationHours = dayHours.count { (it.precipitation ?: 0.0) >= 0.1 }.toDouble(),
        )
        val tomorrow = DailyForecast(date = midnight + 86400, high = 2.0, low = -2.0, precipitationProbability = 20.0,
            condition = WeatherCondition.overcast)
        return Forecast(Coordinate(43.52, -79.88), "America/Toronto", current, hours, listOf(today, tomorrow), "test", midnight)
    }

    private val morning get() = midnight + 7 * 3600 + 33 * 60

    @Test fun snowThatEndedOvernightLeavesTodayDry() {
        val f = forecast { h -> if (h == 0) Wet(83.0, 1.0, true) else if (h == 1) Wet(42.0, 1.0, true) else null }
        val today = f.displayDay(morning)!!
        assertEquals(2.0, today.precipitationProbability)
        close(0.0, today.snowfallSum)
        close(0.0, today.rainSum)
        assertEquals(0.0, today.precipitationHours)
        assertEquals(WeatherCondition.overcast, today.condition)
        assertFalse(today.isMixedPrecipitation)
        assertTrue(f.dayParts(morning).none { it.condition.isPrecipitation })
        assertEquals(20.0, f.displayDaily(morning)[1].precipitationProbability)
    }

    @Test fun beforeAnyHourHasPassedTheWholeDayCounts() {
        val f = forecast { h -> if (h == 0) Wet(83.0, 1.0, true) else if (h == 1) Wet(42.0, 1.0, true) else null }
        val today = f.displayDay(midnight + 30 * 60)!!
        assertEquals(77.0, today.precipitationProbability)
        assertEquals(WeatherCondition.snow, today.condition)
        close(2 / SnowWater.MM_PER_CM, today.snowfallSum)
    }

    @Test fun rainStillToComeKeepsTodayWet() {
        val f = forecast { h -> if (h == 0) Wet(83.0, 1.0, true) else if (h in 14..16) Wet(70.0, 0.6, false) else null }
        val today = f.displayDay(morning)!!
        assertEquals(77.0, today.precipitationProbability)
        close(1.8, today.rainSum)
        close(0.0, today.snowfallSum)
        assertEquals(WeatherCondition.rain, today.condition)
        assertNull(today.summary)
    }
}

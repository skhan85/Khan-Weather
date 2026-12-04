package com.khanweather.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue

/** Same cases as the iPhone app's ObservedHighTests. */
class ObservedHighTest {
    private val milton = Coordinate(43.5183, -79.8774)
    private val evening = 1796350800.0   // 3 Dec 2026, 9:20 pm EST

    @Test fun windowIsTenToSixLocalSolarTime() {
        val w = ObservedHigh.windowEpochs(evening, milton.longitude)
        assertEquals(9, w.size)
        assertEquals(1796310000.0, w.first())
        assertEquals(1796338800.0, w.last())
        assertTrue(ObservedHigh.isReady(evening, milton.longitude))
        assertFalse(ObservedHigh.isReady(1796328000.0, milton.longitude))
    }

    @Test fun deltaIsInverseDistanceMeanShrunkByBand() {
        assertNull(ObservedHigh.delta(emptyList()))
        assertNull(ObservedHigh.delta(listOf(90.0 to 2.0)))
        close(0.7, ObservedHigh.delta(listOf(15.0 to 1.0)))
        close((0.55 / 400 - 0.45 / 1600) / (1.0 / 400 + 1.0 / 1600), ObservedHigh.delta(listOf(20.0 to 1.0, 40.0 to -1.0)))
        close(4.0, ObservedHigh.delta(listOf(10.0 to 20.0)))
    }

    @Test fun recordedHighNeedsEveryHour() {
        val w = listOf(0.0, 3600.0, 7200.0)
        close(8.0, ObservedHigh.recordedHigh(listOf(60.0 to 5.0, 3500.0 to 8.0, 7300.0 to 6.0, 8700.0 to 30.0), w))
        assertNull(ObservedHigh.recordedHigh(listOf(60.0 to 5.0, 7300.0 to 6.0), w))
    }

    @Test fun modelMeansAndMetars() {
        val one = """{"hourly":{"time":[100,200],"temperature_2m_gfs_seamless":[1,2],"temperature_2m_ecmwf_ifs025":[3,4],"temperature_2m_ecmwf_aifs025_single":[5,null],"temperature_2m_icon_seamless":[7,8],"temperature_2m_ukmo_seamless":[9,10],"temperature_2m_gem_seamless":[11,12]}}"""
        val m = ObservedHigh.parseModelMeans(one)
        close(6.0, m[0][100.0])
        close(7.2, m[0][200.0])
        assertEquals(2, ObservedHigh.parseModelMeans("[$one,$one]").size)
        val metars = ObservedHigh.parseMetars("""[{"icaoId":"CYYZ","lat":43.68,"lon":-79.63,"obsTime":100,"temp":14.5},
            {"icaoId":"CYYZ","lat":43.68,"lon":-79.63,"obsTime":3700,"temp":13.9},{"icaoId":"CYHM","lat":43.17,"lon":-79.93,"obsTime":100,"temp":null}]""")
        assertEquals(1, metars.size)
        assertEquals(2, metars[0].reports.size)
    }

    private fun forecast(high: Double, hours: List<Pair<Double, Double>>, now: Double, nowTemp: Double) = Forecast(
        location = milton, timeZoneIdentifier = "America/Toronto",
        current = CurrentConditions(time = now, temperature = nowTemp, feelsLike = nowTemp, feelsLikeKind = FeelsLikeKind.apparent,
            condition = WeatherCondition.overcast, isDay = false),
        hourly = hours.map { HourlyForecast(time = it.first, temperature = it.second, feelsLike = it.second, condition = WeatherCondition.overcast) },
        daily = listOf(DailyForecast(date = torontoCal.startOfDay(now), high = high, low = 4.0, condition = WeatherCondition.overcast)),
        source = "t", fetchedAt = now,
    )

    @Test fun lowerHighCapsTodaysPastHoursAndNeverGoesBelowNow() {
        val f = forecast(15.0, listOf(1796324400.0 to 14.3, 1796328000.0 to 14.0, 1796353200.0 to 9.0), evening, 10.5)
        val c = ObservedHighCorrection(-0.8, 1796338800.0, emptyList())
        val out = f.applyingObservedHigh(c)
        close(14.2, out.daily[0].high)
        close(14.2, out.hourly[0].temperature)
        close(14.0, out.hourly[1].temperature)
        close(9.0, out.hourly[2].temperature)
        close(11.0, f.applyingObservedHigh(ObservedHighCorrection(-4.0, c.windowEnd, emptyList())).daily[0].high)
        assertSame(f, f.applyingObservedHigh(null))
    }

    @Test fun correctionForAnotherDayIsIgnored() {
        val f = forecast(15.0, emptyList(), evening + 86400, 8.0)
        close(15.0, f.applyingObservedHigh(ObservedHighCorrection(-1.0, 1796338800.0, emptyList())).daily[0].high)
    }
}

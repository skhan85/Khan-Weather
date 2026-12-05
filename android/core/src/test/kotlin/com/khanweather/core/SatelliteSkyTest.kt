package com.khanweather.core

import kotlin.test.*

/** Daytime sky from the weather satellites (tools/score_satellite.py). Same cases as SatelliteSkyTests.swift. */
class SatelliteSkyTest {
    private val milton = Coordinate(43.513, -79.882)
    private val now = nowEpoch()

    private fun forecast(c: WeatherCondition = WeatherCondition.overcast, isDay: Boolean = true) = Forecast(milton, "America/Toronto",
        CurrentConditions(now, 5.0, 3.0, FeelsLikeKind.apparent, humidity = 70.0, condition = c, isDay = isDay),
        emptyList(), emptyList(), "t", now)

    private fun sky(index: Double, minutesAgo: Double = 25.0, sun: Double = 30.0) =
        SatelliteSky(time = now - minutesAgo * 60, clearSkyIndex = index, directIndex = null, sunElevation = sun)

    private val bright get() = sky(SatelliteSky.clearAtOrAbove + 0.1)

    @Test fun sunAndClearSkyMatchTheScorer() {
        val t = 1_782_062_400.0   // 2026-06-21T17:20:00Z
        assertEquals(69.95, SatelliteSky.sunElevation(t, 43.5, -79.9), 0.02)
        val cs = assertNotNull(SatelliteSky.clearSky(t, 43.5, -79.9, 200.0))
        assertEquals(951.3, cs.first, 0.5)
        assertEquals(903.7, cs.second, 0.5)
        assertNull(SatelliteSky.clearSky(t + 12 * 3600, 43.5, -79.9, 200.0))
    }

    @Test fun brightSunSaysClearAndDimSaysCloudy() {
        val sunny = forecast().applyingSatelliteSky(bright, now)
        assertEquals(WeatherCondition.clear, sunny.current.condition)
        assertEquals("the weather satellite, 25 min ago", sunny.skySource)
        assertEquals(WeatherCondition.overcast,
            forecast(WeatherCondition.clear).applyingSatelliteSky(sky(SatelliteSky.cloudyBelow - 0.35), now).current.condition)
        assertEquals(WeatherCondition.mostlyCloudy, forecast(WeatherCondition.clear).applyingSatelliteSky(sky(0.75), now).current.condition)
        assertEquals(WeatherCondition.mainlyClear, forecast().applyingSatelliteSky(sky(0.95), now).current.condition)
    }

    @Test fun firstHourFollowsTheCard() {
        val f = forecast().apply { hourly = listOf(HourlyForecast(time = now - 600, temperature = 5.0, condition = WeatherCondition.overcast)) }
        val shown = f.applyingSatelliteSky(bright, now)
        assertEquals(shown.current.condition, shown.hoursStartingNow(now).first().condition)
    }

    @Test fun leavesRainNightStaleLowSunAndLocalStationsAlone() {
        assertEquals(WeatherCondition.rain, forecast(WeatherCondition.rain).applyingSatelliteSky(bright, now).current.condition)
        assertEquals(WeatherCondition.fog, forecast(WeatherCondition.fog).applyingSatelliteSky(bright, now).current.condition)
        assertEquals(WeatherCondition.overcast, forecast(isDay = false).applyingSatelliteSky(bright, now).current.condition)
        assertEquals(WeatherCondition.overcast, forecast().applyingSatelliteSky(sky(1.0, minutesAgo = 120.0), now).current.condition)
        assertEquals(WeatherCondition.overcast, forecast().applyingSatelliteSky(sky(1.0, sun = 5.0), now).current.condition)
        val local = forecast().apply {
            observation = Observation("Hamilton", now, 5.0, distanceKm = 4.0).apply { condition = WeatherCondition.overcast }
        }
        assertEquals(WeatherCondition.overcast, local.applyingSatelliteSky(bright, now).current.condition, "a station's own sky wins")
    }

    @Test fun parsesNewestStep() {
        val t0 = 1_782_062_400.0 - 1200
        val json = """{"elevation": 200, "hourly": {"time": [$t0, ${t0 + 600}, ${t0 + 1200}, ${t0 + 1800}],
            "shortwave_radiation": [900, 880, 300, null], "direct_normal_irradiance": [850, 820, 0, null]}}"""
        val s = assertNotNull(SatelliteSkyProvider.parse(json.toByteArray(), Coordinate(43.5, -79.9), 1_782_062_400.0 + 1500))
        assertEquals(t0 + 1200, s.time)
        assertEquals(300.0 / 951, s.clearSkyIndex, 0.02)
        assertEquals(0.0, s.directIndex ?: -1.0, 0.001)
    }
}

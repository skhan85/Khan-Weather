package com.khanweather.core

import kotlin.test.*

class StormWatchAndNowcastTest {
    private val milton = Coordinate(43.513, -79.882)
    private val now = 1795000000.0

    @Test fun stormWatchDetectsUpwindHeavyRainAndRespectsQuietPeriod() {
        val ctx = StormContext(steeringSpeed = 40.0, steeringFrom = 270.0, cape = 450.0, maxChance = 80.0, temperature = 18.0)
        val pts = assertNotNull(StormWatch.scanPoints(milton, ctx))
        assertEquals(15, pts.size)
        val hit = StormWatch.assess(
            samples = listOf(StormSample(16.0, 0.0, pts[3].coordinate, rain = 14.0, snow = 0.0)),
            overhead = RadarNow(0.0, 0.0, now),
            context = ctx,
            now = now,
        )
        assertNotNull(hit)
        assertEquals(StormHeadsUp.Kind.thunderstorm, hit.kind)
        assertEquals(StormHeadsUp.Source.radar, hit.source)
        assertNotNull(StormWatch.shouldNotify(hit, lastNotified = now - 4 * 3600, now = now))
        assertNull(StormWatch.shouldNotify(hit, lastNotified = now - 1800, now = now))
    }

    @Test fun upcomingWetWindowsSplitsSeparatedStorms() {
        val hours = (1..18).map { h ->
            val wet = h in listOf(3, 4, 10, 11)
            HourlyForecast(
                now + h * 3600,
                10.0,
                precipitation = if (wet) 1.5 else 0.0,
                precipitationProbability = if (wet) 80.0 else 10.0,
                condition = if (wet) WeatherCondition.rain else WeatherCondition.clear,
            )
        }
        val windows = RainHeadsUp.upcomingWetWindows(hours, now = now, within = 24, gap = 2 * 3600.0, maxCount = 3)
        assertEquals(2, windows.size)
        assertEquals(now + 3 * 3600, windows[0].first)
        assertEquals(now + 10 * 3600, windows[1].first)
    }

    @Test fun morningBriefingFormatsTodaySummary() {
        val f = Forecast(
            milton, "America/Toronto",
            CurrentConditions(now, 4.0, 1.0, FeelsLikeKind.apparent, condition = WeatherCondition.partlyCloudy, isDay = true),
            emptyList(),
            listOf(
                DailyForecast(now, 12.0, -1.0, condition = WeatherCondition.rain, precipitationProbability = 63.0, windGustsMax = 55.0),
                DailyForecast(now + 86400, 9.0, 2.0, condition = WeatherCondition.clear, precipitationProbability = 10.0),
            ),
            "t", now,
        )
        val msg = assertNotNull(MorningBriefing.next(f, now = now))
        assertTrue(msg.title.startsWith("Today:"))
        assertTrue(msg.body.contains("60% chance"))
        assertTrue(msg.body.contains("gusts to"))
        assertTrue(msg.body.contains("freezing tonight"))
    }

    @Test fun stationOnlyPrecipitationDoesNotFabricateStoppingTime() {
        val slots = (0 until 8).map { PrecipitationSlot(now + it * 900.0, 0.0) }
        val f = Forecast(
            milton, "America/Toronto",
            CurrentConditions(now, -3.0, -3.0, FeelsLikeKind.windChill, condition = WeatherCondition.snow, isDay = true),
            emptyList(), emptyList(), "t", now, minutely = slots,
        )
        val n = f.nowcast(now + 13 * 60.0)
        assertEquals(Nowcast(Nowcast.Kind.snow, Nowcast.Change.Now), n)
        assertEquals("Snow now", n?.text)
        assertNull(n?.minutesUntilChange)
    }
}

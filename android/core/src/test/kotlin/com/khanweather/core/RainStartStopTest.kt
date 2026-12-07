package com.khanweather.core

import kotlin.test.*

/**
 * 6 Dec, 9:55 pm in Milton: card "Drizzle" (light rain at Burlington Pier and Pearson, radar dry here),
 * Next 2 hours "Rain stopping in about 1 hr 5 min", notification "Rain starting in about 50 min".
 * ECCC's radar was clean over Milton with a band arriving at 10:36-10:42. Same cases as iOS RainStartStopTests.
 */
class RainStartStopTest {
    private val milton = Coordinate(43.5183, -79.8774)
    private val now = nowEpoch()

    private fun forecast(): Forecast {
        val f = Forecast(milton, "America/Toronto",
            CurrentConditions(now, 12.0, 12.0, FeelsLikeKind.apparent, humidity = 96.0, condition = WeatherCondition.overcast, isDay = false),
            emptyList(), emptyList(), "t", now)
        val start = kotlin.math.floor(now / 900) * 900
        // Radar band folded into the slots: dry for 40 minutes, then rain.
        f.minutely = (0 until 9).map { i -> val a = if (i in 3..4) 1.0 else 0.0; PrecipitationSlot(start + i * 900, a, a) }
        val o = Observation("3 Netatmo stations in Milton", now, 12.0, distanceKm = 3.0)
        o.noteDrizzle("Burlington Pier", 25.0, WeatherCondition.rain, now, now)
        o.noteDrizzle("Toronto/Pearson Intl", 30.0, WeatherCondition.rain, now, now)
        f.observation = o
        return f
    }

    @Test fun radarBandComingIsNotDrizzleNow() {
        val f = forecast()
        assertEquals(WeatherCondition.drizzle, f.agreeingNowWithNowcast(now).current.condition)
        val withRadar = forecast().apply { radarRainDue = true }
        val shown = withRadar.agreeingNowWithNowcast(now)
        assertEquals(WeatherCondition.overcast, shown.current.condition)
        assertTrue(shown.nowcast(now)?.change is Nowcast.Change.Starting)
        assertNotNull(RainHeadsUp.shouldNotify(shown.nowcast(now), null, now))
    }

    @Test fun drizzleCardWithRainComingSaysSo() {
        val f = forecast().apply { observation = null; current.condition = WeatherCondition.drizzle }
        val n = f.nowcast(now)
        assertTrue(n?.change is Nowcast.Change.Heavier, "$n")
        assertTrue(n!!.text.startsWith("Drizzle now, rain in about "))
        assertNull(RainHeadsUp.shouldNotify(n, null, now))
    }

    @Test fun shownWetHoldsBackStartingHeadsUp() {
        val starting = Nowcast(Nowcast.Kind.rain, Nowcast.Change.Starting(50))
        assertNotNull(RainHeadsUp.shouldNotify(starting, null, now))
        assertNull(RainHeadsUp.shouldNotify(starting, null, now, shownWet = true))
    }
}

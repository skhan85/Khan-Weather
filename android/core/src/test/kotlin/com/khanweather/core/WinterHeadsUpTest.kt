package com.khanweather.core

import kotlin.test.*

/** Same cases as WinterHeadsUpTests.swift. */
class WinterHeadsUpTest {
    private val tz = "America/Toronto"
    /** 2026-12-15 2:00 PM in Toronto. */
    private val twoPM = 1_797_361_200.0

    private fun hour(
        t: Epoch, temp: Double, rain: Double = 0.0, snow: Double = 0.0, pop: Double = 0.0,
        condition: WeatherCondition? = null, models: Int? = null, freezing: Int? = null,
    ): HourlyForecast {
        val wet = rain > 0 || snow > 0
        return HourlyForecast(
            t, temp, precipitationProbability = pop, precipitation = rain + snow * 0.7,
            condition = condition ?: if (snow > 0) WeatherCondition.snow else if (wet) WeatherCondition.rain else WeatherCondition.overcast,
            rain = rain, snowfall = snow, modelCount = models, modelsFreezing = freezing,
        )
    }

    private fun forecast(hours: List<HourlyForecast>, now: Epoch) = Forecast(
        Coordinate(43.513, -79.882), tz,
        CurrentConditions(now, 2.0, 0.0, FeelsLikeKind.windChill, condition = WeatherCondition.overcast, isDay = true),
        hours, emptyList(), "test", now,
    )

    /** Hours 1..24 after [now]; [make] gives the i-th hour or null for a dry 2° hour. */
    private fun hours(now: Epoch, make: (Int, Epoch) -> HourlyForecast?): List<HourlyForecast> =
        (1..24).map { i -> val t = now + i * 3600.0; make(i, t) ?: hour(t, 2.0) }

    @Test fun rainBelowZeroWithModelsAgreeingIsIce() {
        val f = forecast(hours(twoPM) { i, t ->
            if (i in 13..16) hour(t, if (i == 14) -1.5 else -0.5, rain = 0.8, pop = if (i == 15) 80.0 else 60.0, models = 8, freezing = 6) else null
        }, twoPM)
        val ice = assertNotNull(WinterHeadsUp.ice(f, twoPM))
        assertEquals(twoPM + 13 * 3600, ice.start)
        assertEquals(twoPM + 17 * 3600, ice.end)
        assertFalse(ice.drizzleOnly)
        assertEquals(-1.5, ice.coldest)
        assertEquals(80.0, ice.chance)
        assertNull(ice.fireAt)
        assertEquals("Freezing rain likely", WinterHeadsUp.iceTitle(ice))
    }

    @Test fun fewModelsFreezingIsNotIce() {
        val f = forecast(hours(twoPM) { i, t ->
            if (i in 13..16) hour(t, -0.5, rain = 0.8, pop = 80.0, models = 8, freezing = 3) else null
        }, twoPM)
        assertNull(WinterHeadsUp.ice(f, twoPM))
    }

    @Test fun mostlySnowIsNotIce() {
        val f = forecast(hours(twoPM) { i, t -> if (i == 5) hour(t, -1.0, rain = 0.2, snow = 2.0, pop = 80.0) else null }, twoPM)
        assertNull(WinterHeadsUp.ice(f, twoPM))
    }

    @Test fun namedFreezingDrizzleSoon() {
        val f = forecast(hours(twoPM) { i, t ->
            if (i == 2) hour(t, 0.0, rain = 0.1, pop = 45.0, condition = WeatherCondition.freezingDrizzle) else null
        }, twoPM)
        val ice = assertNotNull(WinterHeadsUp.ice(f, twoPM))
        assertTrue(ice.drizzleOnly)
        assertEquals("Freezing drizzle possible", WinterHeadsUp.iceTitle(ice))
    }

    @Test fun iceFoundAtMidnightWaitsFor7AM() {
        val midnight = twoPM + 10 * 3600
        val f = forecast(hours(midnight) { i, t ->
            if (i == 9) hour(t, -1.0, rain = 1.0, pop = 70.0, condition = WeatherCondition.freezingRain) else null
        }, midnight)
        val ice = assertNotNull(WinterHeadsUp.ice(f, midnight))
        assertEquals(midnight + 7 * 3600, ice.fireAt)
    }

    @Test fun snowTonightTotalsTheNightAndWaitsFor6PM() {
        val threePM = twoPM + 3600
        val f = forecast(hours(threePM) { i, t ->
            // 7 PM to 2 AM: 1 cm an hour. 10 AM tomorrow is outside the night.
            when {
                i in 4..11 -> hour(t, -3.0, snow = 1.0, pop = 70.0)
                i == 19 -> hour(t, -3.0, snow = 5.0, pop = 90.0)
                else -> null
            }
        }, threePM)
        val snow = assertNotNull(WinterHeadsUp.snowTonight(f, threePM))
        assertEquals(8.0, snow.centimetres, 0.001)
        assertEquals(threePM + 4 * 3600, snow.start)
        assertEquals(threePM + 12 * 3600, snow.end)
        assertEquals(threePM + 3 * 3600, snow.fireAt)
        assertEquals("2026-12-15", snow.dayKey)
        assertEquals("About 8 cm of snow tonight", WinterHeadsUp.snowTitle(snow, PrecipitationUnit.metric))
    }

    @Test fun noSnowHeadsUpForALittleSnowOrLateAtNight() {
        val threePM = twoPM + 3600
        val light = forecast(hours(threePM) { i, t -> if (i in 4..6) hour(t, -3.0, snow = 0.5, pop = 70.0) else null }, threePM)
        assertNull(WinterHeadsUp.snowTonight(light, threePM))
        val elevenPM = twoPM + 9 * 3600
        val late = forecast(hours(elevenPM) { i, t -> if (i in 1..6) hour(t, -3.0, snow = 2.0, pop = 80.0) else null }, elevenPM)
        assertNull(WinterHeadsUp.snowTonight(late, elevenPM))
    }

    /** Rain 3-5 PM at 2°, then -1.5° from 8 PM falling to -4.5° by 2 AM. */
    private fun refreezeHours(freezing: Int, freezeFrom: Int = 6): List<HourlyForecast> = hours(twoPM) { i, t ->
        when (i) {
            in 1..3 -> hour(t, 2.0, rain = 1.0, pop = 80.0)
            in freezeFrom..(freezeFrom + 6) -> hour(t, -1.5 - (i - freezeFrom) * 0.5, models = 8, freezing = freezing)
            else -> hour(t, 0.5)
        }
    }

    @Test fun rainThenFreezeIsIcyRoads() {
        val r = assertNotNull(WinterHeadsUp.refreeze(forecast(refreezeHours(7), twoPM), twoPM))
        assertEquals(twoPM + 4 * 3600, r.wetUntil)
        assertEquals(twoPM + 6 * 3600, r.freezeAt)
        assertEquals(-4.5, r.coldest, 0.001)
    }

    @Test fun noIcyRoadsWhenFewModelsFreezeOrTheFreezeIsLate() {
        assertNull(WinterHeadsUp.refreeze(forecast(refreezeHours(2), twoPM), twoPM))
        assertNull(WinterHeadsUp.refreeze(forecast(refreezeHours(7, freezeFrom = 13), twoPM), twoPM))
    }

    @Test fun noIcyRoadsWithoutRain() {
        val f = forecast(hours(twoPM) { i, t -> if (i >= 6) hour(t, -3.0, models = 8, freezing = 8) else null }, twoPM)
        assertNull(WinterHeadsUp.refreeze(f, twoPM))
    }
}

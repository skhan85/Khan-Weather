package com.khanweather.core

import kotlin.test.*

/**
 * 11 Dec 2026, 8:45 am in Milton: dry, all 5 rain gauges caught nothing, but the card said "Light rain, 3°"
 * and "Rain stopping in about 30 min" (Models "Rain now, 4 of 10 agree"). A minute later the Stations chip
 * flipped to "Rain, Burlington Pier +2", 23 km away on the lake. Mirrors DryGaugesModelMinorityTests.swift.
 */
class DryGaugesModelMinorityTest {
    private val miltonSpot = Coordinate(43.513, -79.882)
    private val now = kotlin.math.floor(nowEpoch() / 900) * 900

    private fun milton(modelsWet: Int = 4, gauges: Int? = 5, wetKm: Double = 22.0): Forecast {
        val f = Forecast(miltonSpot, "America/Toronto",
            CurrentConditions(now, 3.0, 0.0, FeelsLikeKind.apparent, humidity = 91.0, condition = WeatherCondition.overcast, isDay = true),
            emptyList(), emptyList(), "t", now)
        // The single model behind the 15-minute data: 0.2 mm now with a trace of snow, 0.1 mm next.
        f.minutely = (0 until 8).map { i ->
            val t = now + i * 900
            when (i) {
                0 -> PrecipitationSlot(t, 0.2, 0.19, 0.01)
                1 -> PrecipitationSlot(t, 0.1, 0.1)
                else -> PrecipitationSlot(t, 0.0)
            }
        }
        val hour = kotlin.math.floor(now / 3600) * 3600
        f.hourly = (0 until 3).map { i ->
            HourlyForecast(hour + i * 3600, 3.0, condition = WeatherCondition.overcast).apply { modelCount = 10; this.modelsWet = modelsWet }
        }
        val o = Observation("5 Netatmo stations", now, 3.0, distanceKm = 2.0)
        o.rainGauges = gauges
        o.rainLastHourMm = if (gauges == null) null else 0.0
        o.noteDrizzle("Burlington Pier", wetKm, WeatherCondition.rain, now, now)
        o.noteDrizzle("Hamilton Airport", 27.0, WeatherCondition.rain, now, now)
        o.noteDrizzle("Toronto Pearson", 33.0, WeatherCondition.rain, now, now)
        f.observation = o
        return f
    }

    @Test fun dryGaugesBeatAModelMinorityAndFarRainReports() {
        val f = milton()
        assertEquals(22.0, f.observation?.nearbyWetKm)
        val slots = f.nowcastSlots(now)
        assertFalse(slots[0].isWet, "a trace of model snow doesn't stop the gauges from vetoing rain now")
        assertFalse(slots[1].isWet, "4 of 10 models isn't enough to keep the next slot's rain")
        assertNull(f.nowcast(now), "no \"Rain stopping in about 30 min\"")
        val shown = f.agreeingNowWithNowcast(now)
        assertFalse(shown.current.condition.isPrecipitation, "the card doesn't say Light rain or Drizzle")
        assertTrue(shown.rainReportsHere.isEmpty())
        val stations = f.nowcastChips(now).firstOrNull { it.source == "Stations" }
        assertEquals("Dry", stations?.value)
        assertEquals("5 rain gauges", stations?.detail)
    }

    @Test fun withoutGaugesTheModelAndReportsStillCount() {
        val f = milton(gauges = null)
        assertEquals(Nowcast.Kind.rain, f.nowcast(now)?.kind)
        assertEquals("Burlington Pier", f.rainReportsHere.firstOrNull())
        assertEquals("Rain", f.nowcastChips(now).firstOrNull { it.source == "Stations" }?.value)
    }

    @Test fun mostModelsWetKeepsRainDueSoon() {
        val slots = milton(modelsWet = 7).nowcastSlots(now)
        assertFalse(slots[0].isWet, "dry gauges still say it isn't raining now")
        assertTrue(slots[1].isWet, "7 of 10 models: the rain due in 15 min stays")
    }

    @Test fun rainReportedCloseByStillCounts() {
        val f = milton(wetKm = 8.0)
        assertEquals(3, f.rainReportsHere.size)
        assertEquals("Rain", f.nowcastChips(now).firstOrNull { it.source == "Stations" }?.value)
    }

    @Test fun radarEchoOverTheSpotKeepsTheRain() {
        val f = milton()
        f.radar = RadarNow(1.2, 0.0, now)
        assertFalse(f.localGaugesSayDry)
        assertTrue(f.nowcastSlots(now)[0].isWet)
    }
}

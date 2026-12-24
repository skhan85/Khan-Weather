package com.khanweather.core

import kotlin.test.*

/** Exact dry time, the source chips under Next 2 hours and the detail tiles' trend numbers. Same cases as iOS NowcastSourcesTests. */
class NowcastSourcesTest {
    private val start = 1_762_956_000.0
    private val milton = Coordinate(43.5, -79.9)

    private fun forecast(mm: List<Double>, temp: Double = 5.0): Forecast {
        val f = Forecast(milton, "America/Toronto",
            CurrentConditions(start, temp, temp, FeelsLikeKind.apparent, humidity = 70.0, condition = WeatherCondition.overcast, isDay = true),
            emptyList(), emptyList(), "t", start)
        f.minutely = mm.mapIndexed { i, v -> PrecipitationSlot(start + i * 900, v, v) }
        return f
    }

    @Test fun dryHeadlineForTheWholeWindow() {
        assertEquals("Dry for at least the next 2 hours", forecast(List(8) { 0.0 }).dryHeadline(start))
        assertNull(forecast(listOf(0.0, 0.0, 0.6, 0.6, 0.0, 0.0, 0.0, 0.0)).dryHeadline(start))
    }

    @Test fun dryHeadlineWhenDataEndsSooner() {
        assertEquals("Dry for the next 1 hr 5 min", forecast(List(5) { 0.0 }).dryHeadline(start + 600))
    }

    @Test fun radarFrameSharpensTheStart() {
        val f = forecast(listOf(0.0, 0.0, 0.6, 0.6, 0.6, 0.0, 0.0, 0.0))
        f.nowcastEvidence = NowcastEvidence(modelFirstWet = start + 1800, radarSource = "ECCC Radar 1km", radarFirstEcho = start + 36 * 60)
        assertEquals(Nowcast.Change.Starting(35), f.nowcast(start)?.change)
    }

    /** 23 Dec, 11:14 pm in Milton: Models chip "Dry" while two models had light rain. Same as iOS. */
    @Test fun modelsChipShowsASplit() {
        fun chip(wet: Int, n: Int): NowcastChip? {
            val f = forecast(List(8) { 0.0 })
            f.hourly = listOf(HourlyForecast(start, 5.0, condition = WeatherCondition.overcast).apply { modelCount = n; modelsWet = wet })
            f.nowcastEvidence = NowcastEvidence()
            return f.nowcastChips(start + 600).firstOrNull { it.source == "Models" }
        }
        assertEquals("Dry", chip(0, 6)?.value)
        assertEquals("Mostly dry", chip(2, 6)?.value)
        assertEquals("2 of 6 show rain", chip(2, 6)?.detail)
        assertEquals(false, chip(2, 6)?.wet)
        assertEquals("Light rain", chip(3, 6)?.value)
        assertEquals(true, chip(3, 6)?.wet)
        assertEquals("Dry", chip(1, 2)?.value)
    }

    @Test fun chipsAgreeAndDisagree() {
        val f = forecast(listOf(0.0, 0.0, 0.6, 0.6, 0.6, 0.0, 0.0, 0.0))
        val o = Observation("Milton", start, 5.0, distanceKm = 2.0)
        o.rainGauges = 3
        o.rainLastHourMm = 0.0
        f.observation = o
        f.nowcastEvidence = NowcastEvidence.models(f.minutely, start).copy(radarSource = "ECCC Radar 1km")
        val chips = f.nowcastChips(start)
        assertEquals(listOf("Radar", "Models", "Stations"), chips.map { it.source })
        assertEquals("Dry", chips[0].value)
        assertEquals("ECCC radar", chips[0].detail)
        assertEquals("Rain in 30 min", chips[1].value)
        assertEquals("Dry", chips[2].value)
        assertEquals("3 rain gauges", chips[2].detail)
        val headlineWet = f.nowcast(start) != null
        for (c in chips) assertEquals(c.wet == headlineWet, c.agrees)
    }

    /** 13 Dec, 7:18 am in Milton: neither radar answered and the card showed no Radar box. Same as iOS. */
    @Test fun radarNoReadingChip() {
        var f = forecast(List(8) { 0.0 })
        assertFalse(f.nowcastChips(start).any { it.source == "Radar" })
        val missing = radarGaveNoReading(true, true, true, null, relayHasFrames = false)
        assertTrue(missing)
        f = f.markingRadarNoReading(missing)
        val chip = f.nowcastChips(start).first()
        assertEquals("Radar", chip.source)
        assertEquals("No reading", chip.value)
        assertEquals("Radar didn't answer", chip.detail)
        assertFalse(chip.agrees)
        assertEquals("Dry for at least the next 2 hours", f.dryHeadline(start))
    }

    @Test fun radarNoReadingOnlyWhenBothRadarsGaveNothing() {
        val reading = RadarNow(0.0, 0.0, start)
        assertFalse(radarGaveNoReading(false, true, true, null, false))
        assertFalse(radarGaveNoReading(true, false, true, null, false))
        assertFalse(radarGaveNoReading(true, true, false, null, false))
        assertFalse(radarGaveNoReading(true, true, true, reading, false))
        assertFalse(radarGaveNoReading(true, true, true, null, true))
        val f = forecast(List(8) { 0.0 })
        f.nowcastEvidence = NowcastEvidence(radarSource = "ECCC Radar 1km")
        assertEquals("Dry", f.markingRadarNoReading(true).nowcastChips(start).first { it.source == "Radar" }.value)
    }

    @Test fun reportChip() {
        val f = forecast(List(8) { 0.0 })
            .applyingReports(listOf(ConditionReport(kind = ReportKind.drizzle, time = start - 300, latitude = 43.5, longitude = -79.9)), start)
        val chip = f.nowcastChips(start).first { it.source == "Reports" }
        assertEquals("Drizzle", chip.value)
        assertEquals("You, 5 min ago", chip.detail)
        assertTrue(chip.agrees)
    }

    @Test fun pressureLabel() {
        assertEquals("Rising · +8 hPa in 3 hr", PressureTrend.label(8.2, PressureUnit.hPa))
        assertEquals("Falling · -0.3 kPa in 3 hr", PressureTrend.label(-3.4, PressureUnit.kPa))
        assertEquals("Steady over 3 hr", PressureTrend.label(0.4, PressureUnit.hPa))
    }

    @Test fun seriesMarksNow() {
        val f = forecast(listOf(0.0))
        f.hourly = (0 until 6).map { i -> HourlyForecast(start + i * 3600, 5.0, condition = WeatherCondition.overcast).also { it.pressure = 1000.0 + i } }
        f.recentHours = (1..3).map { k -> HourlyForecast(start - k * 3600, 5.0, condition = WeatherCondition.overcast).also { it.pressure = 1000.0 - k } }
        val s = f.series(back = 3, ahead = 3, date = start + 60) { it.pressure }
        assertEquals(listOf(997.0, 998.0, 999.0, 1000.0, 1001.0, 1002.0), s?.first)
        assertEquals(3, s?.second)
    }
}

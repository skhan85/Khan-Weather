package com.khanweather.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class LikelyRangeTest {
    @Test fun rangeTextShowsOnlyWideParts() {
        val d = DailyForecast(date = 0.0, high = 4.0, low = -2.0, condition = WeatherCondition.overcast)
        assertNull(d.likelyRangeText(TemperatureUnit.celsius))
        d.highRangeDown = 1.2; d.highRangeUp = 1.9
        d.lowRangeDown = 0.3; d.lowRangeUp = 0.4
        assertEquals("High 3° to 6°", d.likelyRangeText(TemperatureUnit.celsius))
        d.lowRangeDown = 1.5; d.lowRangeUp = 1.0
        assertEquals("High 3° to 6°, low -4° to -1°", d.likelyRangeText(TemperatureUnit.celsius))
    }

    @Test fun appNumbersKeptWhenModelsWrittenLater() {
        val log = AccuracyLog()
        log.record(AccuracyLog.Forecast("2026-12-24", emptyMap(), emptyMap(), 4.0, -2.0))
        log.record(AccuracyLog.Forecast("2026-12-24", emptyMap(), emptyMap(), 9.0, 9.0))
        assertEquals(4.0, log.forecasts.first().appHigh)
        log.record(AccuracyLog.Observed("2026-12-24", 5.0, -1.0, "Milton"))
        val c = log.latestAppCheck("2026-12-25")
        assertEquals(4.0, c?.saidHigh)
        assertEquals(-1.0, c?.wasLow)
        assertNull(log.latestAppCheck("2026-12-29"))
        assertEquals(1, log.appScore()?.first)
    }
}

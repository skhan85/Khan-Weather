package com.khanweather.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

class ModelAgreementTest {
    private val now = 1_794_000_000.0

    @Test fun confidenceDetailExplainsTempAndPrecipAgreement() {
        val h = HourlyForecast(
            time = now + 3600,
            temperature = 5.0,
            condition = WeatherCondition.overcast,
            modelLow = 4.0,
            modelHigh = 5.5,
            modelCount = 8,
            modelsWet = 4,
        )
        val detail = assertNotNull(ModelAgreement.confidence(h, TemperatureUnit.celsius))
        assertEquals(ForecastConfidence.sure, detail.temperatureLevel)
        assertEquals(ForecastConfidence.unsure, detail.precipitationLevel)
        assertEquals(ForecastConfidence.unsure, detail.level)
        assertTrue(detail.explanation.contains("1.5°C"))
        assertTrue(detail.explanation.contains("4 of 8 wet"))

        val day = DailyForecast(date = now, high = 8.0, low = 2.0, condition = WeatherCondition.rain, modelSpread = 1.8)
        val agreeHour = h.copy(modelsWet = 7)
        val dayDetail = assertNotNull(ModelAgreement.confidence(day, listOf(agreeHour), TemperatureUnit.celsius))
        assertEquals(ForecastConfidence.sure, dayDetail.level)
        assertTrue(dayDetail.explanation.contains("7 of 8 models call it wet"))
    }
}

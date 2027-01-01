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

    @Test fun widgetNoteOnlyWhenModelsReallyDisagree() {
        val day = DailyForecast(date = now, high = 8.0, low = 2.0, condition = WeatherCondition.overcast, modelSpread = 3.0)
        assertEquals(null, ModelAgreement.widgetNote(day))
        assertEquals("Models disagree today", ModelAgreement.widgetNote(day.copy(modelSpread = 5.0)))
        val split = HourlyForecast(time = now + 3600, temperature = 5.0, condition = WeatherCondition.overcast,
            modelCount = 8, modelsWet = 4)
        assertEquals("Models disagree today", ModelAgreement.widgetNote(day, listOf(split)))
    }

    @Test fun anomalyDetectionDownweightsOutlierAndKeepsCoreConfidence() {
        val temps = mapOf(
            WeatherModel.europeAI to 10.0,
            WeatherModel.europe to 10.2,
            WeatherModel.canada to 10.4,
            WeatherModel.us to 10.6,
            WeatherModel.germany to 10.8,
            WeatherModel.uk to 18.5,
        )
        val anomaly = ModelBlend.detectAnomalies(temps)
        assertEquals(setOf(WeatherModel.uk), anomaly.outliers)
        assertEquals(0.8, anomaly.coreSpread, 0.001)

        val blended = assertNotNull(ModelBlend.blend(temps, 6.0))
        assertTrue(blended < 11.5)

        val h = HourlyForecast(
            time = now + 7200,
            temperature = blended,
            condition = WeatherCondition.overcast,
            modelLow = 10.0,
            modelHigh = 18.5,
            modelCount = 6,
            modelsWet = 0,
            modelTemperatures = temps.mapKeys { it.key.raw },
        )
        val detail = assertNotNull(ModelAgreement.confidence(h, TemperatureUnit.celsius))
        assertEquals(ModelAgreement.UncertaintyKind.outlier, detail.uncertaintyKind)
        assertEquals(listOf(WeatherModel.uk.raw), detail.outlierModels)
        assertEquals(ForecastConfidence.sure, detail.temperatureLevel)
        assertTrue(detail.explanation.contains("1 outlier model differs"))
    }

    @Test fun distinguishesNormalSpreadFromGenuinelyUncertainWeather() {
        val broad = mapOf(
            WeatherModel.europeAI to 8.0,
            WeatherModel.europe to 10.0,
            WeatherModel.canada to 12.0,
            WeatherModel.us to 14.0,
            WeatherModel.germany to 16.0,
            WeatherModel.uk to 18.0,
        )
        assertTrue(ModelBlend.detectAnomalies(broad).outliers.isEmpty())

        val uncertain = HourlyForecast(
            time = now + 14400,
            temperature = 13.0,
            condition = WeatherCondition.overcast,
            modelLow = 8.0,
            modelHigh = 18.0,
            modelCount = 6,
            modelsWet = 3,
            modelTemperatures = broad.mapKeys { it.key.raw },
        )
        val uDetail = assertNotNull(ModelAgreement.confidence(uncertain, TemperatureUnit.celsius))
        assertEquals(ModelAgreement.UncertaintyKind.genuinelyUncertain, uDetail.uncertaintyKind)
        assertTrue(uDetail.explanation.startsWith("Genuinely uncertain:"))

        val normal = HourlyForecast(
            time = now + 14400,
            temperature = 11.5,
            condition = WeatherCondition.rain,
            modelLow = 10.0,
            modelHigh = 13.5,
            modelCount = 8,
            modelsWet = 7,
        )
        val nDetail = assertNotNull(ModelAgreement.confidence(normal, TemperatureUnit.celsius))
        assertEquals(ModelAgreement.UncertaintyKind.normalSpread, nDetail.uncertaintyKind)
    }
}

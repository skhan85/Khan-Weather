package com.khanweather.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** The hourly chance of rain mixes in the share of wet ensemble runs, except in Europe (EnsembleChanceTests.swift). */
class EnsembleChanceTest {
    private val milton = Coordinate(43.51, -79.88)
    private val london = Coordinate(51.51, -0.13)
    private val lahore = Coordinate(31.55, 74.34)

    @Test fun regionsAndUrl() {
        assertTrue(OpenMeteoProvider.usesEnsembleChance(milton))
        assertTrue(OpenMeteoProvider.usesEnsembleChance(lahore))
        assertFalse(OpenMeteoProvider.usesEnsembleChance(london))
        val url = OpenMeteoProvider().ensembleChanceURL(milton)
        assertTrue(url.startsWith("https://ensemble-api.open-meteo.com/v1/ensemble?"))
        assertTrue(url.contains("icon_seamless"))
    }

    @Test fun weightsByLead() {
        assertEquals(0.7, ModelBlend.ensembleChanceWeight(3.0))
        assertEquals(0.8, ModelBlend.ensembleChanceWeight(60.0))
        assertEquals(0.9, ModelBlend.ensembleChanceWeight(100.0))
        assertEquals(76.0, ModelBlend.ensembleChance(20.0, 100.0, 0.7))
        assertEquals(40.0, ModelBlend.ensembleChance(null, 40.0, 0.7))
    }

    @Test fun parsesWetShareAcrossEnsembles() {
        val json = """
        {"hourly": {"time": [1795000000, 1795003600],
          "precipitation_icon_seamless": [0.5, 0.0], "precipitation_member01_icon_seamless": [0.3, 0.0],
          "precipitation_member02_icon_seamless": [0.0, 0.0], "precipitation_member03_icon_seamless": [0.1, null],
          "precipitation_ukmo_global_ensemble_20km": [0.0, 0.0], "precipitation_member01_ukmo_global_ensemble_20km": [0.1, 0.0],
          "precipitation_ecmwf_ifs025": [1.0, 0.0], "precipitation_member01_ecmwf_ifs025": [0.2, 0.0],
          "temperature_2m_icon_seamless": [5.0, 5.0]}}
        """.trimIndent().toByteArray()
        val shares = OpenMeteoProvider.parseEnsembleShares(json)!!
        assertEquals(50.0, shares[1795000000L]!!, 0.001)
        assertEquals(0.0, shares[1795003600L]!!, 0.001)
    }

    @Test fun applyingMarksHoursThenMixesOnce() {
        val t0 = 1795000000L / 3600 * 3600
        val now = t0.toDouble()
        val models = BlendRegion.at(milton).models.map { it.raw }
        val fields = models.map { "\"temperature_2m_$it\": [5.0, 5.0]" }
        val blend = "{\"hourly\": {\"time\": [$t0, ${t0 + 3600}], ${fields.joinToString(", ")}}}".toByteArray()
        val temps = OpenMeteoProvider.parseBlend(blend, BlendRegion.at(milton), null, now, milton)
        temps.ensembleShares = mapOf(t0 to 100.0)
        val hours = listOf(
            HourlyForecast(time = now, temperature = 5.0, precipitationProbability = 20.0, condition = WeatherCondition.overcast),
            HourlyForecast(time = now + 3600, temperature = 5.0, precipitationProbability = 20.0, condition = WeatherCondition.overcast),
        )
        val current = CurrentConditions(now, 5.0, 5.0, FeelsLikeKind.apparent, condition = WeatherCondition.overcast, isDay = true)
        val f = Forecast(milton, "America/Toronto", current, hours, emptyList(), "test", now).applying(temps)
        assertEquals(100.0, f.hourly[0].ensembleWetShare)
        assertEquals(0.7, f.hourly[0].ensembleWeight)
        assertNull(f.hourly[1].ensembleWetShare)
        val before = f.hourly[0].precipitationProbability!!
        val mixed = ModelBlend.applyingEnsembleChance(f.hourly)
        assertEquals(Math.round(70.0 + 0.3 * before).toDouble(), mixed[0].precipitationProbability)
        assertNull(mixed[0].ensembleWetShare)
        assertEquals(mixed, ModelBlend.applyingEnsembleChance(mixed), "a second pass changes nothing")
    }
}

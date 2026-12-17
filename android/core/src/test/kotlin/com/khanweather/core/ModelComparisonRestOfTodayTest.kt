package com.khanweather.core

import kotlin.test.Test
import kotlin.test.assertEquals

/** Mirrors ModelComparisonRestOfTodayTests.swift: today's rain, snow and icon count only the hours still to come. */
class ModelComparisonRestOfTodayTest {
    /** Midnight Dec 15 2026 in Toronto, and 8 PM that evening. */
    private val midnight = 1797310800.0
    private val now = midnight + 20 * 3600
    private val json = """{"daily":{"time":[1797310800,1797397200],"weather_code_gem_seamless":[71,3],"temperature_2m_max_gem_seamless":[3.0,2.0],"temperature_2m_min_gem_seamless":[1.0,-2.0],"rain_sum_gem_seamless":[0,0],"showers_sum_gem_seamless":[0,0],"snowfall_sum_gem_seamless":[1.4,0],"weather_code_gfs_seamless":[61,61],"temperature_2m_max_gfs_seamless":[3.0,2.5],"temperature_2m_min_gfs_seamless":[0.0,-2.0],"rain_sum_gfs_seamless":[3.0,4.0],"showers_sum_gfs_seamless":[0,0],"snowfall_sum_gfs_seamless":[0,0],"weather_code_ecmwf_ifs025":[61,3],"temperature_2m_max_ecmwf_ifs025":[3.0,2.0],"temperature_2m_min_ecmwf_ifs025":[0.0,-1.0],"rain_sum_ecmwf_ifs025":[5.0,0],"showers_sum_ecmwf_ifs025":[0,0],"snowfall_sum_ecmwf_ifs025":[0,0]},"hourly":{"time":[1797382800,1797386400,1797390000,1797393600,1797397200,1797400800,1797404400,1797408000,1797411600,1797415200,1797418800,1797422400,1797426000,1797429600,1797433200,1797436800,1797440400,1797444000,1797447600,1797451200,1797454800,1797458400,1797462000,1797465600],"weather_code_gem_seamless":[3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3],"rain_gem_seamless":[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0],"showers_gem_seamless":[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0],"snowfall_gem_seamless":[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0],"weather_code_gfs_seamless":[61,3,61,3,3,61,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3],"rain_gfs_seamless":[9.0,0.0,0.5,0.0,0.0,2.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0],"showers_gfs_seamless":[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],"snowfall_gfs_seamless":[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0]}}"""
    private val models = listOf(WeatherModel.canada, WeatherModel.us, WeatherModel.europe)

    private fun row(days: List<ModelDay>, model: WeatherModel, day: Int = 0) =
        days.first { it.model == model && it.date == midnight + day * 86_400 }

    @Test fun flurriesThatAlreadyFellLeaveTodayDry() {
        val days = ModelComparisonProvider.parse(json.toByteArray(), models, now = now)
        val gem = row(days, WeatherModel.canada)
        assertEquals(WeatherCondition.overcast, gem.condition)
        assertEquals(0.0, gem.rainMm)
        assertEquals(0.0, gem.snowCm)
        assertEquals(3.0, gem.high, "the high stays midnight to midnight")
    }

    @Test fun rainStillToComeCountsAndEarlierOrTomorrowsDoesNot() {
        val days = ModelComparisonProvider.parse(json.toByteArray(), models, now = now)
        val gfs = row(days, WeatherModel.us)
        assertEquals(0.5, gfs.rainMm!!, 0.001)
        assertEquals(WeatherCondition.rain, gfs.condition)
        assertEquals(4.0, row(days, WeatherModel.us, 1).rainMm, "tomorrow untouched")
    }

    @Test fun aModelWithoutHoursKeepsItsWholeDay() {
        val days = ModelComparisonProvider.parse(json.toByteArray(), models, now = now)
        assertEquals(5.0, row(days, WeatherModel.europe).rainMm)
    }

    @Test fun withoutNowTheWholeDayStays() {
        val days = ModelComparisonProvider.parse(json.toByteArray(), models)
        assertEquals(3.0, row(days, WeatherModel.us).rainMm)
        assertEquals(WeatherCondition.fromWmo(71), row(days, WeatherModel.canada).condition)
    }
}

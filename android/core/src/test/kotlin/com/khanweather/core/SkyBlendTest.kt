package com.khanweather.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** South Asia's hourly sky comes from the blend's cloud cover (ModelBlend.skyBlendRegions). */
class SkyBlendTest {
    private val lahore = Coordinate(31.55, 74.34)
    private val milton = Coordinate(43.51, -79.88)

    /** Every region asks for cloud cover (it tells calm, clear hours apart); only South Asia's sky uses it. */
    @Test fun everyRegionAsksForCloudCover() {
        assertEquals("sw_asia", BlendRegion.at(lahore).id)
        assertTrue(OpenMeteoProvider().blendURL(lahore).contains("cloud_cover"))
        assertTrue(OpenMeteoProvider().blendURL(milton).contains("cloud_cover"))
        assertFalse(BlendRegion.at(milton).id in ModelBlend.skyBlendRegions)
    }

    @Test fun skyClassEdges() {
        assertEquals(WeatherCondition.clear, ModelBlend.skyCondition(5.0))
        assertEquals(WeatherCondition.mainlyClear, ModelBlend.skyCondition(29.0))
        assertEquals(WeatherCondition.partlyCloudy, ModelBlend.skyCondition(30.0))
        assertEquals(WeatherCondition.mostlyCloudy, ModelBlend.skyCondition(75.0))
        assertEquals(WeatherCondition.overcast, ModelBlend.skyCondition(95.0))
    }

    private fun blendJson(t0: Long): ByteArray {
        val models = (BlendRegion.at(lahore).models + BlendRegion.at(milton).models).map { it.raw }.toSortedSet()
        val fields = models.flatMap { m -> listOf("\"temperature_2m_$m\": [12.0, 12.0]", "\"cloud_cover_$m\": [90.0, 10.0]") }
        return "{\"hourly\": {\"time\": [$t0, ${t0 + 3600}], ${fields.joinToString(", ")}}}".toByteArray()
    }

    @Test fun southAsiaHoursTakeTheBlendedSky() {
        val t0 = 1795000000L / 3600 * 3600
        val now = t0.toDouble()
        val temps = OpenMeteoProvider.parseBlend(blendJson(t0), BlendRegion.at(lahore), null, now, lahore)
        assertEquals(90.0, temps.hourly[t0]!!.cloudCover!!, 0.001)
        val hours = listOf(
            HourlyForecast(time = now, temperature = 12.0, condition = WeatherCondition.clear),
            HourlyForecast(time = now + 3600, temperature = 12.0, condition = WeatherCondition.rain),
        )
        val current = CurrentConditions(now, 12.0, 12.0, FeelsLikeKind.apparent, condition = WeatherCondition.clear, isDay = true)
        val f = Forecast(lahore, "Asia/Karachi", current, hours, emptyList(), "test", now).applying(temps)
        assertEquals(WeatherCondition.overcast, f.hourly[0].condition)
        assertTrue(f.hourly[1].condition.isPrecipitation)
    }

    @Test fun elsewhereKeepsBestMatchSky() {
        val t0 = 1795000000L / 3600 * 3600
        val temps = OpenMeteoProvider.parseBlend(blendJson(t0), BlendRegion.at(milton), null, t0.toDouble(), milton)
        assertNull(temps.hourly[t0]?.cloudCover)
    }
}

package com.khanweather.core

import kotlinx.serialization.json.Json
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class TravelWeatherTest {
    private val json = Json { ignoreUnknownKeys = true }

    @Test
    fun formattingHelpers() {
        assertEquals("32m", TravelFormatting.durationText(1906))
        assertEquals("4h 21m", TravelFormatting.durationText(15682))
        assertNull(TravelFormatting.delayText(90))
        assertEquals("+18m traffic", TravelFormatting.delayText(1100))
        assertTrue(TravelFormatting.hazardRank("severe") > TravelFormatting.hazardRank("caution"))
    }

    @Test
    fun decodesTravelReport() {
        val raw = """
        {
          "generated": 1700000000.0,
          "provider": "Google Routes",
          "summary": {
            "distance_km": 450.4,
            "duration_s": 15682,
            "static_duration_s": 15537,
            "traffic_delay_s": 145,
            "worst_hazard_level": "clear",
            "headline": "Clear roads along route",
            "incident_count": 0
          },
          "polyline": [[43.6532, -79.3832], [45.4215, -75.6972]],
          "waypoints": [
            {
              "index": 0,
              "name": "Toronto",
              "lat": 43.6532,
              "lon": -79.3832,
              "distance_km": 0.0,
              "eta_epoch": 1700000000.0,
              "weather": {"temperature_c": -0.4, "weather_code": 2},
              "hazard_level": "clear",
              "hazard_tags": []
            }
          ],
          "incidents": [],
          "depart_options": [
            {"offset_hours": 0, "depart_epoch": 1700000000.0, "duration_s": 15682, "hazard_level": "clear", "hazard_tags": []}
          ]
        }
        """.trimIndent()
        val report = json.decodeFromString<TravelWeatherReport>(raw)
        assertEquals("Google Routes", report.provider)
        assertEquals(450.4, report.summary.distance_km, 0.01)
        assertEquals("Toronto", report.waypoints.first().name)
    }
}

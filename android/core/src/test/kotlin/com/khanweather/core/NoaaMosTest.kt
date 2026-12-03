package com.khanweather.core

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

class NoaaMosTest {
    @Test fun stationTableMatchesSharedJson() {
        val json = File("../../Packages/WeatherCore/mos-stations.json").readText()
        val count = Regex("""\["\w+",""").findAll(json).count()
        assertEquals(count, NoaaMos.stations.size)
        assertEquals("KHIO", NoaaMos.stations.first { it.icao == "KHIO" }.icao)
    }

    @Test fun nearestAirportAndTaper() {
        val hillsboro = NoaaMos.nearest(Coordinate(45.523, -122.989))
        assertEquals("KHIO", hillsboro?.first)
        assertEquals(1.0, NoaaMos.taper(hillsboro!!.second))
        assertNotNull(NoaaMos.nearest(Coordinate(28.661, -81.365)))
        assertEquals(0.5, NoaaMos.taper(12.0), 0.001)
        assertEquals(0.0, NoaaMos.taper(16.0))
        assertNull(NoaaMos.nearest(Coordinate(43.52, -79.88)))   // Milton: no US airport near
    }

    @Test fun parseFillAndCombine() {
        val json = """{"schema": {}, "data": [
          {"model": "GFS", "ftime": "2026-11-29T12:00:00.000Z", "tmp": 50},
          {"model": "GFS", "ftime": "2026-11-29T15:00:00.000Z", "tmp": 59},
          {"model": "GFS", "ftime": "2026-11-29 18:00", "tmp": 32}
        ]}"""
        val gfs = NoaaMos.parse(json)
        val t12 = 1_795_953_600L
        assertEquals(10.0, gfs.getValue(t12), 0.001)
        assertEquals(0.0, gfs.getValue(t12 + 6 * 3600), 0.001)
        assertEquals(11.667, NoaaMos.fill(gfs, 3).getValue(t12 + 3600), 0.001)
        val hours = NoaaMos.combine(mapOf(t12 + 3600 to 20.0), gfs, t12.toDouble())
        assertEquals(20.0, hours.first { it.epoch == (t12 + 3600).toDouble() }.temp)
        assertEquals(7, hours.size)
    }
}

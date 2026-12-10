package com.khanweather.core

import kotlinx.coroutines.runBlocking
import kotlin.test.*

class NeighbourStationTest {
    val nyc = Coordinate(40.75, -73.95)
    val now = 1795000000.0

    class Fixed(val result: Observation?) : ObservationProvider {
        override suspend fun observation(near: Coordinate) = result
    }

    @Test fun worldAsksModelAtDistantStationOnly() = runBlocking {
        val far = Observation("Airport", now, 4.0, distanceKm = 25.0, stationCoordinate = Coordinate(40.9, -73.9))
        fun world(o: Observation) = WorldObservationProvider(Fixed(null), Fixed(null), Fixed(null), Fixed(null), Fixed(o),
            modelAtStation = { _, _ -> 2.5 })
        assertEquals(2.5, world(far).observation(nyc)?.modelAtStation)
        assertNull(world(far.copy(distanceKm = 6.0)).observation(nyc)?.modelAtStation)
    }

    @Test fun distantStationShiftsNowByPartOfModelError() {
        val o = Observation("Airport", now, 6.0, distanceKm = 25.0, dataProvider = "METAR", modelAtStation = 4.0)
        val share = Observation.neighbourShare(25.0)
        assertEquals(2 * share, o.neighbourShift!!, 1e-9)
        val hours = (0 until 14).map { HourlyForecast(now + it * 3600, 3.0, condition = WeatherCondition.overcast) }
        val f = Forecast(nyc, "America/New_York",
            CurrentConditions(now, 3.0, 1.0, FeelsLikeKind.apparent, condition = WeatherCondition.overcast, isDay = true),
            hours, emptyList(), "t", now).applying(o)
        assertEquals(3 + 2 * share, f.current.temperature, 1e-9)
        assertEquals(3 + 2 * share, f.hourly[0].temperature, 1e-9)
        assertEquals(3.0, f.hourly[13].temperature, 1e-9)
        assertNull(o.copy(distanceKm = 90.0).neighbourShift)
        assertEquals(2 * Observation.neighbourShare(60.0), o.copy(distanceKm = 60.0).neighbourShift!!, 1e-9)
        assertNull(o.copy(modelAtStation = -5.0).neighbourShift)
        assertNull(o.copy(dataProvider = "NETATMO").neighbourShift)
    }

    @Test fun regionsAndTieredMetarThunderstormAndIdw() {
        assertTrue(Region.inRelayOfficial(Coordinate(52.37, 4.90)))   // Amsterdam
        assertTrue(Region.inRelayOfficial(Coordinate(53.35, -6.26)))  // Dublin
        assertTrue(Region.inRelayOfficial(Coordinate(-33.87, 151.2))) // Sydney
        assertTrue(Region.inRelayOfficial(Coordinate(1.35, 103.82)))  // Singapore

        val t = 1794578460.0
        val nowT = t + 600
        val json = """[{"icaoId":"KFAR","name":"Far Regional, NY, US","lat":41.24,"lon":-73.95,"obsTime":1794578460,"temp":18.0,"wxString":"TSRA","cover":"OVC"}]"""
        assertNull(METARProvider.parse(json.toByteArray(), nyc, nowT))
        val fb = assertNotNull(METARProvider.parseSkyFallback(json.toByteArray(), nyc, nowT))
        assertEquals(WeatherCondition.thunderstorm, fb.condition)
        assertTrue(fb.distanceKm > 40.0)

        val pws = Observation("2 Netatmo stations", nowT, 19.0, distanceKm = 1.5, dataProvider = "NETATMO",
            condition = fb.condition, skyStationName = fb.stationName, skyDataProvider = "METAR", skyDistanceKm = fb.distanceKm)
        val f = Forecast(nyc, "America/New_York",
            CurrentConditions(nowT, 18.5, 18.5, FeelsLikeKind.apparent, condition = WeatherCondition.mostlyCloudy, isDay = true),
            emptyList(), emptyList(), "t", nowT).applying(pws)
        assertEquals(WeatherCondition.thunderstorm, f.current.condition)

        val multi = Observation("Airport A", now, 6.0, distanceKm = 15.0, dataProvider = "METAR",
            neighbourReadings = listOf(
                NeighbourReading("A", now, 6.0, 15.0, Coordinate(40.88, -73.95), 4.0),
                NeighbourReading("B", now, 5.0, 30.0, Coordinate(41.02, -73.95), 4.0),
            ))
        assertEquals(1.31, multi.neighbourShift!!, 0.01)
    }
}

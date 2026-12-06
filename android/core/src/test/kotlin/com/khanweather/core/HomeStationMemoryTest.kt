package com.khanweather.core

import kotlinx.coroutines.runBlocking
import kotlin.test.*

/** A slow or failed relay answer reuses the last home-station reading. Same as HomeStationMemoryTests.swift. */
class HomeStationMemoryTest {
    private val milton = Coordinate(43.5183, -79.8774)

    private val official = object : ObservationProvider {
        override suspend fun observation(near: Coordinate) = Observation("Campbellville", nowEpoch(), 3.6, distanceKm = 9.0)
    }

    private var fail = false
    private val loader = HttpLoader { _, _, _ ->
        if (fail) throw java.io.IOException("timed out")
        val t = nowEpoch() - 600
        """{"stations": [
            {"lat": 43.5142, "lon": -79.8845, "temperature": 4.5, "observed": $t},
            {"lat": 43.534, "lon": -79.8603, "temperature": 5.1, "observed": $t},
            {"lat": 43.5189, "lon": -79.8425, "temperature": 4.6, "observed": $t}]}""".toByteArray()
    }

    @BeforeTest fun reset() = HomeStationMemory.clear()

    @Test fun failedRelayReusesLastHomeReading() = runBlocking {
        val p = HyperlocalObservationProvider(official, NetatmoRelayProvider(loader = loader))
        val first = p.observation(milton)
        assertEquals("NETATMO", first?.dataProvider)
        assertEquals(4.6, first?.temperature)
        fail = true
        val second = p.observation(milton)
        assertEquals("NETATMO", second?.dataProvider, "not Campbellville")
        assertEquals(4.6, second?.temperature)
        assertEquals("Campbellville", second?.skyStationName)
    }

    @Test fun noMemoryFarAwayOrWhenStale() {
        val o = Observation("3 Netatmo stations", nowEpoch() - 50 * 60, 4.6, distanceKm = 1.0).apply { dataProvider = "NETATMO" }
        HomeStationMemory.remember(o, milton)
        assertNull(HomeStationMemory.recent(milton))
        HomeStationMemory.remember(o.copy(observedAt = nowEpoch() - 600), milton)
        assertNotNull(HomeStationMemory.recent(milton))
        assertNull(HomeStationMemory.recent(Coordinate(43.4675, -79.6877)))
    }
}

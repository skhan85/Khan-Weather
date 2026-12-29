package com.khanweather.core

import kotlin.test.*

/** Same cases as iOS RainCountdownTests. */
class RainCountdownTest {
    private val now: Epoch = 1_765_000_000.0

    @Test fun nothingWhenDry() {
        assertNull(RainCountdown.from(null, now = now))
    }

    @Test fun rainStartingSoonCountsDown() {
        val c = assertNotNull(RainCountdown.from(Nowcast(Nowcast.Kind.rain, Nowcast.Change.Starting(25)), now = now))
        assertEquals(RainCountdown.Phase.starting, c.phase)
        assertEquals(now + 25 * 60, c.at)
        assertEquals("Rain starting in", c.title)
        assertEquals("±5 min (high confidence)", c.subtitle)
        assertTrue(c.startsCountdown)
        assertEquals(now + 40 * 60, c.staleAfter)
    }

    @Test fun rainTooFarOffShowsNothing() {
        assertNull(RainCountdown.from(Nowcast(Nowcast.Kind.rain, Nowcast.Change.Starting(90)), now = now))
        assertNotNull(RainCountdown.from(Nowcast(Nowcast.Kind.rain, Nowcast.Change.Starting(RainCountdown.startWithin)), now = now))
    }

    @Test fun drizzleThenRain() {
        val c = assertNotNull(RainCountdown.from(Nowcast(Nowcast.Kind.rain, Nowcast.Change.Heavier(30)), now = now))
        assertEquals(RainCountdown.Phase.starting, c.phase)
        assertEquals("Drizzle now · ±5 min (high confidence)", c.subtitle)
    }

    @Test fun snowEndingDoesNotStartOne() {
        val c = assertNotNull(RainCountdown.from(Nowcast(Nowcast.Kind.snow, Nowcast.Change.Stopping(45)), now = now))
        assertEquals(RainCountdown.Phase.ending, c.phase)
        assertEquals("Snow ending in", c.title)
        assertEquals("Snow now · ±10 min (moderate confidence)", c.subtitle)
        assertFalse(c.startsCountdown)
    }

    @Test fun confidenceReflectsMotionQuality() {
        val high = assertNotNull(RainCountdown.from(Nowcast(Nowcast.Kind.rain, Nowcast.Change.Starting(20)), motionQuality = 0.6, now = now))
        assertEquals(ForecastConfidence.sure, high.confidence)
        assertEquals(5, high.uncertaintyMinutes)
        assertEquals("±5 min (high confidence)", high.subtitle)

        val low = assertNotNull(RainCountdown.from(Nowcast(Nowcast.Kind.rain, Nowcast.Change.Starting(55)), motionQuality = 0.1, now = now))
        assertEquals(ForecastConfidence.unsure, low.confidence)
        assertEquals(15, low.uncertaintyMinutes)
    }

    @Test fun rainOnAndOnHasNoTime() {
        val c = assertNotNull(RainCountdown.from(Nowcast(Nowcast.Kind.mixed, Nowcast.Change.Continuing), now = now))
        assertEquals(RainCountdown.Phase.ongoing, c.phase)
        assertNull(c.at)
        assertEquals("Rain and snow for at least the next 2 hours", c.title)
        assertEquals(now + 2 * 3600, c.staleAfter)
    }

    @Test fun rainCooldownFollowsTheFrequencySetting() {
        val n = Nowcast(Nowcast.Kind.rain, Nowcast.Change.Starting(30))
        // 90 minutes after the last one: too soon for Standard (3 h), fine for Frequent (1 h).
        assertNull(RainHeadsUp.shouldNotify(n, now - 5400, now))
        assertNotNull(RainHeadsUp.shouldNotify(n, now - 5400, now, quietPeriod = 3600.0))
    }
}

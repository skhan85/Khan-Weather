package com.khanweather.core

import kotlin.test.*

/** Same cases as iOS RainCountdownTests. */
class RainCountdownTest {
    private val now: Epoch = 1_765_000_000.0

    @Test fun nothingWhenDry() {
        assertNull(RainCountdown.from(null, now))
    }

    @Test fun rainStartingSoonCountsDown() {
        val c = assertNotNull(RainCountdown.from(Nowcast(Nowcast.Kind.rain, Nowcast.Change.Starting(25)), now))
        assertEquals(RainCountdown.Phase.starting, c.phase)
        assertEquals(now + 25 * 60, c.at)
        assertEquals("Rain starting in", c.title)
        assertNull(c.subtitle)
        assertTrue(c.startsCountdown)
        assertEquals(now + 40 * 60, c.staleAfter)
    }

    @Test fun rainTooFarOffShowsNothing() {
        assertNull(RainCountdown.from(Nowcast(Nowcast.Kind.rain, Nowcast.Change.Starting(90)), now))
        assertNotNull(RainCountdown.from(Nowcast(Nowcast.Kind.rain, Nowcast.Change.Starting(RainCountdown.startWithin)), now))
    }

    @Test fun drizzleThenRain() {
        val c = assertNotNull(RainCountdown.from(Nowcast(Nowcast.Kind.rain, Nowcast.Change.Heavier(30)), now))
        assertEquals(RainCountdown.Phase.starting, c.phase)
        assertEquals("Drizzle now", c.subtitle)
    }

    @Test fun snowEndingDoesNotStartOne() {
        val c = assertNotNull(RainCountdown.from(Nowcast(Nowcast.Kind.snow, Nowcast.Change.Stopping(45)), now))
        assertEquals(RainCountdown.Phase.ending, c.phase)
        assertEquals("Snow ending in", c.title)
        assertEquals("Snow now", c.subtitle)
        assertFalse(c.startsCountdown)
    }

    @Test fun rainOnAndOnHasNoTime() {
        val c = assertNotNull(RainCountdown.from(Nowcast(Nowcast.Kind.mixed, Nowcast.Change.Continuing), now))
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

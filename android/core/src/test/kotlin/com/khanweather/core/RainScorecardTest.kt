package com.khanweather.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

/** Port of the iOS RainScorecardTests. */
class RainScorecardTest {
    private val t0: Epoch = 1_797_164_280.0   // 13 Dec 2026, 7:18 am in Milton
    private val lat = 43.51
    private val lon = -79.88
    private val after = t0 + 3 * 3600

    private fun call(wet: Boolean, at: Epoch = t0) = RainScorecard.Call(at, lat, lon, wet)

    private fun sample(
        minutes: Double, gaugeMm: Double? = null, gauges: Int? = null, radarWet: Boolean? = null,
        reportWet: Boolean? = null, reportAt: Double? = null, far: Boolean = false,
    ) = RainScorecard.Sample(
        t0 + minutes * 60, if (far) lat + 0.2 else lat, lon, gaugeMm, gauges, radarWet,
        reportWet, reportAt?.let { t0 + it * 60 },
    )

    private fun card(c: RainScorecard.Call, vararg s: RainScorecard.Sample) = RainScorecard(mutableListOf(c), s.toMutableList())

    @Test fun notGradedUntilTwoHoursAreOver() {
        val c = card(call(false), sample(60.0, gaugeMm = 0.0, gauges = 5))
        assertNull(c.grade(call(false), t0 + 2 * 3600))
        assertNotNull(c.grade(call(false), after))
    }

    @Test fun dryCallRightWhenGaugesStayDry() {
        val c = card(call(false), sample(60.0, gaugeMm = 0.0, gauges = 5), sample(120.0, gaugeMm = 0.0, gauges = 5))
        assertEquals(RainScorecard.Verdict.right, c.grade(call(false), after)?.verdict)
    }

    @Test fun dryCallMissedRainWhenGaugesCatchRain() {
        val c = card(call(false), sample(90.0, gaugeMm = 0.6, gauges = 5))
        assertEquals(RainScorecard.Verdict.missedRain, c.grade(call(false), after)?.verdict)
    }

    @Test fun ownWetReportBeatsDryGauges() {
        val c = card(call(false), sample(30.0, reportWet = true, reportAt = 25.0), sample(90.0, gaugeMm = 0.0, gauges = 5))
        val g = c.grade(call(false), after)
        assertEquals(RainScorecard.Verdict.missedRain, g?.verdict)
        assertEquals("Your report said rain", g?.reason)
    }

    @Test fun wetCallFalseAlarmWhenOwnReportSaysDry() {
        val c = card(call(true), sample(40.0, reportWet = false, reportAt = 40.0))
        assertEquals(RainScorecard.Verdict.falseAlarm, c.grade(call(true), after)?.verdict)
    }

    @Test fun reportFromBeforeTheCallDoesNotCount() {
        val c = card(call(true), sample(10.0, reportWet = false, reportAt = -20.0))
        assertEquals(RainScorecard.Verdict.unclear, c.grade(call(true), after)?.verdict)
    }

    @Test fun oneDryGaugeIsNotEnough() {
        val c = card(call(false), sample(60.0, gaugeMm = 0.0, gauges = 1))
        assertEquals(RainScorecard.Verdict.unclear, c.grade(call(false), after)?.verdict)
    }

    @Test fun gaugeReadSoonAfterTheCallDoesNotCount() {
        // Its last hour is mostly before the call.
        val c = card(call(false), sample(20.0, gaugeMm = 1.0, gauges = 5))
        assertEquals(RainScorecard.Verdict.unclear, c.grade(call(false), after)?.verdict)
    }

    @Test fun samplesFarAwayDoNotCount() {
        val c = card(call(false), sample(90.0, gaugeMm = 2.0, gauges = 5, far = true))
        assertEquals(RainScorecard.Verdict.unclear, c.grade(call(false), after)?.verdict)
    }

    @Test fun radarOnlyRainIsCounted() {
        val c = card(call(false), sample(15.0, radarWet = true), sample(90.0, gaugeMm = 0.0, gauges = 5))
        val g = c.grade(call(false), after)
        assertEquals(RainScorecard.Verdict.right, g?.verdict)
        assertEquals(true, g?.radarOnly)
    }

    @Test fun summaryCounts() {
        val c = RainScorecard(
            mutableListOf(call(false), call(true, t0 + 3600)),
            mutableListOf(sample(70.0, radarWet = true, reportWet = false, reportAt = 70.0)),
        )
        val s = c.summary(t0 + 5 * 3600)
        assertEquals(1, s.right)
        assertEquals(1, s.falseAlarm)
        assertEquals(2, s.checked)
        assertEquals(2, s.radarOnly)
    }
}

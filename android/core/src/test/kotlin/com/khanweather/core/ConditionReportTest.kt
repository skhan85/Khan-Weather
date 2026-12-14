package com.khanweather.core

import kotlin.test.*

/** "What's it doing now?" reports (28 Nov 2026), same cases as ConditionReportTests.swift. */
class ConditionReportTest {
    private val milton = Coordinate(43.513, -79.882)
    private val now = nowEpoch()

    private fun forecast(c: WeatherCondition = WeatherCondition.overcast) = Forecast(milton, "America/Toronto",
        CurrentConditions(now, 5.0, 3.0, FeelsLikeKind.apparent, humidity = 92.0, condition = c, isDay = false),
        emptyList(), emptyList(), "t", now).apply {
        val start = kotlin.math.floor(now / 900) * 900
        minutely = (0 until 8).map { PrecipitationSlot(start + it * 900, 0.0) }
        observation = Observation("3 Netatmo stations", now, 5.0, distanceKm = 2.0)
    }

    private fun report(kind: ReportKind, agoMin: Double, at: Coordinate = milton, mine: Boolean = true) =
        ConditionReport(kind = kind, time = now - agoMin * 60, latitude = at.latitude, longitude = at.longitude, mine = mine)

    @Test fun ownReportSetsCardAndNextTwoHours() {
        val shown = forecast().applyingReports(listOf(report(ReportKind.drizzle, 5.0)), now)
        assertEquals(WeatherCondition.drizzle, shown.current.condition)
        assertEquals("Drizzle", shown.observation?.conditionText)
        assertEquals("your report, 5 min ago", shown.skySource)
        assertEquals(Nowcast.Kind.rain, shown.nowcast(now)?.kind)
        assertEquals(5.0, shown.current.temperature)
    }

    @Test fun dryReportClearsRain() {
        val f = forecast(WeatherCondition.rain)
        f.minutely = f.minutely.toMutableList().also { it[0] = PrecipitationSlot(it[0].time, 0.5, 0.5) }
        val shown = f.applyingReports(listOf(report(ReportKind.cloudy, 0.0)), now)
        assertEquals(WeatherCondition.overcast, shown.current.condition)
        assertEquals("Cloudy", shown.observation?.conditionText)
        assertFalse(shown.minutely[0].isWet)
        assertTrue(f.minutely[0].isWet, "the original is untouched")
    }

    @Test fun reportsExpireAndStayLocal() {
        assertEquals(WeatherCondition.overcast, forecast().applyingReports(listOf(report(ReportKind.rain, 50.0)), now).current.condition)
        val oakville = Coordinate(43.45, -79.68)
        assertEquals(WeatherCondition.overcast, forecast().applyingReports(listOf(report(ReportKind.rain, 0.0, oakville)), now).current.condition)
        val shown = forecast().applyingReports(listOf(report(ReportKind.snow, 20.0, Coordinate(43.54, -79.88), mine = false)), now)
        assertEquals(WeatherCondition.snow, shown.current.condition)
        assertTrue(shown.skySource!!.startsWith("someone's report"))
    }

    @Test fun newestReportWinsAndMergeDedupes() {
        val a = report(ReportKind.rain, 20.0)
        val b = report(ReportKind.partlyCloudy, 2.0, mine = false)
        assertEquals(WeatherCondition.partlyCloudy, forecast().applyingReports(listOf(a, b), now).current.condition)
        assertEquals(1, ConditionReport.merged(listOf(a), listOf(a.copy(mine = false))).size)
    }

    @Test fun everyKindHasMatchingWetness() {
        for (k in ReportKind.values()) assertEquals(k.isWet, k.slot.first + k.slot.second > 0, k.name)
    }
    // The relay's second look at a "that's wrong" report (14 Dec 2026), as in ConditionReportTests.swift.

    @Test fun shownConditionMapsToAReport() {
        assertEquals(ReportKind.cloudy, ReportKind.fromShown(WeatherCondition.overcast))
        assertEquals(ReportKind.cloudy, ReportKind.fromShown(WeatherCondition.mostlyCloudy))
        assertEquals(ReportKind.clear, ReportKind.fromShown(WeatherCondition.mainlyClear))
        assertEquals(ReportKind.rain, ReportKind.fromShown(WeatherCondition.rainShowers))
        assertEquals(ReportKind.freezingRain, ReportKind.fromShown(WeatherCondition.freezingDrizzle))
        assertEquals(ReportKind.thunderstorm, ReportKind.fromShown(WeatherCondition.thunderstormHail))
        assertNull(ReportKind.fromShown(WeatherCondition.unknown))
        assertTrue(report(ReportKind.drizzle, 0.0).copy(shown = ReportKind.cloudy).isMiss)
        assertFalse(report(ReportKind.cloudy, 0.0).copy(shown = ReportKind.cloudy).isMiss)
        assertFalse(report(ReportKind.cloudy, 0.0).isMiss)
    }

    @Test fun checkLineOnTheNowCard() {
        val r = report(ReportKind.rain, 1.0).copy(shown = ReportKind.cloudy,
            check = ReportCheck("rain", ReportCheck.Verdict.backsReport, backing = listOf("radar", "Burlington Pier")))
        assertEquals("Checked again: radar and Burlington Pier back your report. Logged as a miss so the rain forecast here learns from it.",
            forecast().applyingReports(listOf(r), now).nowcastEvidence?.reportCheck)
        assertNull(forecast().applyingReports(listOf(r.copy(mine = false)), now).nowcastEvidence?.reportCheck, "only your own")
    }

    @Test fun doubtedReportsShowOnlyOnThePhoneThatMadeThem() {
        val mine = report(ReportKind.thunderstorm, 0.0).copy(doubt = true)
        assertEquals(WeatherCondition.thunderstorm, forecast().applyingReports(listOf(mine), now).current.condition)
        val theirs = mine.copy(mine = false)
        assertEquals(WeatherCondition.overcast, forecast().applyingReports(listOf(theirs), now).current.condition)
    }

    @Test fun mergeKeepsTheRelaysFinishedLook() {
        val pending = report(ReportKind.rain, 0.0).copy(shown = ReportKind.cloudy,
            check = ReportCheck(verdict = ReportCheck.Verdict.pending))
        val relayCopy = pending.copy(mine = false, check = ReportCheck("rain", ReportCheck.Verdict.backsForecast,
            against = listOf("radar"), counts = false))
        val merged = ConditionReport.merged(listOf(pending), listOf(relayCopy))
        assertEquals(1, merged.size)
        assertTrue(merged[0].mine)
        assertEquals(ReportCheck.Verdict.backsForecast, merged[0].check?.verdict)
    }

    @Test fun relayListDecodesTheLook() {
        val text = """{"reports":[{"id":"r-1","kind":"rain","t":1795000000,"lat":43.513,"lon":-79.882,"counts":false,"doubt":true,"check":{"miss":"rain","verdict":"backs_forecast","backing":[],"against":["radar","nearby stations"]}},{"id":"r-2","kind":"drizzle","t":1795000000,"lat":43.5,"lon":-79.9}]}"""
        val list = kotlinx.serialization.json.Json { ignoreUnknownKeys = true }
            .decodeFromString(RelayReportList.serializer(), text).reports.mapNotNull { it.report() }
        assertEquals(2, list.size)
        assertEquals(true, list[0].doubt)
        assertEquals(ReportCheck("rain", ReportCheck.Verdict.backsForecast, against = listOf("radar", "nearby stations"), counts = false),
            list[0].check)
        assertNull(list[1].check, "older relays send no look")
        assertNull(list[1].doubt)
    }

    @Test fun storedReportsFromBeforeTheLookStillDecode() {
        val old = """[{"id":"a","kind":"rain","time":0,"latitude":43.5,"longitude":-79.9,"mine":true}]"""
        val list = kotlinx.serialization.json.Json { ignoreUnknownKeys = true }
            .decodeFromString(kotlinx.serialization.builtins.ListSerializer(ConditionReport.serializer()), old)
        assertNull(list[0].shown)
        assertNull(list[0].check)
    }
}

@kotlinx.serialization.Serializable
private data class RelayReportList(val reports: List<ReportWire>)

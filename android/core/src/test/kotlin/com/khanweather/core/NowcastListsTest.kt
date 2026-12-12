package com.khanweather.core

import kotlin.test.*

/**
 * The lists behind the Models and Stations boxes under Next 2 hours, and what a "rain starting"
 * heads-up needs before it's sent. Mirrors NowcastListsTests.swift.
 */
class NowcastListsTest {
    private val miltonSpot = Coordinate(43.513, -79.882)
    private val now = kotlin.math.floor(nowEpoch() / 900) * 900

    /** 11 Dec, 8:45 am in Milton: dry gauges, 4 of 10 models wet, rain reported 22 to 33 km away. */
    private fun milton(modelsWet: Int = 4, gauges: Int? = 5, wetKm: Double = 22.0): Forecast {
        val f = Forecast(miltonSpot, "America/Toronto",
            CurrentConditions(now, 3.0, 0.0, FeelsLikeKind.apparent, humidity = 91.0, condition = WeatherCondition.overcast, isDay = true),
            emptyList(), emptyList(), "t", now)
        f.minutely = (0 until 8).map { i ->
            val t = now + i * 900
            when (i) {
                0 -> PrecipitationSlot(t, 0.2, 0.19, 0.01)
                1 -> PrecipitationSlot(t, 0.1, 0.1)
                else -> PrecipitationSlot(t, 0.0)
            }
        }
        val hour = kotlin.math.floor(now / 3600) * 3600
        f.hourly = (0 until 3).map { i ->
            HourlyForecast(hour + i * 3600, 3.0, condition = WeatherCondition.overcast).apply { modelCount = 10; this.modelsWet = modelsWet }
        }
        f.hourly[0].modelPrecipitation = mapOf("gem_seamless" to 0.5, "gfs_seamless" to 0.1, "ecmwf_ifs025" to 0.0)
        f.hourly[1].modelPrecipitation = mapOf("gem_seamless" to 0.3, "gfs_seamless" to 0.3, "ecmwf_ifs025" to 0.0)
        val o = Observation("5 Netatmo stations", now, 3.0, distanceKm = 2.0)
        o.rainGauges = gauges
        o.rainLastHourMm = if (gauges == null) null else 0.0
        o.noteDrizzle("Burlington Pier", wetKm, WeatherCondition.rain, now, now)
        o.noteDrizzle("Hamilton Airport", 27.0, WeatherCondition.rain, now, now)
        o.noteDrizzle("Toronto Pearson", 33.0, WeatherCondition.rain, now, now)
        f.observation = o
        return f
    }

    @Test fun modelListShowsEachModelAndMarksTheOnesThatDiffer() {
        val f = milton()
        assertNull(f.nowcast(now), "the line above says dry")
        val list = assertNotNull(f.nowcastModelList(now) { "T" })
        assertEquals("2 of the 3 models below have rain or snow in the next 2 hours.", list.summary)
        assertEquals(listOf("gem_seamless", "gfs_seamless", "ecmwf_ifs025"), list.rows.map { it.id }, "wet first, wettest first")
        val gem = list.rows[0]
        assertEquals(WeatherModel.canada.displayName, gem.title)
        assertEquals("Rain now", gem.value)
        assertTrue(gem.detail?.endsWith("over the 2 hours") == true)
        assertFalse(gem.agrees)
        assertEquals(nowcastDiffersNote, gem.note)
        assertEquals("Rain from T", list.rows[1].value, "0.1 mm in the first hour isn't wet")
        val ecmwf = list.rows[2]
        assertEquals("Dry", ecmwf.value)
        assertTrue(ecmwf.detail?.startsWith("Global, 25 km grid. Trusted ") == true)
        assertTrue(ecmwf.agrees)
        assertNull(ecmwf.note)
        assertTrue(gem.detail?.startsWith("Local, 2.5 km grid") == true)
    }

    /**
     * 11 Dec, 5:50 pm in Milton: all dry. Each model says how local it is and how much the app
     * trusts it, the most trusted for rain come first, and the 15-minute forecast says it isn't
     * one of the 10 counted above it.
     */
    @Test fun dryModelListShowsLocalAndTrustAndCountsTheMinutelyApart() {
        val f = milton()
        val dry = BlendRegion.at(miltonSpot).models.associate { it.raw to 0.0 }
        f.hourly.forEach { it.modelPrecipitation = dry }
        f.minutely = (0 until 8).map { PrecipitationSlot(now + it * 900, 0.0) }
        f.nowcastEvidence = NowcastEvidence()
        val list = assertNotNull(f.nowcastModelList(now) { "T" })
        assertEquals("None of the 10 models below have rain or snow in the next 2 hours.", list.summary)
        assertEquals(11, list.rows.size)
        assertEquals("minutely", list.rows[0].id)
        assertEquals("NOAA's high-res RRFS. What the Models box shows. Not one of the 10 below.", list.rows[0].detail)
        assertEquals(
            setOf("gem_hrdps_continental", "ncep_nbm_conus", "ecmwf_ifs"),
            list.rows.subList(1, 4).map { it.id }.toSet(), "the three trusted most for rain come first",
        )
        assertEquals("ecmwf_aifs025_single", list.rows.last().id, "trusted least for rain")
        val hrdps = list.rows.first { it.id == "gem_hrdps_continental" }
        assertTrue(hrdps.detail?.startsWith("Local, 2.5 km grid. Trusted 14% for rain, ") == true, hrdps.detail)
        val locals = setOf("gem_hrdps_continental", "ncep_nbm_conus", "gfs_hrrr", "gem_seamless", "gfs_seamless")
        for (row in list.rows.drop(1)) {
            assertEquals(locals.contains(row.id), row.detail?.startsWith("Local") == true, row.id)
            assertTrue(row.detail?.contains("for temperature") == true, row.id)
        }
        val shares = nowcastModelTrust(dry.keys.toList(), BlendRegion.at(miltonSpot), miltonSpot)
        assertEquals(1.0, shares.values.sumOf { it.rain }, 1e-9)
        assertEquals(1.0, shares.values.mapNotNull { it.temperature }.sum(), 1e-9)
        assertTrue(list.footnote?.startsWith("These are all the models the app blends here, wet ones first") == true)
    }

    @Test fun trustText() {
        assertEquals("Trusted 14% for rain, 13% for temperature", NowcastModelTrust(0.1429, 0.126).text)
        assertEquals("Trusted 3% for rain, not for temperature", NowcastModelTrust(0.03, 0.0).text)
        assertEquals("Trusted under 1% for rain", NowcastModelTrust(0.004, null).text)
    }

    @Test fun stationListMarksFarRainNotCountedWhileGaugesAreDry() {
        val list = assertNotNull(milton().nowcastStationList(now) { "T" })
        assertEquals("All 5 rain gauges near you were dry in the last hour.", list.summary)
        assertEquals("Dry last hour", list.rows.first().value)
        assertTrue(list.rows.first().agrees)
        val reports = list.rows.filter { it.id.startsWith("report-") }
        assertEquals(listOf("Burlington Pier", "Hamilton Airport", "Toronto Pearson"), reports.map { it.title })
        for (r in reports) {
            assertFalse(r.counted)
            assertFalse(r.agrees)
            assertTrue(r.note?.startsWith("Not counted: over") == true)
            assertTrue(r.note?.endsWith("and the gauges here are dry") == true)
        }
    }

    @Test fun rainReportedCloseByCounts() {
        val list = assertNotNull(milton(wetKm = 8.0).nowcastStationList(now) { "T" })
        val reports = list.rows.filter { it.id.startsWith("report-") }
        assertEquals(3, reports.size)
        assertTrue(reports.all { it.counted })
    }

    @Test fun eachHomeGaugeGetsItsOwnRow() {
        val f = milton()
        f.observation?.rainGaugeReadings = listOf(
            GaugeReading("Home station in Milton", 3.1, 0.4, now),
            GaugeReading("Home station in Milton", 1.2, 0.0, now),
        )
        val list = assertNotNull(f.nowcastStationList(now) { "T" })
        assertEquals("1 of 2 rain gauges near you caught rain in the last hour.", list.summary)
        val gauges = list.rows.filter { it.id.startsWith("gauge-") }
        assertEquals("Dry last hour", gauges[0].value, "nearest first")
        assertTrue(gauges[1].value.endsWith("last hour"))
        assertTrue(gauges[1].wet)
    }

    @Test fun netatmoGaugesKeepEachReading() {
        val json = """{"stations":[
          {"lat":43.5142,"lon":-79.8845,"city":"Milton","observed":${now.toLong() - 120},"rain_60min":0.3,"temp_vetoed":true},
          {"lat":43.52,"lon":-79.84,"observed":${now.toLong() - 240},"rain_60min":0.0,"temp_vetoed":true}
        ]}"""
        val g = assertNotNull(NetatmoRelayProvider.parseGauges(json.toByteArray(), miltonSpot, now, 8.0, 3600.0))
        assertEquals(2, g.first)
        assertEquals(0.3, g.second)
        assertEquals(listOf("Home station in Milton", "Home station"), g.third.map { it.name })
        assertTrue(g.third[0].distanceKm < g.third[1].distanceKm)
    }

    // Rain-starting heads-ups

    private fun rainSoon(modelsWet: Int, radarSource: String?, echoIn: Double? = 30.0): Forecast {
        val f = milton(modelsWet)
        if (radarSource != null) f.nowcastEvidence = NowcastEvidence(radarSource = radarSource, radarFirstEcho = echoIn?.let { now + it * 60 })
        return f
    }

    private val starting = Nowcast(Nowcast.Kind.rain, Nowcast.Change.Starting(30))

    @Test fun radarMotionAgainstMostModelsIsNotEnough() {
        assertNull(rainSoon(2, "RainViewer").rainStartBacking(starting, now))
    }

    @Test fun nationalRadarIsEnoughByItself() {
        assertEquals("Radar shows it coming.", rainSoon(2, "ECCC Radar 1km").rainStartBacking(starting, now)?.text)
    }

    @Test fun modelsAndRadarTogether() {
        assertEquals("7 of 10 models agree, and radar shows it coming.", rainSoon(7, "RainViewer").rainStartBacking(starting, now)?.text)
    }

    @Test fun withoutRadarMostModelsAreEnough() {
        assertEquals("7 of 10 models agree.", rainSoon(7, null).rainStartBacking(starting, now)?.text)
        assertNull(rainSoon(3, null).rainStartBacking(starting, now))
    }

    @Test fun radarWithNoEchoNearTheStartIsNotEnough() {
        assertNull(rainSoon(7, "RainViewer", echoIn = null).rainStartBacking(starting, now))
    }

    @Test fun plannedHeadsUpForRainLaterInNextTwoHours() {
        assertNull(RainHeadsUp.plannedSoon(starting, now), "within the hour it's sent right away")
        val plan = assertNotNull(RainHeadsUp.plannedSoon(Nowcast(Nowcast.Kind.rain, Nowcast.Change.Starting(90)), now))
        assertEquals(now + 90 * 60, plan.second)
        assertEquals(now + 70 * 60, plan.first)
    }

    @Test fun hourlyHeadsUpsStartWhereNextTwoHoursEnds() {
        assertEquals(2 * 3600.0, milton().nowcastReach(now))
        val f = milton()
        f.minutely = emptyList()
        assertEquals(0.0, f.nowcastReach(now))
    }
}

package com.khanweather.core

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/**
 * Runs the cases in Packages/WeatherCore/parity-cases.json, which the iPhone tests
 * (ParityCasesTests.swift) run too, so both apps keep giving the same answers.
 */
class ParityCasesTest {
    private val cases: JsonObject by lazy {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null && !File(dir, "Packages/WeatherCore/parity-cases.json").exists()) dir = dir.parentFile
        val file = File(requireNotNull(dir) { "parity-cases.json not found above ${System.getProperty("user.dir")}" },
            "Packages/WeatherCore/parity-cases.json")
        Json.parseToJsonElement(file.readText()).jsonObject
    }

    private fun rows(name: String): List<JsonObject> = cases.getValue(name).jsonArray.map { it.jsonObject }
    private fun JsonObject.str(key: String): String? = this[key]?.takeIf { it !is JsonNull }?.jsonPrimitive?.contentOrNull
    private fun JsonObject.num(key: String): Double? = this[key]?.takeIf { it !is JsonNull }?.jsonPrimitive?.doubleOrNull

    @Test fun wmoCodes() {
        val list = rows("wmoCode")
        check(list.isNotEmpty())
        for (row in list) {
            val code = row["code"]?.takeIf { it !is JsonNull }?.jsonPrimitive?.intOrNull
            assertEquals(row.str("condition"), WeatherCondition.fromWmo(code).name, "WMO code $code")
        }
    }

    @Test fun environmentCanadaText() {
        for (row in rows("environmentCanadaText")) {
            val text = row.str("text")!!
            assertEquals(row.str("condition"), ECCC.condition(text)?.name, "\"$text\"")
        }
    }

    @Test fun feelsLike() {
        for (row in rows("feelsLike")) {
            val t = row.num("temperature")!!
            val wind = row.num("windKmh")
            val dew = row.num("dewPoint")
            val label = "t=$t wind=$wind dew=$dew"
            val result = FeelsLike.value(t, wind, dew)
            val expected = row.num("value")
            if (expected == null) {
                assertNull(result, label)
            } else {
                close(expected, result?.first, 0.001, label)
                assertEquals(row.str("kind"), result?.second?.name, label)
            }
        }
    }

    @Test fun dewPoint() {
        for (row in rows("dewPoint")) {
            val t = row.num("temperature")!!
            val rh = row.num("humidity")!!
            close(row.num("dewPoint")!!, FeelsLike.dewPoint(t, rh), 0.001, "t=$t rh=$rh")
        }
    }

    @Test fun detailScale() {
        val list = rows("detailScale")
        check(list.isNotEmpty())
        for (row in list) {
            val kind = DetailKind.valueOf(row.str("kind")!!)
            val v = row.num("value")!!
            val i = DetailScale.index(kind, v)
            assertEquals(row.str("band"), i?.let { DetailScale.bands(kind)[it].label }, "${kind.name} $v")
        }
    }

    @Test fun monthSummary() {
        val list = rows("monthSummary")
        check(list.isNotEmpty())
        for (row in list) {
            val trends = row.getValue("trends").jsonArray.map { it.jsonPrimitive.intOrNull!! }
            assertEquals(row.str("summary"), MonthCalendar.summary(trends), "$trends")
        }
    }

    @Test fun outdoorWellbeing() {
        val list = rows("outdoorWellbeing")
        check(list.isNotEmpty())
        for (row in list) {
            val aqhi = row.num("aqhi"); val aqi = row.num("usAQI"); val uv = row.num("uvPeak")
            assertEquals(row.str("headline"), OutdoorWellbeing.headline(aqhi, aqi, uv), "aqhi $aqhi aqi $aqi uv $uv")
        }
    }
    @Test fun reportCheckLine() {
        val list = rows("reportCheckLine")
        check(list.isNotEmpty())
        for (row in list) {
            val verdict = requireNotNull(ReportCheck.Verdict.fromWire(row.str("verdict")!!))
            val backing = row.getValue("backing").jsonArray.map { it.jsonPrimitive.content }
            val against = row.getValue("against").jsonArray.map { it.jsonPrimitive.content }
            val counts = row.getValue("counts").jsonPrimitive.content == "true"
            val wet = row.getValue("reportWet").jsonPrimitive.content == "true"
            val c = ReportCheck(row.str("miss"), verdict, backing, against, counts)
            assertEquals(row.str("line"), c.line(wet), "$verdict $backing $against")
        }
    }

    @Test fun winterHeadsUpWording() {
        val list = rows("winterHeadsUp")
        check(list.isNotEmpty())
        for (row in list) {
            if (row.str("kind") == "refreeze") {
                assertEquals(row.str("title"), WinterHeadsUp.refreezeTitle)
                assertEquals(row.str("body"), WinterHeadsUp.refreezeBody(row.str("start")!!, row.str("end")!!,
                    row.str("coldest")!!, row.str("startsNow") == "true"))
            } else if (row.str("kind") == "ice") {
                val ice = WinterHeadsUp.Ice(0.0, 0.0, row.str("drizzleOnly") == "true", 0.0, row.num("chance") ?: 0.0, null)
                assertEquals(row.str("title"), WinterHeadsUp.iceTitle(ice))
                assertEquals(row.str("body"), WinterHeadsUp.iceBody(row.str("start")!!, row.str("end")!!,
                    row.str("coldest")!!, row.str("startsNow") == "true"))
            } else {
                val snow = WinterHeadsUp.SnowTonight(row.num("cm") ?: 0.0, 0.0, 0.0, "", null)
                val unit = PrecipitationUnit.valueOf(row.str("unit")!!)
                assertEquals(row.str("title"), WinterHeadsUp.snowTitle(snow, unit))
                assertEquals(row.str("body"), WinterHeadsUp.snowBody(row.str("start")!!, row.str("end")!!))
            }
        }
    }

    @Test fun activityScore() {
        val list = rows("activityScore")
        check(list.isNotEmpty())
        for (row in list) {
            val kind = ActivityKind.valueOf(row.str("kind")!!)
            val cond = WeatherCondition.valueOf(row.str("condition")!!)
            val hour = HourlyForecast(
                time = 1_795_000_000.0,
                temperature = row.num("temperature")!!,
                precipitationProbability = row.num("pop"),
                condition = cond,
                windGusts = row.num("windGusts"),
            )
            val (score, reason) = ActivityWindows.scoreHour(hour, kind)
            assertEquals(row.num("score")!!.toInt(), score, "${row.str("kind")} ${row.str("condition")}")
            assertEquals(row.str("rating"), ActivityWindows.rating(score).name)
            assertEquals(row.str("reason"), reason)
        }
    }

    @Test fun forecastAttribution() {
        val list = rows("forecastAttribution")
        check(list.isNotEmpty())
        for (row in list) {
            val obs = row.str("stationName")?.let { name ->
                Observation(
                    stationName = name,
                    observedAt = 1_795_000_000.0,
                    temperature = 18.0,
                    distanceKm = row.num("distanceKm"),
                    dataProvider = row.str("dataProvider"),
                )
            }
            val modelHighs = row.getValue("modelHighs").jsonArray.map { it.jsonPrimitive.doubleOrNull!! }
            val expected = row.getValue("bullets").jsonArray.map { it.jsonPrimitive.content }
            val unit = if (row.str("unit") == "fahrenheit") TemperatureUnit.fahrenheit else TemperatureUnit.celsius
            val precipUnit = if (row.str("precipUnit") == "inches") PrecipitationUnit.inches else PrecipitationUnit.metric
            val modelPrecips = row["modelPrecipsMm"]?.jsonArray?.map { it.jsonPrimitive.doubleOrNull!! } ?: emptyList()
            val actual = ForecastAttribution.bullets(
                learned = null,
                observation = obs,
                appHigh = row.num("appHigh"),
                modelHighs = modelHighs,
                temperatureUnit = unit,
                appPrecipMm = row.num("appPrecipMm"),
                modelPrecipsMm = modelPrecips,
                precipitationUnit = precipUnit,
                elevationAdjustmentC = row.num("elevationAdjustmentC"),
                elevationMeters = row.num("elevationMeters"),
            )
            assertEquals(expected, actual)
        }
    }

    @Test fun morningBriefingDiff() {
        val list = rows("morningBriefingDiff")
        check(list.isNotEmpty())
        val tz = "America/Toronto"
        val now = 1_778_407_200.0 // 2026-05-10 06:00 EDT
        val yesterday = now - 86400.0
        for (row in list) {
            val d0 = DailyForecast(date = yesterday, high = row.num("yesterdayHigh")!!, low = 8.0, condition = WeatherCondition.clear, precipitationProbability = 10.0)
            val d1 = DailyForecast(date = now, high = row.num("todayHigh")!!, low = row.num("todayLow")!!, condition = WeatherCondition.clear, precipitationProbability = row.num("pop"))
            val cur = CurrentConditions(time = now, temperature = 12.0, feelsLike = 12.0, feelsLikeKind = FeelsLikeKind.apparent, condition = WeatherCondition.clear, isDay = true)
            val fc = Forecast(
                location = Coordinate(43.65, -79.38),
                timeZoneIdentifier = tz,
                current = cur,
                hourly = emptyList(),
                daily = listOf(d0, d1),
                source = "test",
                fetchedAt = now,
            )
            val msg = requireNotNull(MorningBriefing.next(fc, now = now))
            val prefix = row.str("expectedPrefix")!!
            assertEquals(true, msg.body.startsWith(prefix), "Got: ${msg.body}")
        }
    }

    @Test fun commuteCompare() {
        val list = rows("commuteCompare")
        check(list.isNotEmpty())
        val now = 1_778_407_200.0
        val coord = Coordinate(43.65, -79.38)
        for (row in list) {
            val pTemp = row.num("primaryTemp")!!
            val cTemp = row.num("compareTemp")!!
            val pPop = row.num("primaryPop")!!
            val cPop = row.num("comparePop")!!
            val pCur = CurrentConditions(time = now, temperature = pTemp, feelsLike = pTemp,
                feelsLikeKind = FeelsLikeKind.apparent, condition = WeatherCondition.clear, isDay = true)
            val cCur = CurrentConditions(time = now, temperature = cTemp, feelsLike = cTemp,
                feelsLikeKind = FeelsLikeKind.apparent, condition = WeatherCondition.overcast, isDay = true)
            val pHr = HourlyForecast(time = now + 3600.0, temperature = pTemp, feelsLike = pTemp,
                precipitationProbability = pPop, condition = WeatherCondition.clear, isDay = true)
            val cHr = HourlyForecast(time = now + 3600.0, temperature = cTemp, feelsLike = cTemp,
                precipitationProbability = cPop, condition = WeatherCondition.overcast, isDay = true)
            val pFc = Forecast(location = coord, timeZoneIdentifier = "America/Toronto", current = pCur,
                hourly = listOf(pHr), daily = emptyList(), source = "test", fetchedAt = now)
            val cFc = Forecast(location = coord, timeZoneIdentifier = "America/Toronto", current = cCur,
                hourly = listOf(cHr), daily = emptyList(), source = "test", fetchedAt = now)
            val unit = if (row.str("unit") == "fahrenheit") TemperatureUnit.fahrenheit else TemperatureUnit.celsius
            val summary = CommuteCompare.summarize(row.str("primaryName")!!, pFc, row.str("compareName")!!, cFc, now, unit)
            assertEquals(row.str("expectedHeadline"), summary.headline)
        }
    }

    @Test fun thresholdAlerts() {
        val list = rows("thresholdAlerts")
        check(list.isNotEmpty())
        val now = 1_778_407_200.0
        val coord = Coordinate(43.65, -79.38)
        for (row in list) {
            val cur = CurrentConditions(time = now, temperature = 22.0, feelsLike = 24.0,
                feelsLikeKind = FeelsLikeKind.apparent, condition = WeatherCondition.clear, isDay = true)
            val hr = HourlyForecast(time = now + 3600.0, temperature = 22.0, feelsLike = 24.0,
                condition = WeatherCondition.clear, isDay = true, dewPoint = row.num("dewPoint"),
                windGusts = row.num("gust"))
            val fc = Forecast(location = coord, timeZoneIdentifier = "America/Toronto", current = cur,
                hourly = listOf(hr), daily = emptyList(), source = "test", fetchedAt = now)
            val aq = AirQuality(time = now, aqhi = row.num("aqhi"))
            val rules = ThresholdAlerts.Rules(gustKmh = row.num("minGust"), dewPointC = row.num("minDewPoint"), aqhi = row.num("minAqhi"))
            val hits = ThresholdAlerts.evaluate(fc, aq, rules, now) { "7 am" }
            val expected = (row["expectedKinds"] as? kotlinx.serialization.json.JsonArray)?.map {
                (it as kotlinx.serialization.json.JsonPrimitive).content
            } ?: emptyList()
            assertEquals(expected, hits.map { it.kind })
        }
    }

    @Test fun likelySpread() {
        val list = rows("likelySpread")
        check(list.isNotEmpty())
        for (row in list) {
            val values = row.getValue("values").jsonArray.map { it.jsonPrimitive.doubleOrNull!! }
            val s = ModelBlend.likelySpread(values)
            assertEquals(row.num("down") ?: -1.0, s?.first ?: -1.0, 0.001, "$values")
            assertEquals(row.num("up") ?: -1.0, s?.second ?: -1.0, 0.001, "$values")
        }
    }

    @Test fun likelySnow() {
        val list = rows("likelySnow")
        check(list.isNotEmpty())
        for (row in list) {
            val totals = row.getValue("totals").jsonArray.map { it.jsonPrimitive.doubleOrNull!! }
            val snow = row.num("snowCm")!!
            val r = ModelBlend.likelySnow(snow, row.num("precipitationMm")!!, totals)
            assertEquals(row.num("lo") ?: -1.0, r?.first ?: -1.0, 0.001, "$totals")
            assertEquals(row.num("hi") ?: -1.0, r?.second ?: -1.0, 0.001, "$totals")
            assertEquals(row.str("metric"), WeatherFormat.precipitationTotals(null, snow, r, PrecipitationUnit.metric))
            assertEquals(row.str("inches"), WeatherFormat.precipitationTotals(null, snow, r, PrecipitationUnit.inches))
        }
    }

    @Test fun howWeDid() {
        val list = rows("howWeDid")
        check(list.isNotEmpty())
        for (row in list) {
            val c = AccuracyLog.AppCheck(row.str("day")!!, row.num("saidHigh")!!, row.num("saidLow")!!,
                row.num("wasHigh")!!, row.num("wasLow")!!, "X")
            assertEquals(row.str("line"), AccuracyLog.checkLine(c, row.str("today")!!, TemperatureUnit.valueOf(row.str("unit")!!)))
        }
    }
}

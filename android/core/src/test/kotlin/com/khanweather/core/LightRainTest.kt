package com.khanweather.core

import kotlin.test.*

/** More ways to tell it's drizzling or raining lightly when the radar shows nothing (27 Nov 2026, Milton). */
class LightRainTest {
    private val milton = Coordinate(43.513, -79.882)
    private val now = nowEpoch()

    private fun forecast(t: Double, rh: Double?) = Forecast(milton, "America/Toronto",
        CurrentConditions(now, t, t, FeelsLikeKind.apparent, humidity = rh, condition = WeatherCondition.overcast, isDay = false),
        emptyList(), emptyList(), "t", now).apply {
        val start = kotlin.math.floor(now / 900) * 900
        minutely = (0 until 8).map { PrecipitationSlot(start + it * 900, 0.0) }
    }

    private fun Forecast.modelsWet(wet: Int, count: Int = 10) {
        hourly = listOf(HourlyForecast(now - 900, current.temperature, condition = WeatherCondition.overcast).apply { modelCount = count; modelsWet = wet })
    }

    /** 11 Dec, 9:05 am in Milton: Burlington Pier (24 km) +2 reported rain, 4 of 10 models wet, gauges dry; it wasn't raining. */
    @Test fun farStationRainNeedsMostModels() {
        val o = Observation("3 home weather stations", now, 3.0, distanceKm = 3.0)
        o.noteDrizzle("Burlington Pier", 24.0, WeatherCondition.rain, now, now)
        o.noteDrizzle("Hamilton RBG", 25.0, WeatherCondition.rain, now, now)
        o.noteDrizzle("Hamilton Airport", 30.0, WeatherCondition.rain, now, now)
        val f = forecast(3.0, 90.0).apply { observation = o; modelsWet(4) }
        val shown = f.agreeingNowWithNowcast(now)
        assertEquals(WeatherCondition.overcast, shown.current.condition)
        assertNull(shown.nowcast(now))
        f.modelsWet(6)
        assertEquals(WeatherCondition.drizzle, f.agreeingNowWithNowcast(now).current.condition)
    }

    @Test fun twoNearbyRainReportsUnderADryRadarMeanDrizzle() {
        val o = Observation("3 Netatmo stations", now, 5.0, distanceKm = 2.0)
        o.noteDrizzle("Hamilton Airport", 26.0, WeatherCondition.rain, now, now)
        val f = forecast(5.0, 92.0).apply { observation = o; modelsWet(6) }
        assertEquals(WeatherCondition.drizzle, f.agreeingNowWithNowcast(now).current.condition)
        o.noteDrizzle("Toronto Pearson", 30.0, WeatherCondition.rain, now, now)
        o.noteDrizzle("Toronto Pearson", 30.0, WeatherCondition.rain, now, now)
        assertEquals(2, o.nearbyWetStations?.size)
        val shown = f.agreeingNowWithNowcast(now)
        assertEquals(WeatherCondition.drizzle, shown.current.condition)
        assertEquals(Nowcast.Kind.rain, shown.nowcast(now)?.kind)
        val drier = forecast(5.0, 84.0).apply { observation = o; modelsWet(6) }
        assertEquals(WeatherCondition.overcast, drier.agreeingNowWithNowcast(now).current.condition)
        val snow = Observation("x", now, 0.0, distanceKm = 2.0)
        snow.noteDrizzle("A", 20.0, WeatherCondition.snow, now, now)
        snow.noteDrizzle("B", 20.0, WeatherCondition.rain, now - 7200, now)
        assertNull(snow.nearbyWetStations)
    }

    @Test fun mostModelsWetNowInDampAirMeansDrizzle() {
        fun f(t: Double, rh: Double, wet: Int) = forecast(t, rh).apply {
            hourly = listOf(HourlyForecast(now - 900, t, condition = WeatherCondition.overcast).apply { modelCount = 6; modelsWet = wet })
        }
        assertEquals(WeatherCondition.drizzle, f(6.0, 93.0, 4).agreeingNowWithNowcast(now).current.condition)
        assertEquals(WeatherCondition.overcast, f(6.0, 93.0, 2).agreeingNowWithNowcast(now).current.condition)
        assertEquals(WeatherCondition.overcast, f(6.0, 85.0, 4).agreeingNowWithNowcast(now).current.condition)
        assertEquals(WeatherCondition.overcast, f(0.5, 93.0, 4).agreeingNowWithNowcast(now).current.condition)
    }

    @Test fun lightEchoCountsInSaturatedAir() {
        val light = RadarNow(0.3, 0.0, now)
        assertEquals(WeatherCondition.drizzle, forecast(6.0, 95.0).applyingRadar(light).current.condition)
        val dry = forecast(6.0, 80.0).applyingRadar(light)
        assertEquals(WeatherCondition.overcast, dry.current.condition)
        assertNull(dry.radar)
    }

    @Test fun metarNotesRainAtOtherAirports() {
        val json = """
        [{"icaoId":"KLGA","name":"New York/La Guardia Arpt, NY, US","lat":40.7794,"lon":-73.8803,"obsTime":1794578460,
          "temp":8.9,"dewp":8.1,"wdir":300,"wspd":12,"visib":"10+","wxString":"BR","cover":"OVC"},
         {"icaoId":"KJFK","name":"New York/JF Kennedy Intl, NY, US","lat":40.6392,"lon":-73.7639,"obsTime":1794578460,
          "temp":9.4,"dewp":8.2,"wdir":"VRB","wspd":3,"visib":6,"wxString":"-RA","cover":"OVC"},
         {"icaoId":"KEWR","name":"Newark Liberty Intl, NJ, US","lat":40.6925,"lon":-74.1687,"obsTime":1794578460,
          "temp":9.0,"dewp":8.0,"wdir":200,"wspd":5,"visib":5,"wxString":"-DZ BR","cover":"OVC"}]
        """.toByteArray()
        val o = assertNotNull(METARProvider.parse(json, Coordinate(40.75, -73.9), 1794578460.0 + 600))
        assertEquals("New York/La Guardia Arpt", o.stationName)
        assertEquals(2, o.nearbyWetStations?.size)
        assertNotNull(o.nearbyDrizzleStation)
    }

    /** 27 Nov, 7:48 pm in Mississauga: Pearson (9 km) said light rain, 92% here, radar dry, drizzling. */
    @Test fun nearbyStationRainInSaturatedAirSurvivesADryRadar() {
        fun f(rh: Double, km: Double) = forecast(4.0, rh).apply {
            current.condition = WeatherCondition.rain
            observation = Observation("3 Netatmo stations", now, 4.0, condition = WeatherCondition.rain,
                conditionText = "Light Rain", distanceKm = 3.0).apply {
                skyStationName = "Toronto Pearson Int'l Airport"; skyDistanceKm = km
            }
        }
        val dryRadar = RadarNow(0.0, 0.0, now)
        val shown = f(92.0, 9.0).applyingRadar(dryRadar).agreeingNowWithNowcast(now)
        assertEquals(WeatherCondition.drizzle, shown.current.condition)
        assertTrue(shown.skySource?.contains("Toronto Pearson") == true)
        assertEquals(Nowcast.Kind.rain, shown.nowcast(now)?.kind)
        assertEquals(WeatherCondition.overcast, f(86.0, 9.0).applyingRadar(dryRadar).current.condition)
        assertEquals(WeatherCondition.overcast, f(92.0, 30.0).applyingRadar(dryRadar).current.condition)
    }

    @Test fun miltonStyleLightRainAt86HumidityCounts() {
        val moderateLight = RadarNow(0.7, 0.0, now)
        assertEquals(WeatherCondition.rain, forecast(7.0, 86.0).applyingRadar(moderateLight).current.condition)

        val o = Observation("3 Netatmo stations", now, 7.0, distanceKm = 3.0)
        o.noteDrizzle("Hamilton Airport", 34.0, WeatherCondition.rain, now, now)
        o.noteDrizzle("Waterloo Airport", 37.0, WeatherCondition.rain, now, now)
        val f = forecast(7.0, 86.0).apply { observation = o; modelsWet(6) }
        assertEquals(WeatherCondition.drizzle, f.agreeingNowWithNowcast(now).current.condition)
        assertEquals(WeatherCondition.drizzle, f.applyingRadar(RadarNow(0.3, 0.0, now)).current.condition)
    }

    /** 11 Dec, 7:03 am in Milton: radar motion alone said rain in 10 min, models and gauges dry; it wasn't drizzling. */
    @Test fun radarMotionAloneDoesNotMakeDrizzle() {
        fun f(ev: NowcastEvidence?) = forecast(3.0, 90.0).apply {
            minutely = minutely.mapIndexed { i, s -> if (i == 1) PrecipitationSlot(s.time, 0.1, rain = 0.1, snowfall = 0.0) else s }
            nowcastEvidence = ev
        }
        val motion = NowcastEvidence(radarSource = "RainViewer radar motion", radarFirstEcho = now + 600)
        val shown = f(motion).agreeingNowWithNowcast(now)
        assertEquals(WeatherCondition.overcast, shown.current.condition)
        assertEquals(Nowcast.Kind.rain, shown.nowcast(now)?.kind)
        assertEquals(WeatherCondition.overcast, f(motion.copy(radarSource = "Xweather Minutely")).agreeingNowWithNowcast(now).current.condition)
        assertEquals(WeatherCondition.drizzle, f(motion.copy(radarSource = "ECCC Radar 1km")).agreeingNowWithNowcast(now).current.condition)
        val start = kotlin.math.floor(now / 900) * 900
        assertEquals(WeatherCondition.drizzle, f(motion.copy(modelFirstWet = start + 900, modelKind = Nowcast.Kind.rain)).agreeingNowWithNowcast(now).current.condition)
        assertEquals(WeatherCondition.drizzle, f(null).agreeingNowWithNowcast(now).current.condition)
    }
    /** 1 Jan 2027, 3:11 pm in Milton: Campbellville (8 km) rain, 7 of 10 models wet, rain due in 5 min, 87%: card said "Overcast". */
    @Test fun closeStationRainWithRainDueCountsAt87Humidity() {
        val o = Observation("3 home weather stations", now, 4.0, distanceKm = 4.0)
        o.noteDrizzle("Campbellville", 8.0, WeatherCondition.rain, now, now)
        val f = forecast(4.0, 87.0).apply { observation = o; modelsWet(7) }
        assertEquals(WeatherCondition.overcast, f.agreeingNowWithNowcast(now).current.condition)
        f.minutely = f.minutely.mapIndexed { i, s -> if (i == 1) PrecipitationSlot(s.time, 0.15, 0.15, 0.0) else s }
        val shown = f.agreeingNowWithNowcast(now)
        assertEquals(WeatherCondition.drizzle, shown.current.condition)
        assertEquals(Nowcast.Kind.rain, shown.nowcast(now)?.kind)
        assertFalse(shown.nowcast(now)?.change is Nowcast.Change.Starting)

        val fo = Observation("3 home weather stations", now, 4.0, distanceKm = 4.0)
        fo.noteDrizzle("Burlington Pier", 24.0, WeatherCondition.rain, now, now)
        val far = forecast(4.0, 87.0).apply { observation = fo; modelsWet(7); minutely = f.minutely }
        assertEquals(WeatherCondition.overcast, far.agreeingNowWithNowcast(now).current.condition)
    }
    /** 1 Jan 2027, 3:11 pm in Milton: no radar reading, models' rain from 3:16, stayed dry. No countdown. */
    @Test fun modelOnlyStartGivesNoCountdown() {
        val f = forecast(4.0, 87.0)
        f.minutely = f.minutely.mapIndexed { i, s -> if (i == 1) PrecipitationSlot(s.time, 0.15, 0.15, 0.0) else s }
        f.nowcastEvidence = NowcastEvidence(modelFirstWet = f.minutely[1].time, modelKind = Nowcast.Kind.rain)
        val n = f.nowcast(now)
        assertEquals("Rain possible within the hour", n?.text)
        assertEquals("Rain possible", n?.shortText)
        assertNull(n?.minutesUntilChange)
        assertNull(RainCountdown.from(n, now = now))

        val later = forecast(4.0, 87.0)
        later.minutely = later.minutely.mapIndexed { i, s -> if (i == 6) PrecipitationSlot(s.time, 0.15, 0.15, 0.0) else s }
        later.nowcastEvidence = NowcastEvidence()
        assertEquals("Rain possible in the next 2 hours", later.nowcast(now)?.text)
        assertNull(RainHeadsUp.plannedSoon(later.nowcast(now), now))

        f.nowcastEvidence = f.nowcastEvidence!!.copy(radarSource = "ECCC Radar 1km", radarFirstEcho = f.minutely[1].time)
        assertTrue(f.nowcast(now)!!.text.startsWith("Rain starting in about"))
        assertNotNull(f.nowcast(now)?.minutesUntilChange)
    }
    /** 1 Jan 2027, 5:52 pm in Milton: card "Rain" at 1°, models' slots all snow: "Snow stopping in 1 hr 55 min". */
    @Test fun nextTwoHoursTakesTheCardsRainOrSnow() {
        val f = forecast(1.0, 93.0).apply { current.condition = WeatherCondition.rain; modelsWet(10) }
        f.minutely = f.minutely.map { PrecipitationSlot(it.time, 0.1, 0.0, 0.14) }
        assertEquals(PrecipitationKind.rain, f.nowcastSlots(now).first()?.kind)
        assertEquals(Nowcast.Kind.rain, f.nowcast(now)?.kind)
        f.current.condition = WeatherCondition.snow
        assertEquals(Nowcast.Kind.snow, f.nowcast(now)?.kind)

        // A real changeover stays: the blend has rain this hour and snow the next.
        f.current.condition = WeatherCondition.rain
        f.hourly = listOf(
            HourlyForecast(now - 900, 1.0, condition = WeatherCondition.rain).apply { rain = 0.5 },
            HourlyForecast(now + 2700, -1.0, condition = WeatherCondition.snow).apply { snowfall = 0.7 },
        )
        val slots = f.nowcastSlots(now)
        assertEquals(PrecipitationKind.rain, slots.first().kind)
        assertEquals(PrecipitationKind.snow, slots.last().kind)
    }
}

package com.khanweather.core

import kotlin.test.*

/**
 * 7 Dec, 4:05 pm in Milton: flurrying at 3.8° in dry air (home stations 64-79%), Pearson reporting snow
 * showers at 3°, light snow echoes coming and going, and the Now card said "Cloudy".
 */
class FlurriesTest {
    private val milton = Coordinate(43.513, -79.882)
    private val now = nowEpoch()

    private fun forecast(rh: Double? = 70.0, snowAt: String? = "Toronto Pearson Int'l Airport", t: Double = 3.8) =
        Forecast(milton, "America/Toronto",
            CurrentConditions(now, t, t - 3, FeelsLikeKind.windChill, humidity = rh, condition = WeatherCondition.mostlyCloudy, isDay = true),
            emptyList(), emptyList(), "t", now).apply {
            val o = Observation("4 home stations in Milton", now, t, distanceKm = 1.0)
            if (snowAt != null) o.noteDrizzle(snowAt, 30.0, WeatherCondition.snow, now - 3900, now)
            observation = o
            val start = kotlin.math.floor(now / 900) * 900
            minutely = (0 until 8).map { PrecipitationSlot(start + it * 900, 0.0) }
        }

    @Test fun dryColdAirMakesEchoesSnow() {
        val echo = RadarNow(0.9, 0.7, now)
        assertEquals(WeatherCondition.snow, echo.typed(3.8, PrecipitationKind.rain, 78.0, snowNearby = true).condition)
        assertEquals(WeatherCondition.snow, echo.typed(3.8, PrecipitationKind.snow, 78.0).condition)
        assertEquals(WeatherCondition.rain, echo.typed(3.8, null, 78.0).condition)
        assertEquals(WeatherCondition.rain, echo.typed(3.8, PrecipitationKind.snow, 95.0, snowNearby = true).condition)
        assertEquals(WeatherCondition.snow, echo.typed(2.0, null, 70.0).condition)
        assertEquals(WeatherCondition.rain, echo.typed(2.0, null, 95.0).condition)
        assertEquals(0.7, RadarNow.wetBulb(3.8, 64.0), 0.15)
    }

    @Test fun lightSnowEchoInDryAirShowsFlurries() {
        val shown = forecast().applyingRadar(RadarNow(0.05, 0.1, now))
        assertEquals(WeatherCondition.snow, shown.current.condition)
        assertEquals("Flurries", shown.observation?.conditionText)
        assertEquals(Nowcast.Kind.snow, shown.nowcast(now)?.kind)
        assertFalse(shown.nowcast(now)?.change is Nowcast.Change.Starting)
        val heavier = forecast().applyingRadar(RadarNow(0.9, 0.7, now))
        assertEquals("Moderate snow", heavier.observation?.conditionText)
        assertEquals(WeatherCondition.mostlyCloudy,
            forecast(rh = 78.0, snowAt = null).applyingRadar(RadarNow(0.3, 0.2, now)).current.condition)
    }

    @Test fun flurriesUnderACleanRadarWithShowersAbout() {
        val f = forecast().apply { minutely = minutely.mapIndexed { i, s -> if (i == 3) PrecipitationSlot(s.time, 0.1, 0.0, 0.12) else s } }
        val shown = f.applyingRadar(RadarNow(0.0, 0.0, now)).agreeingNowWithNowcast(now)
        assertEquals(WeatherCondition.snow, shown.current.condition)
        assertEquals("Flurries", shown.observation?.conditionText)
        assertTrue(shown.skySource?.contains("Pearson") == true, shown.skySource)
        val n = shown.nowcast(now)
        assertEquals(Nowcast.Kind.snow, n?.kind)
        assertFalse(n?.change is Nowcast.Change.Starting)

        val noReport = forecast(snowAt = null).apply { minutely = f.minutely }
        assertEquals(WeatherCondition.mostlyCloudy, noReport.agreeingNowWithNowcast(now).current.condition)
        val damp = forecast(rh = 95.0).apply { minutely = f.minutely }
        assertNotEquals("Flurries", damp.agreeingNowWithNowcast(now).observation?.conditionText)
        assertEquals(WeatherCondition.mostlyCloudy, forecast().agreeingNowWithNowcast(now).current.condition)
    }

    @Test
    fun weakSnowVirgaInDryAirIgnoredWhenModelsAndStationsDry() {
        val now = 1_797_733_560.0
        val base = forecast(temperature = -1.0, humidity = 70.0, snowAt = null, now = now)
        val virga = RadarNow(0.22, 0.24, now)
        val afterRadar = base.applyingRadar(virga)
        assertEquals(WeatherCondition.mostlyCloudy, afterRadar.current.condition)
        assertNull(afterRadar.radar)

        // Heavier echo (>= 0.5 cm/h) or damp air (>= 80% RH) still counts.
        assertEquals(WeatherCondition.snow, base.applyingRadar(RadarNow(0.6, 0.6, now)).current.condition)
        val damp = forecast(temperature = -1.0, humidity = 85.0, snowAt = null, now = now)
        assertEquals(WeatherCondition.snow, damp.applyingRadar(virga).current.condition)
    }
}

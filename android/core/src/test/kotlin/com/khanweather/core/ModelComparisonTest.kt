package com.khanweather.core

import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

/** Mirrors ModelComparisonTests.swift: when to ask again with fewer models, the half-hour cache, the failure text. */
class ModelComparisonTest {
    private val spot = Coordinate.fallback
    private val oneDay = """{"daily":{"time":[1794546000],"temperature_2m_max_gem_seamless":[2.9],"temperature_2m_min_gem_seamless":[-1.0]}}"""

    @Test fun fallsBackToCoreModelsWhenOneIsRefused() = runBlocking {
        val provider = ModelComparisonProvider(HttpLoader { url, _, _ ->
            if (url.contains("gfs_hrrr")) throw HttpStatusException(400)
            oneDay.toByteArray()
        }, ModelDayCache())
        assertEquals(listOf(WeatherModel.canada, WeatherModel.blend), provider.days(spot).map { it.model })
    }

    @Test fun aTimeoutIsNotAskedAgainWithFewerModels() = runBlocking {
        var calls = 0
        val provider = ModelComparisonProvider(HttpLoader { _, _, _ -> calls += 1; throw java.net.SocketTimeoutException() }, ModelDayCache())
        assertFailsWith<java.net.SocketTimeoutException> { provider.days(spot) }
        assertEquals(1, calls, "one wait, not two")
    }

    @Test fun aRateLimitOrServerErrorIsNotAskedAgain() = runBlocking {
        for (status in listOf(429, 503)) {
            var calls = 0
            val provider = ModelComparisonProvider(HttpLoader { _, _, _ -> calls += 1; throw HttpStatusException(status) }, ModelDayCache())
            runCatching { provider.days(spot) }
            assertEquals(1, calls, "HTTP $status")
        }
    }

    @Test fun theGridReusesTheComparisonForHalfAnHour() = runBlocking {
        var calls = 0
        var clock = 1_794_546_000.0
        val provider = ModelComparisonProvider(HttpLoader { _, _, _ -> calls += 1; oneDay.toByteArray() }, ModelDayCache()) { clock }
        val first = provider.days(spot)
        clock += 29 * 60
        assertEquals(first, provider.days(spot))
        assertEquals(1, calls, "29 minutes later the screen reuses the answer")
        clock += 60
        provider.days(spot)
        assertEquals(2, calls, "after 30 minutes it asks again")
    }

    @Test fun aFailureIsNotKept() = runBlocking {
        var calls = 0
        val provider = ModelComparisonProvider(HttpLoader { _, _, _ ->
            calls += 1
            if (calls == 1) throw java.net.ConnectException()
            oneDay.toByteArray()
        }, ModelDayCache())
        runCatching { provider.days(spot) }
        assertTrue(provider.days(spot).isNotEmpty(), "a retry after a failure asks again")
    }

    @Test fun failureReasonsSayWhatWentWrong() {
        assertEquals("Open-Meteo, the model service, didn't answer in time. Try again in a minute.",
            ModelComparisonProvider.failureReason(java.net.SocketTimeoutException()))
        assertEquals("Your phone couldn't look up Open-Meteo's address. A DNS filter or a network problem may be blocking it.",
            ModelComparisonProvider.failureReason(java.net.UnknownHostException()))
        assertEquals("Your phone couldn't reach Open-Meteo, the model service. Check your connection and try again.",
            ModelComparisonProvider.failureReason(java.net.ConnectException()))
        assertEquals("Open-Meteo is limiting requests from your network right now (error 429). Try again in a minute.",
            ModelComparisonProvider.failureReason(HttpStatusException(429)))
        assertEquals("Open-Meteo, the model service, had a problem (error 502). Try again in a minute.",
            ModelComparisonProvider.failureReason(HttpStatusException(502)))
        assertEquals("Open-Meteo turned the request away (error 400).",
            ModelComparisonProvider.failureReason(HttpStatusException(400)))
    }
}

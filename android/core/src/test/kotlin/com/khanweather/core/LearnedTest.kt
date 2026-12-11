package com.khanweather.core

import kotlinx.serialization.json.Json
import kotlin.test.*

class LearnedTest {
    private val json = """
    {"cell":"435,-799","days":21,"status":"correcting",
     "temperature":{"enabled":true,"bias_3h":[0.2,1.0,1.2,0.8,0.1,0,-0.1,0],"mae_raw":1.42,"mae_learned":1.12,"checked_days":14},
     "rain":{"enabled":true,"pop_factor":0.8,"wet_hours":60,"timing":null}}
    """

    @Test fun provenCorrectionReplacesRelayDiurnalBias() {
        val spot = Coordinate(12.34, 56.78)
        ModelBlend.setDiurnalBias(List(8) { 3.0 }, spot)
        val learned = Json { ignoreUnknownKeys = true }.decodeFromString(LearnedCorrections.serializer(), json)
        ModelBlend.setLearned(learned, spot)
        val h0430 = 4.5 * 3600 + 86400 * 100
        assertEquals(1.0, ModelBlend.diurnalBias(h0430, 24.0, spot), 0.001)
        assertEquals(0.8, ModelBlend.learnedPopFactor(spot), 0.001)
        assertTrue(learned.summary.contains("1.4° → 1.1°"))
        ModelBlend.setLearned(learned.copy(temperature = learned.temperature!!.copy(enabled = false), rain = null), spot)
        assertEquals(3.0, ModelBlend.diurnalBias(h0430, 24.0, spot), 0.001)
        assertEquals(1.0, ModelBlend.learnedPopFactor(spot), 0.001)
    }

    @Test fun stillLearningSaysSo() {
        val fresh = LearnedCorrections(status = "learning", days = 3)
        assertEquals("Learning this place: 3 of 10 days so far. Nothing is corrected until it proves itself.", fresh.summary)
    }

    private val modelsJson = """
    {"cell":"1,2","days":20,"status":"correcting",
     "temperature":{"enabled":true,"bias_3h":[1,1,1,1,1,1,1,1],"mae_raw":1.2,"mae_learned":1.1,
                    "calm_enabled":true,"bias_3h_calm":[2,2,2,2,2,2,2,2],"bias_3h_other":[0.5,0.5,0.5,0.5,0.5,0.5,0.5,0.5]},
     "rain":{"enabled":false},
     "models":{"enabled":true,"short":{"europeAI":2.0,"uk":0.5},"long":{"europeAI":1.0},"mae_raw":1.23,"mae_learned":1.16,
               "rain_enabled":true,"rain":{"canadaHighRes":2.0}}}
    """
    private fun decode(s: String) = Json { ignoreUnknownKeys = true }.decodeFromString(LearnedCorrections.serializer(), s)

    @Test fun modelsWithABetterRecordCountForMoreInTemperatures() {
        val spot = Coordinate(31.41, -59.26)
        val learned = decode(modelsJson)
        ModelBlend.setLearned(learned, spot)
        assertEquals(2.0, ModelBlend.learnedModelFactor(WeatherModel.europeAI, 6.0, spot), 0.001)
        assertEquals(1.5, ModelBlend.learnedModelFactor(WeatherModel.europeAI, 24.0, spot), 0.001)
        assertEquals(1.0, ModelBlend.learnedModelFactor(WeatherModel.europeAI, 48.0, spot), 0.001)
        assertEquals(0.5, ModelBlend.learnedModelFactor(WeatherModel.uk, 6.0, spot), 0.001)
        assertEquals(1.0, ModelBlend.learnedModelFactor(WeatherModel.germany, 6.0, spot), 0.001)
        val values = mapOf(WeatherModel.europeAI to 10.0, WeatherModel.uk to 0.0)
        val plain = ModelBlend.blend(values, 6.0, coordinate = spot)!!
        val weighted = ModelBlend.blend(values, 6.0, coordinate = spot, learned = true)!!
        assertTrue(weighted > plain + 1)
        assertTrue(learned.summary.contains("count for more (checked error 1.2° → 1.2°)"))
        assertTrue(learned.summary.contains("clear, calm nights get their own correction"))

        ModelBlend.setLearned(learned.copy(models = learned.models!!.copy(enabled = false)), spot)
        assertEquals(1.0, ModelBlend.learnedModelFactor(WeatherModel.europeAI, 6.0, spot), 0.0)
        assertEquals(plain, ModelBlend.blend(values, 6.0, coordinate = spot, learned = true)!!, 1e-9)
    }

    @Test fun rainVotesWeightedByTrackRecordInTheNext48Hours() {
        val spot = Coordinate(32.41, -58.26)
        ModelBlend.setLearned(decode(modelsJson), spot)
        val precip = mapOf(WeatherModel.canadaHighRes to 1.0, WeatherModel.us to 0.0, WeatherModel.uk to 0.0, WeatherModel.europe to 0.0)
        val share = ModelBlend.learnedWetShare(precip, 6.0, spot)!!
        assertEquals(0.4, share, 0.001)
        assertNull(ModelBlend.learnedWetShare(precip, 60.0, spot))
        assertNull(ModelBlend.learnedWetShare(mapOf(WeatherModel.canadaHighRes to 1.0, WeatherModel.us to 0.0), 6.0, spot))
        assertEquals(30.0, ModelBlend.hourlyChance(20.0, 1, 4, share))
        assertEquals(35.0, ModelBlend.hourlyChance(20.0, 2, 4))
    }

    @Test fun calmClearHoursUseTheirOwnSet() {
        val spot = Coordinate(33.41, -57.26)
        val learned = decode(modelsJson)
        ModelBlend.setLearned(learned, spot)
        val t = 4.5 * 3600 + 86400 * 100
        assertEquals(2.0, ModelBlend.diurnalBias(t, 24.0, spot, windSpeed = 5.0, regimeCloud = 10.0), 0.001)
        assertEquals(0.5, ModelBlend.diurnalBias(t, 24.0, spot, windSpeed = 5.0, regimeCloud = 90.0), 0.001)
        assertEquals(0.5, ModelBlend.diurnalBias(t, 24.0, spot, windSpeed = 25.0, regimeCloud = 10.0), 0.001)
        // Cloud unknown: the single set, still halved in wind.
        assertEquals(1.0, ModelBlend.diurnalBias(t, 24.0, spot, windSpeed = 5.0), 0.001)
        assertEquals(0.5, ModelBlend.diurnalBias(t, 24.0, spot, windSpeed = 25.0), 0.001)

        ModelBlend.setLearned(learned.copy(temperature = learned.temperature!!.copy(calm_enabled = false)), spot)
        assertEquals(1.0, ModelBlend.diurnalBias(t, 24.0, spot, windSpeed = 5.0, regimeCloud = 10.0), 0.001)
    }

}

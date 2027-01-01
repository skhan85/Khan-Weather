@file:Suppress("EnumEntryName")

package com.khanweather.core

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/** The weather models, with Open-Meteo's names as raw values. */
enum class WeatherModel(val raw: String, val displayName: String) {
    blend("khan_blend", "Khan Weather blend"),
    bestMatch("best_match", "Open-Meteo best match"),
    canada("gem_seamless", "Environment Canada (GEM)"),
    canadaHighRes("gem_hrdps_continental", "Environment Canada high-res (HRDPS)"),
    us("gfs_seamless", "NOAA (GFS)"),
    usHighRes("gfs_hrrr", "NOAA high-res (HRRR)"),
    europe("ecmwf_ifs025", "European (ECMWF)"),
    uk("ukmo_seamless", "UK Met Office"),
    germany("icon_seamless", "German (ICON)"),
    europeAI("ecmwf_aifs025_single", "European AI (AIFS)"),
    // Regional and newer models, asked for only where they cover the spot (BlendRegion.models).
    usBlend("ncep_nbm_conus", "NOAA National Blend (NBM)"),
    europeHighRes("ecmwf_ifs", "European 9 km (ECMWF IFS)"),
    france("meteofrance_seamless", "Météo-France (ARPEGE/AROME)"),
    netherlands("knmi_seamless", "Dutch KNMI (HARMONIE)"),
    denmark("dmi_seamless", "Danish DMI (HARMONIE)"),
    norway("metno_seamless", "MET Norway"),
    japan("jma_seamless", "JMA (Japan)"),
    swiss("meteoswiss_icon_seamless", "MeteoSwiss (ICON-CH)"),
    usAI("ncep_aigfs025", "NOAA AI (AIGFS)"),
    china("cma_grapes_global", "CMA (China Global)"),
    japanGlobal("jma_gsm", "JMA Global (GSM)");

    companion object {
        fun usedForTemperatures(c: Coordinate): WeatherModel =
            if (OpenMeteoProvider.usesBlend(c)) blend else bestMatch

        /** The models asked of Open-Meteo for the comparison everywhere. */
        val requested: List<WeatherModel> = listOf(bestMatch, canada, canadaHighRes, us, usHighRes, europe, uk, germany, europeAI)

        /** The comparison's models at a spot: the usual ones plus the regional models the blend uses there. */
        fun requested(at: Coordinate): List<WeatherModel> = requested + BlendRegion.at(at).models.filter { it !in requested }
    }
}

/**
 * Khan Weather's own temperature forecast: a weighted average of several models. The weights
 * depend on where you are (BlendRegion): each part of the world has its own set, fitted on hourly
 * readings at its airports (tools/score_regions.py), with a worldwide set for everywhere else.
 * Each row is one forecast day; hours in between are interpolated. A model with no value for an
 * hour is skipped and the others share its weight. Keep in step with the iOS ModelBlend.swift.
 */
object ModelBlend {
    /** How many hours ahead a live station reading re-weights the models. */
    const val liveWeightHours = 6.0
    const val errorSoftening = 2.0

    /** A local station reading that re-weights the first hours of the blend. */
    data class Anchor(val temperature: Double, val time: Epoch, val isHomeStation: Boolean = false)

    /** The weight of `model` at `leadHours` from now, in `region`. */
    @Volatile private var regional: Map<String, Map<WeatherModel, Double>> = emptyMap()
    @Volatile private var regionalDay1: Map<String, Map<WeatherModel, Double>> = emptyMap()
    @Volatile private var regionalDay3: Map<String, Map<WeatherModel, Double>> = emptyMap()
    @Volatile private var diurnalBiasMap: Map<String, List<Double>> = emptyMap()
    @Volatile private var learnedMap: Map<String, LearnedCorrections> = emptyMap()
    @Volatile private var targetElevationMap: Map<String, Double> = emptyMap()

    /**
     * Registers what the relay learned at this place. A proven temperature correction takes the place
     * of the relay's diurnal bias for the spot (both are measured against the same uncorrected blend).
     */
    fun setLearned(learned: LearnedCorrections, coordinate: Coordinate) {
        synchronized(this) {
            learnedMap = learnedMap + (spotKey(coordinate) to learned)
        }
    }

    fun learned(coordinate: Coordinate): LearnedCorrections? = learnedMap[spotKey(coordinate)]

    /** The learned multiplier on the chance of rain here, 1 when nothing is proven. */
    fun learnedPopFactor(coordinate: Coordinate): Double {
        val r = learned(coordinate)?.rain ?: return 1.0
        val f = r.pop_factor ?: return 1.0
        return if (r.enabled && f.isFinite()) f.coerceIn(0.5, 1.6) else 1.0
    }

    /** Bounds on a model's learned weight multiplier (tools/learn/learner.py MODEL_RANGE). */
    const val learnedModelMin = 0.4
    const val learnedModelMax = 2.5

    /** How much of a model's next-day multiplier applies at `leadHours`; the rest is its days 2-5
     * one. All next-day to 18 h, all days 2-5 from 30 h (learner.py band_share). */
    fun learnedBandShare(leadHours: Double): Double = max(0.0, min(1.0, (30 - leadHours) / 12))

    private fun clampFactor(v: Double?): Double =
        if (v == null || !v.isFinite()) 1.0 else v.coerceIn(learnedModelMin, learnedModelMax)

    /** The learned multiplier on `model`'s temperature weight here, from its track record against
     * this place's stations (LearnedCorrections.Models); 1 when nothing is proven. */
    fun learnedModelFactor(model: WeatherModel, leadHours: Double, coordinate: Coordinate): Double {
        val m = learned(coordinate)?.models ?: return 1.0
        if (!m.enabled) return 1.0
        val key = reverseModelKeyMap[model] ?: return 1.0
        val s = learnedBandShare(leadHours)
        return s * clampFactor(m.short?.get(key)) + (1 - s) * clampFactor(m.long?.get(key))
    }

    /** The share of models calling rain this hour, each counted by how often its rain calls were
     * right here (LearnedCorrections.Models.rain); null when nothing is proven or under 3 models.
     * Fitted on the next 48 hours, so used there only. */
    fun learnedWetShare(precipitation: Map<WeatherModel, Double>, leadHours: Double, coordinate: Coordinate?): Double? {
        if (leadHours > 48 || coordinate == null || precipitation.size < 3) return null
        val m = learned(coordinate)?.models ?: return null
        if (m.rain_enabled != true) return null
        val factors = m.rain?.takeIf { it.isNotEmpty() } ?: return null
        var num = 0.0
        var den = 0.0
        for ((model, mm) in precipitation) {
            val f = clampFactor(reverseModelKeyMap[model]?.let { factors[it] })
            num += f * (if (mm >= wetHourMm) 1.0 else 0.0)
            den += f
        }
        return if (den > 0) num / den else null
    }

    /** An hour counts as clear and calm under this much cloud (%) and wind (km/h): where a valley or
     * a field can run colder than the models (learner.py CALM_CLOUD, CALM_WIND). */
    const val calmCloud = 30.0
    const val calmWind = 10.0

    fun isCalm(cloudCover: Double?, windSpeed: Double?): Boolean? {
        if (cloudCover == null || windSpeed == null) return null
        return cloudCover < calmCloud && windSpeed < calmWind
    }

    private val synopticModels = setOf(
        WeatherModel.europeAI, WeatherModel.europe, WeatherModel.germany,
        WeatherModel.canada, WeatherModel.us, WeatherModel.uk,
    )

    fun gridKey(c: Coordinate): String = "${(c.latitude * 2).rndInt()},${(c.longitude * 2).rndInt()}"

    fun spotKey(c: Coordinate): String = "${(c.latitude * 10).rndInt()},${(c.longitude * 10).rndInt()}"

    private val modelKeyMap = mapOf(
        "europeAI" to WeatherModel.europeAI, "europe" to WeatherModel.europe,
        "germany" to WeatherModel.germany, "canada" to WeatherModel.canada,
        "us" to WeatherModel.us, "uk" to WeatherModel.uk,
        "canadaHighRes" to WeatherModel.canadaHighRes, "usHighRes" to WeatherModel.usHighRes,
        "usBlend" to WeatherModel.usBlend, "europeHighRes" to WeatherModel.europeHighRes,
        "france" to WeatherModel.france, "netherlands" to WeatherModel.netherlands,
        "denmark" to WeatherModel.denmark, "norway" to WeatherModel.norway,
        "japan" to WeatherModel.japan, "swiss" to WeatherModel.swiss,
        "usAI" to WeatherModel.usAI, "china" to WeatherModel.china,
        "japanGlobal" to WeatherModel.japanGlobal,
    )

    private fun parseWeights(raw: Map<String, Double>): Map<WeatherModel, Double> = buildMap {
        for ((k, v) in raw) if (v > 0.0) modelKeyMap[k]?.let { put(it, v) }
    }

    fun setRegionalWeights(
        raw: Map<String, Double>,
        coordinate: Coordinate? = null,
        day1: Map<String, Double>? = null,
        day3: Map<String, Double>? = null,
    ) {
        val parsed = parseWeights(raw)
        if (parsed.isEmpty()) return
        val key = coordinate?.let(::gridKey) ?: "default"
        synchronized(this) {
            regional = regional + (key to parsed)
            day1?.let(::parseWeights)?.takeIf { it.isNotEmpty() }?.let { regionalDay1 = regionalDay1 + (key to it) }
            day3?.let(::parseWeights)?.takeIf { it.isNotEmpty() }?.let { regionalDay3 = regionalDay3 + (key to it) }
        }
    }

    /** Registers the true ground elevation (m) for a spot so model-grid DEM offsets can be removed. */
    fun setTargetElevation(meters: Double, coordinate: Coordinate) {
        if (!meters.isFinite()) return
        synchronized(this) {
            targetElevationMap = targetElevationMap + (spotKey(coordinate) to meters)
        }
    }

    fun targetElevation(coordinate: Coordinate): Double? = targetElevationMap[spotKey(coordinate)]

    /**
     * Lapse-rate adjustment (°C) from Open-Meteo's elevation to the spot's. Always 0: Open-Meteo
     * already downscales to its 90 m terrain height, within 13 m of the true elevation at 45
     * airports worldwide (tools/score_precip_type.py). ModelBlend.swift has the details.
     */
    @Suppress("UNUSED_PARAMETER")
    fun elevationAdjustment(
        modelElevation: Double?,
        coordinate: Coordinate?,
        windSpeed: Double? = null,
        isDay: Boolean? = null,
    ): Double = 0.0

    /** Registers a 3-hour UTC diurnal bias curve (8 bins covering 00..21Z; positive = models run warm). */
    fun setDiurnalBias(bias3h: List<Double>, coordinate: Coordinate? = null) {
        if (bias3h.size != 8 || !bias3h.all { it.isFinite() }) return
        val key = coordinate?.let(::spotKey) ?: "default"
        synchronized(this) {
            diurnalBiasMap = diurnalBiasMap + (key to bias3h.toList())
        }
    }

    fun liveShare(leadHours: Double, observedTemperature: Double?, currentModelTemps: Map<WeatherModel, Double>?): Double {
        if (observedTemperature == null || currentModelTemps.isNullOrEmpty() ||
            leadHours < -1 || leadHours > liveWeightHours) return 0.0
        return max(0.0, min(1.0, 1 - max(leadHours, 0.0) / liveWeightHours))
    }

    /** Smoothly interpolated local diurnal bias (°C to subtract from model temperatures) at `epoch`,
     * attenuated under windy/overcast regimes where clear-sky radiative biases wash out. Where this
     * place has proven calm/other sets, `regimeCloud` (the blend's cloud cover) and `windSpeed` pick
     * the set for the hour instead, and no attenuation is needed. */
    fun diurnalBias(
        epoch: Double,
        leadHours: Double,
        coordinate: Coordinate? = null,
        cloudCover: Double? = null,
        windSpeed: Double? = null,
        regimeCloud: Double? = null,
    ): Double {
        val map = diurnalBiasMap
        val learnedTemp = coordinate?.let { learnedMap[spotKey(it)]?.temperature }
        var learnedBins = learnedTemp?.provenBins
        var regimeChosen = false
        val sets = learnedTemp?.provenRegimes
        val calm = isCalm(regimeCloud, windSpeed)
        if (sets != null && calm != null) {
            learnedBins = if (calm) sets.first else sets.second
            regimeChosen = true
        }
        val bins = learnedBins ?: coordinate?.let { map[spotKey(it)] } ?: map["default"] ?: return 0.0
        if (bins.size != 8) return 0.0
        val secOfDay = ((epoch % 86400.0) + 86400.0) % 86400.0
        val pos = (secOfDay / 3600.0 - 1.5) / 3.0
        val lo = floor(pos).toInt()
        val frac = pos - lo
        val i0 = ((lo % 8) + 8) % 8
        val i1 = (i0 + 1) % 8
        val raw = bins[i0] * (1 - frac) + bins[i1] * frac
        val leadScale = if (leadHours <= 120) 1.0 else max(0.6, 1.0 - 0.4 * (leadHours - 120) / 96.0)
        val windyOrOvercast = (windSpeed ?: 0.0) >= 22.0 || ((cloudCover ?: 0.0) >= 85.0 && (windSpeed ?: 0.0) >= 12.0)
        val regimeScale = if (windyOrOvercast && !regimeChosen) 0.5 else 1.0
        return raw * leadScale * regimeScale
    }

    /** Short-range bands for the next 12 hours (lines between centres, into day 0 at hour 12), then the day rows. */
    fun tablePrior(model: WeatherModel, leadHours: Double, region: BlendRegion): Double {
        val sr = region.shortRange
        val centres = BlendRegion.SHORT_RANGE_CENTRES
        if (sr.size != centres.size || region.byDay.isEmpty() || leadHours >= 12) {
            return interpolatedPrior(model, leadHours, region.byDay)
        }
        val xs = centres + 12.0
        val ys = sr.map { it[model] ?: 0.0 } + (region.byDay[0][model] ?: 0.0)
        if (leadHours <= xs[0]) return ys[0]
        for (k in 1 until xs.size) if (leadHours <= xs[k]) {
            val f = (leadHours - xs[k - 1]) / (xs[k] - xs[k - 1])
            return ys[k - 1] * (1 - f) + ys[k] * f
        }
        return ys.last()
    }

    private fun interpolatedPrior(model: WeatherModel, leadHours: Double, byDay: List<Map<WeatherModel, Double>>): Double {
        val x = min(max((leadHours - 12) / 24, 0.0), (byDay.size - 1).toDouble())
        val i = x.toInt()
        val j = min(i + 1, byDay.size - 1)
        val f = x - i
        return (byDay[i][model] ?: 0.0) * (1 - f) + (byDay[j][model] ?: 0.0) * f
    }

    /** `learned`: also apply the model's learned track-record multiplier here (temperatures only:
     * that's what it was measured on). */
    fun weight(model: WeatherModel, leadHours: Double, region: BlendRegion = BlendRegion.home,
               coordinate: Coordinate? = null, learned: Boolean = false): Double {
        val w = baseWeight(model, leadHours, region, coordinate)
        if (!learned || coordinate == null) return w
        return w * learnedModelFactor(model, leadHours, coordinate)
    }

    private fun baseWeight(model: WeatherModel, leadHours: Double, region: BlendRegion,
                           coordinate: Coordinate?): Double {
        val byDay = region.byDay
        if (byDay.isEmpty()) return 1.0
        val prior = tablePrior(model, leadHours, region)
        val gk = coordinate?.let(::gridKey)
        val regBase = gk?.let { regional[it] } ?: regional["default"]
        val regD1 = gk?.let { regionalDay1[it] } ?: regionalDay1["default"]
        val regD3 = gk?.let { regionalDay3[it] } ?: regionalDay3["default"]
        val regMap = if (regD1 != null && regD3 != null) {
            val t = min(1.0, max(0.0, (leadHours - 24.0) / 48.0))
            buildMap {
                for (m in regD1.keys + regD3.keys) {
                    val w1 = regD1[m] ?: regD3[m] ?: 0.0
                    val w3 = regD3[m] ?: 0.0
                    val v = w1 * (1.0 - t) + w3 * t
                    if (v > 0.0) put(m, v)
                }
            }.ifEmpty { regBase }
        } else if (regD1 != null && leadHours <= 36.0) {
            regD1
        } else {
            regBase
        }
        if (regMap != null) {
            val hasNonSynoptic = regMap.keys.any { it !in synopticModels }
            val eligible = if (hasNonSynoptic) region.models.toSet() else synopticModels.intersect(region.models.toSet())
            val regTotal = regMap.entries.sumOf { (k, v) -> if (k in eligible) v else 0.0 }
            if (regTotal > 0.0) {
                val reg = regMap[model]
                if (reg != null && model in eligible) {
                    return 0.5 * prior + 0.5 * (reg / regTotal)
                }
                return 0.5 * prior
            }
        }
        return prior
    }

    /**
     * Weighted average of the models that have a value; null if none do. For lead hours 0...6,
     * with a live station temperature and each model's temperature at that minute, the weights
     * lean toward the models that match the station. `learned`: weight models by their proven track
     * record here too (temperatures).
     */
    private const val outlierPenalty = 0.1

    data class AnomalyResult<K>(
        val outliers: Set<K>,
        val median: Double,
        val coreSpread: Double,
    )

    private fun sortedMedian(sorted: List<Double>): Double {
        val n = sorted.size
        if (n == 0) return 0.0
        return if (n % 2 == 1) sorted[n / 2] else (sorted[n / 2 - 1] + sorted[n / 2]) * 0.5
    }

    /**
     * Detects per-model temperature anomalies using median + MAD when at least 4 models are present
     * and at least 3 core models remain outside the outlier set.
     */
    fun <K> detectAnomalies(values: Map<K, Double>): AnomalyResult<K> {
        if (values.isEmpty()) return AnomalyResult(emptySet(), 0.0, 0.0)
        val sorted = values.values.sorted()
        val median = sortedMedian(sorted)
        val fullSpread = max(0.0, sorted.last() - sorted.first())
        if (values.size < 4) return AnomalyResult(emptySet(), median, fullSpread)
        val absDevs = values.mapValues { abs(it.value - median) }
        val mad = sortedMedian(absDevs.values.sorted())
        val scale = max(mad * 1.4826, 1.0)
        val threshold = max(4.0, 3.0 * scale)
        val candidates = absDevs.filterValues { it >= threshold }.keys
        if (candidates.isEmpty() || values.size - candidates.size < 3) {
            return AnomalyResult(emptySet(), median, fullSpread)
        }
        val core = values.filterKeys { it !in candidates }.values
        val coreSpread = max(0.0, (core.maxOrNull() ?: median) - (core.minOrNull() ?: median))
        return AnomalyResult(candidates, median, coreSpread)
    }

    fun blend(values: Map<WeatherModel, Double>, leadHours: Double,
              region: BlendRegion = BlendRegion.home,
              observedTemperature: Double? = null,
              currentModelTemps: Map<WeatherModel, Double>? = null,
              coordinate: Coordinate? = null,
              learned: Boolean = false): Double? {
        val present = values.filterKeys { it in region.models }
        if (present.isEmpty()) return null
        val outliers = detectAnomalies(present).outliers

        val liveShare = liveShare(leadHours, observedTemperature, currentModelTemps)

        val errorWeights = mutableMapOf<WeatherModel, Double>()
        if (liveShare > 0 && observedTemperature != null && currentModelTemps != null) {
            var invTotal = 0.0
            for (model in present.keys) {
                val priorFloor = max(weight(model, leadHours, region, coordinate, learned), 0.04)
                val nowTemp = currentModelTemps[model] ?: continue
                val err = abs(nowTemp - observedTemperature)
                val invSq = priorFloor / (err * err + errorSoftening)
                errorWeights[model] = invSq
                invTotal += invSq
            }
            if (invTotal > 0) for (m in errorWeights.keys.toList()) errorWeights[m] = errorWeights[m]!! / invTotal
        }

        var sum = 0.0
        var total = 0.0
        for ((model, value) in present) {
            val prior = weight(model, leadHours, region, coordinate, learned)
            val dyn = errorWeights[model]
            val baseW = if (liveShare > 0 && dyn != null) prior * (1 - liveShare) + dyn * liveShare else prior
            val w = if (model in outliers) baseW * outlierPenalty else baseW
            sum += value * w
            total += w
        }
        if (total > 0) return sum / total
        return present.values.sum() / present.size
    }

    fun precipitationWeight(model: WeatherModel): Double = when (model) {
        WeatherModel.canadaHighRes, WeatherModel.usBlend, WeatherModel.europeHighRes, WeatherModel.swiss -> 0.18
        WeatherModel.usHighRes -> 0.16
        WeatherModel.europe, WeatherModel.japan -> 0.14
        WeatherModel.germany, WeatherModel.france, WeatherModel.netherlands, WeatherModel.denmark, WeatherModel.norway, WeatherModel.japanGlobal -> 0.12
        WeatherModel.canada, WeatherModel.china -> 0.10
        WeatherModel.us, WeatherModel.uk, WeatherModel.bestMatch -> 0.08
        WeatherModel.europeAI, WeatherModel.usAI -> 0.04
        WeatherModel.blend -> 0.0
    }

    fun blendedPrecipitation(values: Map<WeatherModel, Double>, leadHours: Double,
                             region: BlendRegion = BlendRegion.home, coordinate: Coordinate? = null): Double? {
        val present = values.filterKeys { it in region.models }
        if (present.size < 3) return null
        var sum = 0.0
        var total = 0.0
        for ((model, value) in present) {
            val w = precipitationWeight(model)
            sum += max(0.0, value) * w
            total += w
        }
        val mean = if (total > 0) sum / total else present.values.sumOf { max(0.0, it) } / present.size
        if (region.id !in precipNudgeRegions) return mean
        val wetValues = present.values.map { max(0.0, it) }.filter { it >= wetHourMm }.sortedDescending()
        if (present.size >= 4 && wetValues.size >= 2 && mean >= 0.1) {
            val top2Mean = (wetValues[0] + wetValues[1]) * 0.5
            return 0.7 * mean + 0.3 * top2Mean
        }
        return mean
    }

    /** Regions where hourly rain is nudged toward the two wettest models (scored; ModelBlend.swift). */
    val precipNudgeRegions = setOf("na_east", "na_west", "europe_alps", "europe", "east_asia")

    /** Wet-bulb rain/snow thresholds (scored worldwide; ModelBlend.swift has the numbers). */
    const val phaseRainAbove = 1.5
    const val phaseSnowBelow = -1.5

    // Daily high and low: the real high and low fall between hours. `phaseHighLift` already lifts
    // toward the blended per-model peak; app-scores.md showed 0.9 left a +0.88° warm bias on
    // tomorrow's high against local stations, so 0.3 keeps the between-hour peak without overshooting.
    const val highAllowance = 0.3
    const val lowAllowance = 0.2  // was 0.5; see ModelBlend.swift (app log scored Dec 12-30 2026)
    /** Regions whose hourly sky comes from the blend's cloud cover (ModelBlend.swift has the scores). */
    val skyBlendRegions = setOf("sw_asia")

    /**
     * Ensembles behind the hourly chance of rain (Open-Meteo Ensemble API ids); see ModelBlend.swift.
     * Scored at 70 airports (tools/score_ensembles.py): 4-7% better Brier at every lead in 6 of 7
     * regions; Europe got worse, so it keeps today's chance.
     */
    val ensembleChanceModels = listOf("icon_seamless", "ukmo_global_ensemble_20km", "ecmwf_ifs025", "gem_global")
    val ensembleChanceSkipRegions = setOf("europe")
    const val ensembleChanceHours = 120

    /** How much of the hourly chance comes from the ensembles at `leadHours`. */
    fun ensembleChanceWeight(leadHours: Double): Double = if (leadHours < 48) 0.7 else if (leadHours < 72) 0.8 else 0.9

    /** The hourly chance with the ensembles' wet share (0-100) mixed in. */
    fun ensembleChance(chance: Double?, share: Double, weight: Double): Double =
        if (chance == null) Math.round(share).toDouble() else Math.round(weight * share + (1 - weight) * chance).toDouble()

    /**
     * Mixes each hour's ensemble share into its chance and clears it, so a second pass can't mix it
     * again. Run after the days' chances are made (calibratingEnsemblePop): days scored worse with it.
     */
    fun applyingEnsembleChance(hours: List<HourlyForecast>): List<HourlyForecast> = hours.map { h ->
        val share = h.ensembleWetShare
        val w = h.ensembleWeight
        if (share == null || w == null) h else h.copy(
            precipitationProbability = ensembleChance(h.precipitationProbability, share, w),
            ensembleWetShare = null, ensembleWeight = null,
        ).apply { promoteLikelyPrecipitation() }
    }

    /** The sky for a blended cloud cover (%): under 30 % clear, 30-69 % partly cloudy, 70 %+ cloudy. */
    fun skyCondition(cloudCover: Double): WeatherCondition = when {
        cloudCover < 15 -> WeatherCondition.clear
        cloudCover < 30 -> WeatherCondition.mainlyClear
        cloudCover < 70 -> WeatherCondition.partlyCloudy
        cloudCover < 88 -> WeatherCondition.mostlyCloudy
        else -> WeatherCondition.overcast
    }

    const val googleWeight = 0.15
    const val googleHorizonHours = 48.0
    const val mosmixWeight = 0.12
    const val mosmixHorizonHours = 72.0

    /** A model hour counts as wet for its rain-or-snow call from this much (mm). */
    const val typeWetMm = 0.05

    /** Stull (2011) wet-bulb temperature (°C) from air temperature and dew point. */
    fun wetBulbCelsius(temperature: Double, dewPoint: Double?): Double {
        if (dewPoint == null || !dewPoint.isFinite() || !temperature.isFinite()) return temperature
        val a = 17.625; val b = 243.04
        val rh = min(100.0, max(1.0, 100.0 * kotlin.math.exp(a * dewPoint / (b + dewPoint) - a * temperature / (b + temperature))))
        return temperature * kotlin.math.atan(0.151977 * kotlin.math.sqrt(rh + 8.313659)) +
            kotlin.math.atan(temperature + rh) -
            kotlin.math.atan(rh - 1.676331) +
            0.00391838 * Math.pow(rh, 1.5) * kotlin.math.atan(0.023101 * rh) -
            4.686035
    }

    /** Weighted snow share among wet models (0..1), or null when no model is wet. */
    fun precipitationSnowShare(temperature: Double, precipitation: Map<WeatherModel, Double>,
                               snowfall: Map<WeatherModel, Double>, dewPoint: Double? = null): Double? {
        val effectiveT = wetBulbCelsius(temperature, dewPoint)
        if (effectiveT >= phaseRainAbove) return 0.0
        if (effectiveT <= phaseSnowBelow) return 1.0
        var wetWeight = 0.0
        var snowWeight = 0.0
        for ((m, p) in precipitation) {
            if (p < typeWetMm) continue
            val s = snowfall[m] ?: continue
            val w = max(0.01, precipitationWeight(m))
            wetWeight += w
            if (s / 0.7 >= 0.5 * p) snowWeight += w
        }
        if (wetWeight <= 0.0) return null
        return snowWeight / wetWeight
    }

    /** Rain or snow this hour, from the blend's models (preserving mixed transitions). */
    fun precipitationType(temperature: Double, precipitation: Map<WeatherModel, Double>,
                          snowfall: Map<WeatherModel, Double>, dewPoint: Double? = null): PrecipitationKind {
        val effectiveT = wetBulbCelsius(temperature, dewPoint)
        if (effectiveT >= phaseRainAbove) return PrecipitationKind.rain
        if (effectiveT <= phaseSnowBelow) return PrecipitationKind.snow
        val share = precipitationSnowShare(temperature, precipitation, snowfall, dewPoint)
        if (share != null) {
            return when {
                share >= 0.7 -> PrecipitationKind.snow
                share <= 0.3 -> PrecipitationKind.rain
                else -> PrecipitationKind.mixed
            }
        }
        return if (effectiveT <= 1) PrecipitationKind.snow else PrecipitationKind.rain
    }

    const val wetHourMm = 0.2
    const val wetDayMm = 0.5
    const val minModelsForChance = 4

    /** Open-Meteo's hourly chance averaged with the share of blend models that are wet.
     * `learnedShare` (0..1, `learnedWetShare`) takes the place of the plain share where proven. */
    fun hourlyChance(openMeteo: Double?, wet: Int, count: Int, learnedShare: Double? = null): Double? {
        if (count < minModelsForChance) return openMeteo
        val share = 100.0 * (learnedShare ?: (wet.toDouble() / count))
        if (openMeteo == null) return share.rnd()
        return (0.5 * openMeteo + 0.5 * share).rnd()
    }

    /** Open-Meteo's chance for the day mixed with the share of models whose day total is wet. */
    /** How far the models' values (each model's own high, say) reach below and above their middle
     *  one, leaving out the single highest and lowest when there are 6 or more. null under 4. */
    fun likelySpread(values: List<Double>): Pair<Double, Double>? {
        if (values.size < 4) return null
        val v = values.sorted()
        val mid = if (v.size % 2 == 1) v[v.size / 2] else (v[v.size / 2 - 1] + v[v.size / 2]) / 2
        val kept = if (v.size >= 6) v.subList(1, v.size - 1) else v
        return maxOf(0.0, mid - kept.first()) to maxOf(0.0, kept.last() - mid)
    }

    /** The likely snow (cm) for a day showing `snowCm`: each model's total water (mm) over the
     *  same hours turned into snow at the day's own ratio, the outermost two dropped at 6 or more.
     *  null under 1 cm, with fewer than 4 models, or when the ends round to within 2 cm. */
    fun likelySnow(snowCm: Double, precipitationMm: Double, modelTotalsMm: List<Double>): Pair<Double, Double>? {
        if (snowCm < 1 || precipitationMm <= 0 || modelTotalsMm.size < 4) return null
        val ratio = snowCm / precipitationMm
        val v = modelTotalsMm.map { it * ratio }.sorted()
        val kept = if (v.size >= 6) v.subList(1, v.size - 1) else v
        val lo = minOf(snowCm, kept.first()); val hi = maxOf(snowCm, kept.last())
        if (hi.rndInt() - maxOf(0, lo.rndInt()) < 2) return null
        return maxOf(0.0, lo) to hi
    }

    fun dailyChance(openMeteo: Double?, wet: Int, count: Int, dayIndex: Int): Double? {
        if (count < minModelsForChance) return openMeteo
        val share = 100.0 * wet / count
        if (openMeteo == null) return share.rnd()
        val w = if (dayIndex <= 1) 0.75 else 0.5
        return ((1 - w) * openMeteo + w * share).rnd()
    }

    @Serializable
    private data class PersistedState(
        val regional: Map<String, Map<String, Double>> = emptyMap(),
        val regionalDay1: Map<String, Map<String, Double>> = emptyMap(),
        val regionalDay3: Map<String, Map<String, Double>> = emptyMap(),
        val diurnalBias: Map<String, List<Double>> = emptyMap(),
        val learned: Map<String, LearnedCorrections> = emptyMap(),
        val targetElevation: Map<String, Double> = emptyMap(),
    )

    private val diskLoaded = AtomicBoolean(false)
    private val cacheJson = Json { ignoreUnknownKeys = true; encodeDefaults = true }
    private val reverseModelKeyMap by lazy { modelKeyMap.entries.associate { (k, v) -> v to k } }

    fun loadCachedState(cacheDir: File) {
        if (!diskLoaded.compareAndSet(false, true)) return
        val state = runCatching {
            val f = File(cacheDir, "model-blend-state.json")
            if (!f.exists()) return
            cacheJson.decodeFromString(PersistedState.serializer(), f.readText())
        }.getOrNull() ?: return
        state.regional.forEach { (k, v) ->
            if (!regional.containsKey(k)) parseWeights(v).takeIf { it.isNotEmpty() }?.let { regional = regional + (k to it) }
        }
        state.regionalDay1.forEach { (k, v) ->
            if (!regionalDay1.containsKey(k)) parseWeights(v).takeIf { it.isNotEmpty() }?.let { regionalDay1 = regionalDay1 + (k to it) }
        }
        state.regionalDay3.forEach { (k, v) ->
            if (!regionalDay3.containsKey(k)) parseWeights(v).takeIf { it.isNotEmpty() }?.let { regionalDay3 = regionalDay3 + (k to it) }
        }
        state.diurnalBias.forEach { (k, v) ->
            if (!diurnalBiasMap.containsKey(k) && v.size == 8) diurnalBiasMap = diurnalBiasMap + (k to v)
        }
        state.learned.forEach { (k, v) ->
            if (!learnedMap.containsKey(k)) learnedMap = learnedMap + (k to v)
        }
        state.targetElevation.forEach { (k, v) ->
            if (!targetElevationMap.containsKey(k) && v.isFinite()) targetElevationMap = targetElevationMap + (k to v)
        }
    }

    fun saveCachedState(cacheDir: File) {
        fun encodeMap(m: Map<String, Map<WeatherModel, Double>>): Map<String, Map<String, Double>> =
            m.mapValues { (_, inner) ->
                inner.entries.mapNotNull { (model, w) -> reverseModelKeyMap[model]?.let { it to w } }.toMap()
            }
        runCatching {
            val state = PersistedState(
                regional = encodeMap(regional),
                regionalDay1 = encodeMap(regionalDay1),
                regionalDay3 = encodeMap(regionalDay3),
                diurnalBias = diurnalBiasMap,
                learned = learnedMap,
                targetElevation = targetElevationMap,
            )
            val f = File(cacheDir, "model-blend-state.json")
            val tmp = File(f.path + ".tmp")
            tmp.writeText(cacheJson.encodeToString(PersistedState.serializer(), state))
            tmp.renameTo(f)
        }
    }
}

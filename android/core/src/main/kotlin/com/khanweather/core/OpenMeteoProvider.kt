package com.khanweather.core

import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/**
 * Global forecasts from Open-Meteo (https://open-meteo.com). Free for non-commercial use, no key.
 * Data licensed CC BY 4.0, so the UI shows `attribution`.
 */
class OpenMeteoProvider(
    private val baseURL: String = "https://api.open-meteo.com/v1/forecast",
    private val forecastDays: Int = 14,
    private val loader: HttpLoader = defaultLoader,
) {
    val name = "Open-Meteo"
    val attribution = "Weather data by Open-Meteo.com (CC BY 4.0)"

    /**
     * `anchor` gives the local station temperature that re-weights the first hours of the blend.
     * Both `anchor` and `regionalWeights` are awaited once the model data has arrived.
     */
    suspend fun forecast(
        coordinate: Coordinate,
        regionalWeights: (suspend () -> Map<String, Double>?)? = null,
        anchor: suspend () -> ModelBlend.Anchor? = { null },
    ): Forecast = coroutineScope {
        val blended = async { blendOverlay(coordinate, regionalWeights, anchor) }
        val forecast = baseForecast(coordinate)
        val temps = blended.await() ?: return@coroutineScope forecast
        forecast.applying(temps)
    }

    /** Fetches only Open-Meteo's primary `best_match` forecast so the UI can show it immediately. */
    suspend fun baseForecast(coordinate: Coordinate): Forecast {
        val data = loader.fetch(url(coordinate), timeoutSeconds = 20)
        return parse(data, nowEpoch(), coordinate)
    }

    /** Returns the multi-model blend overlay when the spot's region uses it, or null otherwise. */
    suspend fun blendOverlay(
        coordinate: Coordinate,
        regionalWeights: (suspend () -> Map<String, Double>?)? = null,
        anchor: suspend () -> ModelBlend.Anchor? = { null },
    ): ModelTemperatures? =
        if (usesBlend(coordinate)) blendedTemperatures(coordinate, regionalWeights, anchor) else null

    /**
     * Blended hourly temperatures; null if the request fails, so the default stays. If the
     * region's own models are refused, it tries again with the worldwide models and weights.
     */
    suspend fun blendedTemperatures(
        coordinate: Coordinate,
        regionalWeights: (suspend () -> Map<String, Double>?)? = null,
        anchor: suspend () -> ModelBlend.Anchor? = { null },
    ): ModelTemperatures? = coroutineScope {
        val ensembles = async { ensembleShares(coordinate) }
        val region = BlendRegion.at(coordinate)
        val tries = if (region == BlendRegion.fallback) listOf(region) else listOf(region, BlendRegion.fallback)
        for (r in tries) {
            val data = try { loader.fetch(blendURL(coordinate, r)) } catch (e: Exception) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                if (e is HttpStatusException) continue
                ensembles.cancel()
                return@coroutineScope null
            }
            val weights = regionalWeights?.invoke()
            if (!weights.isNullOrEmpty()) ModelBlend.setRegionalWeights(weights, coordinate)
            val observed = anchor()
            val temps = try { parseBlend(data, r, observed, nowEpoch(), coordinate) } catch (e: Exception) { null }
            temps?.ensembleShares = ensembles.await() ?: emptyMap()
            if (temps == null) ensembles.cancel()
            return@coroutineScope temps
        }
        ensembles.cancel()
        null
    }

    fun ensembleChanceURL(coordinate: Coordinate): String {
        val c = coordinate.rounded
        return buildUrl(ensembleURL,
            "latitude" to dstr(c.latitude), "longitude" to dstr(c.longitude),
            "hourly" to "precipitation", "models" to ModelBlend.ensembleChanceModels.joinToString(","),
            "timeformat" to "unixtime", "forecast_days" to (ModelBlend.ensembleChanceHours / 24 + 1).toString())
    }

    /** Share of ensemble runs wet by hour; null when the request fails or the spot doesn't use it. */
    suspend fun ensembleShares(coordinate: Coordinate): Map<Long, Double>? {
        if (!usesEnsembleChance(coordinate)) return null
        val data = safely { loader.fetch(ensembleChanceURL(coordinate)) } ?: return null
        return parseEnsembleShares(data)
    }

    /**
     * The blend's temperature at a weather station's own spot at `time` (no station re-weighting),
     * so a reading there can be compared with what the models said for it.
     */
    suspend fun blendedTemperatureAtStation(station: Coordinate, time: Epoch): Double? {
        val region = BlendRegion.at(station)
        val url = buildUrl(baseURL,
            "latitude" to fmt("%.4f", station.latitude), "longitude" to fmt("%.4f", station.longitude),
            "hourly" to "temperature_2m", "models" to region.models.joinToString(",") { it.raw },
            "timeformat" to "unixtime", "past_hours" to "6", "forecast_hours" to "6")
        val data = safely { loader.fetch(url, timeoutSeconds = 6) } ?: return null
        val temps = try { parseBlend(data, region, null, nowEpoch(), station) } catch (e: Exception) { return null }
        return blendedTemperature(temps, time)
    }

    fun blendURL(coordinate: Coordinate, region: BlendRegion = BlendRegion.at(coordinate)): String {
        val c = coordinate.rounded
        return buildUrl(baseURL,
            "latitude" to dstr(c.latitude), "longitude" to dstr(c.longitude),
            "hourly" to "temperature_2m,apparent_temperature,precipitation,snowfall,wind_speed_10m,wind_gusts_10m,dew_point_2m" +
                ",cloud_cover",
            "models" to region.models.joinToString(",") { it.raw },
            "timezone" to "auto", "timeformat" to "unixtime", "forecast_days" to minOf(forecastDays, BLEND_DAYS).toString())
    }

    fun url(coordinate: Coordinate): String {
        val c = coordinate.rounded
        return buildUrl(baseURL,
            "latitude" to dstr(c.latitude), "longitude" to dstr(c.longitude),
            "current" to currentFields.joinToString(","),
            "hourly" to hourlyFields.joinToString(","),
            "daily" to dailyFields.joinToString(","),
            "minutely_15" to minutelyFields.joinToString(","),
            "forecast_minutely_15" to "12",
            "timezone" to "auto", "timeformat" to "unixtime",
            "forecast_days" to forecastDays.toString(),
            "past_days" to "1")
    }

    /** Blended temperatures keyed by hour (unix seconds), to lay over the default forecast. */
    class ModelTemperatures {
        class Hour(
            val temperature: Double,
            val feelsLike: Double?,
            val low: Double,
            val high: Double,
            val count: Int,
            val wet: Int,
            val freezing: Int,
            val precipitation: Map<WeatherModel, Double> = emptyMap(),
            val type: PrecipitationKind? = null,
            val precipitationMean: Double? = null,
            val snowfallMean: Double? = null,
            val snowShare: Double? = null,
            val windSpeed: Double? = null,
            val windGusts: Double? = null,
            val dewPoint: Double? = null,
            val modelTemperatures: Map<WeatherModel, Double> = emptyMap(),
            /** Blended cloud cover (%), only where ModelBlend.skyBlendRegions uses it. */
            val cloudCover: Double? = null,
            /** The share of models calling rain weighted by their track record here, where proven. */
            val learnedWetShare: Double? = null,
        )

        val hourly = mutableMapOf<Long, Hour>()
        var region: BlendRegion? = null
        var coordinate: Coordinate? = null
        var now: Epoch? = null
        /** Share of ensemble runs wet (0-100) by hour, where ModelBlend.ensembleChanceModels are used. */
        var ensembleShares: Map<Long, Double> = emptyMap()
    }

    companion object {
        const val ensembleURL = "https://ensemble-api.open-meteo.com/v1/ensemble"

        /** Whether the hourly chance of rain mixes in the ensembles here (not in Europe). */
        fun usesEnsembleChance(c: Coordinate): Boolean = BlendRegion.at(c).id !in ModelBlend.ensembleChanceSkipRegions

        /**
         * For each hour, each ensemble's share of runs with >= ModelBlend.wetHourMm, averaged over
         * the ensembles that report (at least half). Members are `precipitation_member07_<model>`,
         * the control run `precipitation_<model>`.
         */
        fun parseEnsembleShares(data: ByteArray): Map<Long, Double>? {
            val hourly = try { parseJson(data)["hourly"].obj } catch (e: Exception) { null } ?: return null
            val times = hourly["time"].arr?.map { it.numOnly ?: 0.0 } ?: return null
            val models = ModelBlend.ensembleChanceModels
            val series = mutableMapOf<String, MutableList<List<Double?>>>()
            for ((key, value) in hourly) {
                if (!key.startsWith("precipitation")) continue
                val model = models.firstOrNull { key.endsWith("_$it") } ?: continue
                val raw = value.arr ?: continue
                series.getOrPut(model) { mutableListOf() }.add(raw.map { it.numOnly })
            }
            if (series.isEmpty()) return null
            val out = mutableMapOf<Long, Double>()
            for ((i, t) in times.withIndex()) {
                val shares = series.values.mapNotNull { runs ->
                    val vals = runs.mapNotNull { it.getOrNull(i) }
                    if (vals.size >= 2) 100.0 * vals.count { it >= ModelBlend.wetHourMm } / vals.size else null
                }
                if (shares.size * 2 >= models.size) out[t.toLong()] = shares.average()
            }
            return out.ifEmpty { null }
        }
        /** Days of the multi-model blend. Days 11 to 14 use the day-6 weights over the models still running
         *  (renormalised): at ~70 airports, Apr–Dec 2026, that beat every single model by 4–15% from day 12 and
         *  the US/European global models by 7–26% on every day 11–14, in every region. */
        const val BLEND_DAYS = 14
        /** Days after which the forecast is shown as less certain (and has no model comparison). */
        const val LESS_CERTAIN_FROM = 10
        /** North America, where the high-resolution Canadian and US models cover the spot. */
        /** Whether the spot's region uses the blend (it scored better than best match there). */
        fun usesBlend(c: Coordinate): Boolean = BlendRegion.at(c).useBlend

        val currentFields = listOf(
            "temperature_2m", "apparent_temperature", "relative_humidity_2m", "is_day",
            "precipitation", "weather_code", "wind_speed_10m", "wind_direction_10m",
            "pressure_msl", "wind_gusts_10m",
        )
        val hourlyFields = listOf(
            "temperature_2m", "apparent_temperature", "precipitation_probability", "precipitation",
            "weather_code", "is_day", "relative_humidity_2m", "dew_point_2m", "wind_speed_10m",
            "wind_gusts_10m", "wind_direction_10m", "uv_index", "rain", "showers", "snowfall", "visibility",
            "pressure_msl",
        )
        val dailyFields = listOf(
            "weather_code", "temperature_2m_max", "temperature_2m_min",
            "apparent_temperature_max", "apparent_temperature_min", "precipitation_probability_max",
            "rain_sum", "showers_sum", "snowfall_sum", "sunrise", "sunset", "uv_index_max",
            "wind_speed_10m_max", "wind_gusts_10m_max", "wind_direction_10m_dominant", "precipitation_hours",
        )
        val minutelyFields = listOf("precipitation", "rain", "snowfall")

        /** Each series' value at `epoch`, interpolated between the two hours around it. */
        fun valuesAt(epoch: Double, times: List<Double>, series: Map<WeatherModel, List<Double?>>): Map<WeatherModel, Double> {
            if (times.isEmpty()) return emptyMap()
            val idx = times.indexOfFirst { it >= epoch }
            val after = if (idx >= 0) idx else times.size - 1
            val before = max(0, if (times[after] > epoch) after - 1 else after)
            val span = times[after] - times[before]
            val f = if (span > 0) min(1.0, max(0.0, (epoch - times[before]) / span)) else 0.0
            val out = mutableMapOf<WeatherModel, Double>()
            for ((m, s) in series) {
                val a = s.at(before)
                val b = s.at(after)
                if (after >= s.size || a == null || b == null) {
                    if (before < s.size) s[before]?.let { out[m] = it }
                } else {
                    out[m] = a + (b - a) * f
                }
            }
            return out
        }

        /** With several models, Open-Meteo suffixes each field: "temperature_2m_gem_seamless". */
        fun parseBlend(
            data: ByteArray,
            region: BlendRegion = BlendRegion.home,
            anchor: ModelBlend.Anchor? = null,
            now: Epoch,
            coordinate: Coordinate? = null,
        ): ModelTemperatures {
            val root = parseJson(data)
            val hourly = root["hourly"].obj ?: throw ForecastException("The weather service response was missing hourly.")
            val times = hourly["time"].arr?.map { it.numOnly ?: 0.0 } ?: throw ForecastException("missing hourly")
            fun series(field: String) = region.models.associateWith { hourly["${field}_${it.raw}"].doubles() }
            val temps = series("temperature_2m")
            val feels = series("apparent_temperature")
            val precip = series("precipitation")
            val snow = series("snowfall")
            val winds = series("wind_speed_10m")
            val gusts = series("wind_gusts_10m")
            val dews = series("dew_point_2m")
            val blendSky = region.id in ModelBlend.skyBlendRegions
            // Cloud cover: the sky where `skyBlendRegions` uses it, and everywhere for clear, calm hours.
            val clouds = series("cloud_cover")
            val modelElev = root["elevation"].numOnly

            var observedTemperature = anchor?.temperature
            val baseAnchorTemps = anchor?.let { valuesAt(it.time, times, temps) }
            val anchorElevAdj = ModelBlend.elevationAdjustment(modelElev, coordinate)
            var currentModelTemps = baseAnchorTemps?.mapValues { it.value + anchorElevAdj }
            if (anchor != null && anchor.isHomeStation && observedTemperature != null && currentModelTemps != null && currentModelTemps.isNotEmpty()) {
                val sorted = currentModelTemps.values.sorted()
                val mid = if (sorted.size % 2 == 1) sorted[sorted.size / 2] else (sorted[sorted.size / 2 - 1] + sorted[sorted.size / 2]) / 2
                if (kotlin.math.abs(observedTemperature - mid) > 5.0) {
                    observedTemperature = null
                    currentModelTemps = null
                }
            }

            val out = ModelTemperatures()
            out.region = region
            out.coordinate = coordinate
            out.now = now
            for ((i, t) in times.withIndex()) {
                val lead = (t - now) / 3600
                fun at(s: Map<WeatherModel, List<Double?>>): Map<WeatherModel, Double> {
                    val m = mutableMapOf<WeatherModel, Double>()
                    for ((k, v) in s) v.at(i)?.let { m[k] = it }
                    return m
                }
                val hourTemps = at(temps)
                val hourWind = ModelBlend.blend(at(winds), lead, region, coordinate = coordinate)
                val blendedCloud = at(clouds).takeIf { it.size >= 3 }
                    ?.let { ModelBlend.blend(it, lead, region, coordinate = coordinate) }?.coerceIn(0.0, 100.0)
                val hourCloud = if (blendSky) blendedCloud else null
                val liveShare = ModelBlend.liveShare(lead, observedTemperature, currentModelTemps)
                val mos = ModelBlend.diurnalBias(t, lead, coordinate, hourCloud, hourWind, blendedCloud) * (1 - liveShare)
                val elevShift = ModelBlend.elevationAdjustment(modelElev, coordinate, hourWind)
                val tempAdjust = elevShift - mos
                val correctedTemps = if (tempAdjust == 0.0) hourTemps else hourTemps.mapValues { it.value + tempAdjust }
                val temp = ModelBlend.blend(correctedTemps, lead, region, observedTemperature, currentModelTemps, coordinate,
                    learned = true) ?: continue
                val values = correctedTemps.values.toList()
                val hourPrecip = at(precip).filterKeys { correctedTemps.containsKey(it) }
                val hourSnow = at(snow).filterKeys { correctedTemps.containsKey(it) }
                val hourDew = ModelBlend.blend(at(dews), lead, region, coordinate = coordinate)
                val wet = hourPrecip.count { it.value >= ModelBlend.wetHourMm }
                val snowShare = ModelBlend.precipitationSnowShare(temp, hourPrecip, hourSnow, hourDew)
                out.hourly[t.toLong()] = ModelTemperatures.Hour(
                    temperature = temp,
                    feelsLike = ModelBlend.blend(at(feels), lead, region, observedTemperature, currentModelTemps, coordinate,
                        learned = true),
                    low = values.min(), high = values.max(), count = values.size,
                    wet = wet, freezing = values.count { it <= 0 },
                    precipitation = hourPrecip,
                    type = ModelBlend.precipitationType(temp, hourPrecip, hourSnow, hourDew),
                    precipitationMean = ModelBlend.blendedPrecipitation(hourPrecip, lead, region, coordinate),
                    snowfallMean = ModelBlend.blendedPrecipitation(hourSnow, lead, region, coordinate),
                    snowShare = snowShare,
                    windSpeed = hourWind,
                    windGusts = ModelBlend.blend(at(gusts), lead, region, coordinate = coordinate),
                    dewPoint = hourDew,
                    modelTemperatures = correctedTemps,
                    cloudCover = hourCloud,
                    learnedWetShare = ModelBlend.learnedWetShare(hourPrecip, lead, coordinate),
                )
            }
            return out
        }

        /** Adds two optional amounts; null only when both are missing. */
        fun sum(a: Double?, b: Double?): Double? = if (a == null && b == null) null else (a ?: 0.0) + (b ?: 0.0)

        fun parse(data: ByteArray, fetchedAt: Epoch, coordinate: Coordinate? = null): Forecast {
            val r = parseJson(data)
            val cur = r["current"].obj ?: throw ForecastException("The weather service response was missing current.")
            val temperature = cur["temperature_2m"].numOnly
                ?: throw ForecastException("The weather service response was missing current temperature.")
            val modelElev = r["elevation"].numOnly
            val targetCoord = coordinate ?: Coordinate(r["latitude"].numOnly ?: 0.0, r["longitude"].numOnly ?: 0.0)
            val curWind = cur["wind_speed_10m"].numOnly
            val curIsDay = (cur["is_day"].numOnly?.toInt() ?: 1) == 1
            val curElevShift = ModelBlend.elevationAdjustment(modelElev, targetCoord, curWind, curIsDay)
            val current = CurrentConditions(
                time = cur["time"].numOnly ?: 0.0,
                temperature = temperature + curElevShift,
                feelsLike = (cur["apparent_temperature"].numOnly ?: temperature) + curElevShift,
                feelsLikeKind = FeelsLikeKind.apparent,
                humidity = cur["relative_humidity_2m"].numOnly,
                windSpeed = curWind,
                windDirection = cur["wind_direction_10m"].numOnly,
                precipitation = cur["precipitation"].numOnly,
                condition = WeatherCondition.fromWmo(cur["weather_code"].numOnly?.toInt()),
                isDay = curIsDay,
                pressure = cur["pressure_msl"].numOnly,
                windGusts = cur["wind_gusts_10m"].numOnly,
            )

            var hourly = mutableListOf<HourlyForecast>()
            r["hourly"].obj?.let { h ->
                val time = h["time"].doubles()
                fun f(k: String) = h[k].doubles()
                val temp = f("temperature_2m"); val app = f("apparent_temperature"); val pp = f("precipitation_probability")
                val pr = f("precipitation"); val code = f("weather_code"); val day = f("is_day"); val rh = f("relative_humidity_2m")
                val dew = f("dew_point_2m"); val ws = f("wind_speed_10m"); val wg = f("wind_gusts_10m"); val wd = f("wind_direction_10m")
                val uv = f("uv_index"); val rain = f("rain"); val showers = f("showers"); val snow = f("snowfall")
                val vis = f("visibility"); val press = f("pressure_msl")
                for ((i, t) in time.withIndex()) {
                    val tt = temp.at(i) ?: continue
                    val hrIsDay = (day.at(i)?.toInt() ?: 1) == 1
                    val hrWind = ws.at(i)
                    val hrElevShift = ModelBlend.elevationAdjustment(modelElev, targetCoord, hrWind, hrIsDay)
                    hourly.add(HourlyForecast(
                        time = t ?: continue,
                        temperature = tt + hrElevShift,
                        feelsLike = app.at(i)?.let { it + hrElevShift },
                        precipitationProbability = pp.at(i),
                        precipitation = pr.at(i),
                        condition = WeatherCondition.fromWmo(code.at(i)?.toInt()).ignoringTrace(pp.at(i), pr.at(i)),
                        isDay = hrIsDay,
                        humidity = rh.at(i), dewPoint = dew.at(i), windSpeed = hrWind, windGusts = wg.at(i),
                        windDirection = wd.at(i), uvIndex = uv.at(i), rain = sum(rain.at(i), showers.at(i)),
                        snowfall = SnowWater.fromOpenMeteo(snow.at(i)), visibility = vis.at(i), pressure = press.at(i),
                    ))
                }
            }

            var daily = mutableListOf<DailyForecast>()
            r["daily"].obj?.let { d ->
                val time = d["time"].doubles()
                fun f(k: String) = d[k].doubles()
                val code = f("weather_code"); val hi = f("temperature_2m_max"); val lo = f("temperature_2m_min")
                val ahi = f("apparent_temperature_max"); val alo = f("apparent_temperature_min")
                val pp = f("precipitation_probability_max"); val rs = f("rain_sum"); val ss = f("showers_sum")
                val sn = f("snowfall_sum"); val rise = f("sunrise"); val set = f("sunset"); val uv = f("uv_index_max")
                val ws = f("wind_speed_10m_max"); val wg = f("wind_gusts_10m_max"); val wd = f("wind_direction_10m_dominant")
                val ph = f("precipitation_hours")
                for ((i, t) in time.withIndex()) {
                    val high = hi.at(i) ?: continue
                    val low = lo.at(i) ?: continue
                    val wMax = ws.at(i)
                    val hiShift = ModelBlend.elevationAdjustment(modelElev, targetCoord, wMax, true)
                    val loShift = ModelBlend.elevationAdjustment(modelElev, targetCoord, wMax, false)
                    val rain = sum(rs.at(i), ss.at(i))
                    val snow = SnowWater.fromOpenMeteo(sn.at(i))
                    val total = if (rain == null && snow == null) null else (rain ?: 0.0) + (snow ?: 0.0)
                    daily.add(DailyForecast(
                        date = t ?: continue, high = high + hiShift, low = low + loShift,
                        feelsLikeHigh = ahi.at(i)?.let { it + hiShift }, feelsLikeLow = alo.at(i)?.let { it + loShift },
                        precipitationProbability = pp.at(i),
                        condition = WeatherCondition.fromWmo(code.at(i)?.toInt()).ignoringTrace(pp.at(i), total),
                        rainSum = rain, snowfallSum = snow,
                        sunrise = rise.at(i), sunset = set.at(i), uvIndexMax = uv.at(i),
                        windSpeedMax = ws.at(i), windGustsMax = wg.at(i), windDirectionDominant = wd.at(i),
                        precipitationHours = ph.at(i),
                    ))
                }
            }

            val minutely = mutableListOf<PrecipitationSlot>()
            r["minutely_15"].obj?.let { m ->
                val time = m["time"].doubles()
                val p = m["precipitation"].doubles(); val rain = m["rain"].doubles(); val snow = m["snowfall"].doubles()
                for ((i, t) in time.withIndex()) {
                    val pv = p.at(i) ?: continue
                    minutely.add(PrecipitationSlot(t ?: continue, pv, rain.at(i) ?: 0.0, SnowWater.fromOpenMeteo(snow.at(i) ?: 0.0)))
                }
            }

            // `past_days=1` adds yesterday; keep yesterday's hours apart and drop yesterday's row.
            val tzId = r["timezone"].str ?: java.time.ZoneId.systemDefault().id
            val cal = Cal(tzId)
            val startOfToday = cal.startOfDay(current.time)
            var recentHours: List<HourlyForecast>? = null
            if (hourly.any { it.time < startOfToday }) {
                val startOfTomorrow = cal.addingDays(startOfToday, 1)
                recentHours = hourly.filter { it.time < startOfTomorrow }.map { it.copy() }
                hourly = hourly.filter { it.time >= startOfToday }.toMutableList()
            }
            daily = daily.filter { it.date > startOfToday - 3600 }.toMutableList()

            val forecast = Forecast(
                location = Coordinate(r["latitude"].numOnly ?: 0.0, r["longitude"].numOnly ?: 0.0),
                timeZoneIdentifier = tzId,
                current = current,
                hourly = hourly,
                daily = daily,
                source = "Open-Meteo",
                fetchedAt = fetchedAt,
                minutely = minutely,
                recentHours = recentHours,
            )
            return forecast.withDailyHeadlines().withStandardFeelsLike()
        }
    }
}

/**
 * Swaps in blended temperatures wherever they cover an hour, then recomputes each fully
 * covered day's high and low from those hours.
 */
fun Forecast.applying(temps: OpenMeteoProvider.ModelTemperatures): Forecast {
    val copy = deepCopy()
    copy.hourly = hourly.map { hour ->
        val h = hour.copy()
        temps.hourly[hour.time.toLong()]?.let { t ->
            h.temperature = t.temperature
            h.feelsLike = t.feelsLike ?: h.feelsLike
            h.modelLow = t.low
            h.modelHigh = t.high
            h.modelCount = t.count
            h.modelsWet = t.wet
            h.modelsFreezing = t.freezing
            if (t.precipitation.isNotEmpty()) h.modelPrecipitation = t.precipitation.mapKeys { it.key.raw }
            h.precipitationProbability = ModelBlend.hourlyChance(h.precipitationProbability, t.wet, t.count,
                t.learnedWetShare)
            t.windSpeed?.let { h.windSpeed = max(0.0, it) }
            t.windGusts?.let { h.windGusts = max(h.windSpeed ?: 0.0, it) }
            t.dewPoint?.let { h.dewPoint = min(h.temperature, it) }
            t.precipitationMean?.let { p ->
                val s = SnowWater.fromOpenMeteo(t.snowfallMean ?: 0.0)
                h.precipitation = p
                h.snowfall = s
                h.rain = max(0.0, p - s * 0.7)
            }
            temps.ensembleShares[hour.time.toLong()]?.let { share ->
                val lead = max(0.0, (hour.time - (temps.now ?: hour.time)) / 3600.0)
                if (lead < ModelBlend.ensembleChanceHours) {
                    h.ensembleWetShare = share
                    h.ensembleWeight = ModelBlend.ensembleChanceWeight(lead)
                }
            }
            t.cloudCover?.let { if (h.condition.isDrySky) h.condition = ModelBlend.skyCondition(it) }
            t.type?.let { h.setPrecipitationType(it, t.snowShare) }
            h.promoteLikelyPrecipitation(t.snowShare)
        }
        h
    }
    copy.daily = daily.mapIndexed { index, day ->
        val d = day.copy()
        val dayHours = copy.hoursOn(day)
        val hours = dayHours.filter { temps.hourly.containsKey(it.time.toLong()) }
        if (hours.size >= 20) {
            val totals = mutableMapOf<WeatherModel, Double>()
            val counts = mutableMapOf<WeatherModel, Int>()
            for (h in hours) {
                for ((m, mm) in temps.hourly[h.time.toLong()]?.precipitation ?: emptyMap()) {
                    totals[m] = (totals[m] ?: 0.0) + mm
                    counts[m] = (counts[m] ?: 0) + 1
                }
            }
            val full = totals.filter { counts[it.key] == hours.size }
            d.precipitationProbability = ModelBlend.dailyChance(d.precipitationProbability,
                full.values.count { it >= ModelBlend.wetDayMm }, full.size, index)
        }
        if (hours.size == dayHours.size && hours.size >= 20) {
            d.rainSum = hours.fold(0.0) { a, h -> a + (h.rain ?: 0.0) }
            d.snowfallSum = hours.fold(0.0) { a, h -> a + (h.snowfall ?: 0.0) }
        }
        val spreads = hours.mapNotNull { h -> val hi = h.modelHigh; val lo = h.modelLow; if (hi != null && lo != null) hi - lo else null }
        if (spreads.isNotEmpty()) d.modelSpread = spreads.sum() / spreads.size
        if (hours.size < 18) return@mapIndexed d
        val rawHi = hours.maxOf { it.temperature }
        val rawLo = hours.minOf { it.temperature }
        val byModel = mutableMapOf<WeatherModel, MutableList<Double>>()
        for (h in hours) {
            for ((m, temp) in temps.hourly[h.time.toLong()]?.modelTemperatures ?: emptyMap()) {
                byModel.getOrPut(m) { mutableListOf() }.add(temp)
            }
        }
        val fullModels = byModel.filterValues { it.size == hours.size }
        val coord = temps.coordinate ?: location
        val region = temps.region ?: BlendRegion.at(coord)
        val midLead = (hours[hours.size / 2].time - (temps.now ?: current.time)) / 3600.0
        val modelMax = ModelBlend.blend(fullModels.mapValues { it.value.max() }, midLead, region, coordinate = coord,
            learned = true)
        val modelMin = ModelBlend.blend(fullModels.mapValues { it.value.min() }, midLead, region, coordinate = coord,
            learned = true)
        val highLift = modelMax?.let { max(0.0, it - rawHi) } ?: 0.0
        val lowDrop = modelMin?.let { 0.5 * max(0.0, rawLo - it) } ?: 0.0
        d.phaseHighLift = if (highLift > 0.0) highLift else null
        d.phaseLowDrop = if (lowDrop > 0.0) lowDrop else null
        // How far the models' own highs and lows spread around their middle one (day page range).
        ModelBlend.likelySpread(fullModels.values.map { it.max() })?.let { d.highRangeDown = it.first; d.highRangeUp = it.second }
        ModelBlend.likelySpread(fullModels.values.map { it.min() })?.let { d.lowRangeDown = it.first; d.lowRangeUp = it.second }
        d.high = rawHi + highLift + ModelBlend.highAllowance
        d.low = rawLo - lowDrop - ModelBlend.lowAllowance
        val feels = hours.mapNotNull { it.feelsLike }
        if (feels.size == hours.size) {
            d.feelsLikeHigh = feels.max()
            d.feelsLikeLow = feels.min()
        }
        d
    }
    // "Now" from the same blend as the hourly curve, read at the minute of the current conditions.
    blendedTemperature(temps, current.time)?.let { copy.current.temperature = it }
    val hourStart = (floor(current.time / 3600) * 3600).toLong()
    temps.hourly[hourStart]?.type?.let { copy.current.condition = copy.current.condition.converted(it) }
    copy.extremesIncludePeak = true
    return copy.withDailyHeadlines().withStandardFeelsLike()
}

/** The blended temperature at `time`, read between the two hours around it. */
fun blendedTemperature(temps: OpenMeteoProvider.ModelTemperatures, time: Epoch): Double? {
    val start = (floor(time / 3600) * 3600).toLong()
    val a = temps.hourly[start]?.temperature ?: return null
    val f = (time - start) / 3600
    if (f <= 0) return a
    val b = temps.hourly[start + 3600]?.temperature ?: return null
    return a + (b - a) * f
}

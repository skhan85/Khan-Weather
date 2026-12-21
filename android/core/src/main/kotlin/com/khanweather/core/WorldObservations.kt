package com.khanweather.core

import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlin.math.abs
import kotlin.math.max

/** Rough boxes to decide which national services to ask. */
object Region {
    fun inUS(c: Coordinate): Boolean =
        (c.latitude in 24.0..50.0 && c.longitude in -125.0..-66.0) ||
            (c.latitude in 51.0..72.0 && c.longitude in -170.0..-129.0) ||
            (c.latitude in 18.0..23.0 && c.longitude in -161.0..-154.0)

    fun inGermany(c: Coordinate): Boolean = c.latitude in 47.2..55.1 && c.longitude in 5.8..15.1
    fun inCanada(c: Coordinate): Boolean = c.latitude in 41.6..84.0 && c.longitude in -141.0..-52.0
    fun inEuropeNational(c: Coordinate): Boolean =
        (c.latitude in 45.7..70.1 && c.longitude in 2.5..31.6 && !inGermany(c)) ||
            (c.latitude in 51.3..55.5 && c.longitude in -10.7..-5.9)
    fun inJapan(c: Coordinate): Boolean = c.latitude in 24.0..46.0 && c.longitude in 122.0..146.0
    fun inAustralia(c: Coordinate): Boolean = c.latitude in -44.0..-10.0 && c.longitude in 112.0..154.0
    fun inSingapore(c: Coordinate): Boolean = c.latitude in 1.15..1.50 && c.longitude in 103.6..104.1
    fun inRelayOfficial(c: Coordinate): Boolean = inEuropeNational(c) || inJapan(c) || inAustralia(c) || inSingapore(c)
}

/** Netatmo personal weather stations, served by the family relay (it holds the Netatmo key). */
class NetatmoRelayProvider(
    private val baseURL: String = defaultBaseURL,
    private val loader: HttpLoader = defaultLoader,
) : ObservationProvider {
    val radiusKm = 8.0
    val maxAge = 3600.0

    /**
     * The first call after the app has been closed a while can come back empty (the relay errors, or
     * hands back readings too old to use while it fetches new ones), and the app then fell back to the
     * official station 8 km away for that whole load. One quick second try fixes that; it isn't made
     * when the relay answered with fresh data and there are simply no stations near.
     */
    override suspend fun observation(near: Coordinate): Observation? = observationAndGauges(near).first

    suspend fun observationAndGauges(near: Coordinate): Pair<Observation?, Triple<Int, Double, List<GaugeReading>>?> {
        val url = buildUrl(baseURL, "lat" to fmt("%.4f", near.latitude), "lon" to fmt("%.4f", near.longitude))
        try {
            val data = loader.get(url, null, (firstTimeout * 1000).toInt())
            val now = nowEpoch()
            val o = parse(data, near, now, radiusKm, maxAge)
            val g = if (o == null) parseGauges(data, near, now, radiusKm, maxAge) else null
            if (o != null || g != null || !hasOnlyStaleStations(data, near, now, radiusKm, maxAge)) return o to g
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            // One retry below.
        }
        kotlinx.coroutines.delay((retryDelay * 1000).toLong())
        val data = loader.get(url, null, (retryTimeout * 1000).toInt())
        val now = nowEpoch()
        val o = parse(data, near, now, radiusKm, maxAge)
        val g = if (o == null) parseGauges(data, near, now, radiusKm, maxAge) else null
        return o to g
    }

    companion object {
        const val defaultBaseURL = "https://weather-relay.khanofmilton.ca/v1/netatmo"
        const val fillRadiusKm = 10.0
        const val outlierLimit = 2.5
        const val warmOutlierLimit = 1.8
        /**
         * First ask gets firstTimeout, the retry what's left of homeDeadline. A slow first answer (6 s)
         * plus a 1.5 s pause used to blow the 7 s budget, so the app showed the official station
         * though the relay answered (5 Dec, 8:45 pm, Milton). Same as NetatmoRelay.swift.
         */
        const val retryDelay = 0.5
        const val firstTimeout = 4.5
        const val retryTimeout = 2.0

        /** True when the relay listed stations within the radius but every one was too old to use. */
        fun hasOnlyStaleStations(data: ByteArray, near: Coordinate, now: Epoch, radiusKm: Double, maxAge: Double): Boolean {
            val stations = runCatching { parseJson(data)["stations"].arr }.getOrNull() ?: return false
            val close = stations.filter { s ->
                val lat = s["lat"].numOnly
                val lon = s["lon"].numOnly
                s["temperature"].numOnly != null && lat != null && lon != null &&
                    distanceKm(near, Coordinate(lat, lon)) <= radiusKm
            }
            return close.isNotEmpty() && close.all { s -> s["observed"].numOnly?.let { now - it >= maxAge } ?: true }
        }

        private class S(val temperature: Double?, val humidity: Double?, val city: String?, val rain: Double?,
                        val wind: Double?, val angle: Double?, val gust: Double?)

        /** Rain gauges from fresh nearby stations even when their temperatures were vetoed by the relay. */
        fun parseGauges(data: ByteArray, near: Coordinate, now: Epoch, radiusKm: Double, maxAge: Double): Triple<Int, Double, List<GaugeReading>>? {
            val stations = runCatching { parseJson(data)["stations"].arr }.getOrNull() ?: return null
            val readings = stations.mapNotNull { s ->
                val rain = s["rain_60min"].numOnly ?: return@mapNotNull null
                val t = s["observed"].numOnly ?: return@mapNotNull null
                val lat = s["lat"].numOnly ?: return@mapNotNull null
                val lon = s["lon"].numOnly ?: return@mapNotNull null
                val d = distanceKm(near, Coordinate(lat, lon))
                if (d > radiusKm || now - t >= maxAge) null else GaugeReading(gaugeName(s["city"].str), d, rain, t)
            }.sortedBy { it.distanceKm }
            val peak = readings.maxOfOrNull { it.mm } ?: return null
            return Triple(readings.size, peak, readings)
        }

        /** "Home station in Milton". */
        fun gaugeName(city: String?): String = "Home station" + (city?.let { " in $it" } ?: "")

        /** Median of the (up to) three nearest fresh stations. */
        fun parse(data: ByteArray, near: Coordinate, now: Epoch, radiusKm: Double, maxAge: Double): Observation? {
            val stations = parseJson(data)["stations"].arr ?: throw ForecastException("missing stations")
            val all = stations.mapNotNull { s ->
                val temperature = s["temperature"].numOnly ?: return@mapNotNull null
                val t = s["observed"].numOnly ?: return@mapNotNull null
                val lat = s["lat"].numOnly ?: return@mapNotNull null
                val lon = s["lon"].numOnly ?: return@mapNotNull null
                val d = distanceKm(near, Coordinate(lat, lon))
                if (d > max(radiusKm, fillRadiusKm) || now - t >= maxAge) return@mapNotNull null
                Triple(S(temperature, s["humidity"].numOnly, s["city"].str, s["rain_60min"].numOnly,
                    s["wind_strength"].numOnly, s["wind_angle"].numOnly, s["gust_strength"].numOnly), d, t)
            }.sortedBy { it.second }
            val within = all.filter { it.second <= radiusKm }
            if (within.isEmpty()) return null
            val fresh = if (within.size >= 3) within else all.take(3)
            var agreeing = fresh
            if (fresh.size >= 3) {
                val mid = median(fresh.mapNotNull { it.first.temperature })
                if (mid != null) agreeing = fresh.filter {
                    val t = it.first.temperature ?: mid
                    (t - mid) <= warmOutlierLimit && (mid - t) <= outlierLimit
                }
            }
            val nearest = agreeing.take(3)
            val first = nearest.firstOrNull() ?: return null
            val temperature = median(nearest.mapNotNull { it.first.temperature })!!
            val wind = fresh.firstOrNull { it.first.wind != null }?.first
            val name = if (nearest.size == 1) "Netatmo station" else "${nearest.size} Netatmo stations"
            val gauges = within.mapNotNull { it.first.rain }
            val sortedTimes = nearest.map { it.third }.sorted()
            val medianTime = sortedTimes[sortedTimes.size / 2]
            return Observation(
                stationName = name + (first.first.city?.let { " in $it" } ?: ""),
                observedAt = medianTime,
                temperature = (temperature * 10).rnd() / 10,
                humidity = median(nearest.mapNotNull { it.first.humidity }),
                windSpeed = wind?.wind, windDirection = wind?.angle, windGusts = wind?.gust,
                distanceKm = first.second,
                farthestKm = if (nearest.size > 1) nearest.last().second else null,
                dataProvider = "NETATMO",
                // Preserve all nearby fresh readings (including shaded ones) for downstream model/official checks.
                stationTemperatures = fresh.take(8).mapNotNull { it.first.temperature },
                rainGauges = if (gauges.isEmpty()) null else gauges.size,
                rainLastHourMm = gauges.maxOrNull(),
                rainGaugeReadings = within.mapNotNull { item ->
                    item.first.rain?.let { GaugeReading(gaugeName(item.first.city), item.second, it, item.third) }
                }.ifEmpty { null },
            )
        }
    }
}

/** Official observations for the sky, with nearby Netatmo stations for temperature and humidity. */
/** The last home-station reading per spot, so a slow or failed relay answer doesn't flip "now". */
object HomeStationMemory {
    /** Readings older than this (by the stations' own time) aren't reused. */
    const val maxAge = 15.0 * 60
    /** Only for the same neighbourhood. */
    const val maxKm = 2.0
    private val entries = mutableListOf<Pair<Coordinate, Observation>>()

    @Synchronized fun remember(o: Observation, near: Coordinate) {
        entries.removeAll { distanceKm(it.first, near) <= maxKm }
        entries.add(near to o.copy())
        while (entries.size > 20) entries.removeAt(0)
    }

    @Synchronized fun recent(near: Coordinate, now: Epoch = nowEpoch()): Observation? =
        entries.lastOrNull { distanceKm(it.first, near) <= maxKm && now - it.second.observedAt < maxAge }
            ?.second?.copy()

    @Synchronized fun clear() = entries.clear()
}

class HyperlocalObservationProvider(
    private val official: ObservationProvider = WorldObservationProvider(),
    private val netatmo: ObservationProvider = NetatmoRelayProvider(),
) : ObservationProvider {
    override suspend fun observation(near: Coordinate): Observation? = coroutineScope {
        // Cap official stations at officialDeadline, so a slow ECCC/METAR lookup never stalls
        // local PWS + radar updates for the full 7s.
        val a = async { kotlinx.coroutines.withTimeoutOrNull((officialDeadline * 1000).toLong()) { safely { official.observation(near) } } }
        // Home stations get a little under the app's wait, so a slow relay still leaves the official reading.
        if (netatmo is NetatmoRelayProvider) {
            val b = async { kotlinx.coroutines.withTimeoutOrNull((homeDeadline * 1000).toLong()) { safely { netatmo.observationAndGauges(near) } } }
            val base = a.await()
            val res = b.await() ?: (null to null)
            val local = res.first
            if (local != null) {
                HomeStationMemory.remember(local, near)
                return@coroutineScope merge(base, local)
            }
            // Relay slow or erroring: the last home-station reading for this spot, while fresh,
            // beats jumping to an official station kilometres away.
            if (res.second == null) HomeStationMemory.recent(near)?.let { return@coroutineScope merge(base, it) }
            val gauges = res.second
            if (base != null && gauges != null) return@coroutineScope mergeGauges(base, gauges)
            return@coroutineScope base
        }
        val b = async { kotlinx.coroutines.withTimeoutOrNull((homeDeadline * 1000).toLong()) { safely { netatmo.observation(near) } } }
        val base = a.await()
        val local = b.await() ?: return@coroutineScope base
        merge(base, local)
    }

    companion object {
        const val officialLimit = 2.0
        /** Past this gap from an official local station, the models decide who is right (`Forecast.tieBroken`). */
        const val tieBreakGap = 1.5
        /** Three or more home stations within this many degrees of each other agree on the reading here. */
        const val closeGroupSpread = 1.5
        /** An official station farther than this loses the tie to a close group of home stations. */
        const val officialFarKm = 5.0

        fun isCloseGroup(temps: List<Double>?): Boolean {
            if (temps == null || temps.size < 3) return false
            return temps.max() - temps.min() <= closeGroupSpread
        }
        const val homeDeadline = 7.0
        const val officialDeadline = 3.0

        fun mergeGauges(base: Observation, gauges: Triple<Int, Double, List<GaugeReading>>): Observation {
            return if (base.rainLastHourMm == null || gauges.first >= 2 || (base.distanceKm ?: 0.0) > 5.0) {
                base.copy(rainGauges = gauges.first, rainLastHourMm = gauges.second, rainGaugeReadings = gauges.third)
            } else {
                base
            }
        }

        fun merge(base: Observation?, netatmo: Observation): Observation {
            val local = netatmo.copy()
            val temps = (local.stationTemperatures ?: emptyList()).sorted()
            val tightCluster = temps.size >= 3 &&
                (temps.last() - temps.first()) <= 2.5 &&
                (0..temps.size - 3).any { temps[it + 2] - temps[it] <= 1.0 }
            val limit = if (base?.dataProvider == "ON-MTO") {
                if (tightCluster && (base.distanceKm ?: 0.0) > 5.0) 4.5 else 3.0
            } else officialLimit
            if (base != null && (base.distanceKm ?: 0.0) <= 10.0 && abs(base.temperature - local.temperature) > limit &&
                base.observedAt - local.observedAt > -3600) {
                val agreeing = (local.stationTemperatures ?: emptyList()).filter { abs(it - base.temperature) <= limit }
                if (agreeing.isEmpty()) return base
                val v = agreeing.take(3).sorted()
                val mid = if (v.size % 2 == 1) v[v.size / 2] else (v[v.size / 2 - 1] + v[v.size / 2]) / 2
                local.temperature = (mid * 10).rnd() / 10
                local.stationTemperatures = agreeing
                // Which stations are left isn't known by distance any more.
                local.farthestKm = null
                val i = local.stationName.indexOf(" in ")
                val place = if (i >= 0) local.stationName.substring(i) else ""
                local.stationName = (if (v.size == 1) "Netatmo station" else "${v.size} Netatmo stations") + place
            }
            val disagrees = base != null && (base.distanceKm ?: 0.0) <= 10.0 && abs(base.temperature - local.temperature) > tieBreakGap
            val merged = local.copy(
                officialTemperature = if (disagrees) base!!.temperature else null,
                officialStationName = if (disagrees) base!!.stationName else null,
                officialDistanceKm = if (disagrees) base!!.distanceKm else null,
                officialProvider = if (disagrees) base!!.dataProvider else null,
                condition = base?.condition, conditionText = base?.conditionText,
                skyStationName = base?.stationName, skyDataProvider = base?.dataProvider, skyDistanceKm = base?.distanceKm,
                nearbyDrizzleStation = base?.nearbyDrizzleStation, nearbyDrizzleKm = base?.nearbyDrizzleKm,
                nearbyWetStations = base?.nearbyWetStations, nearbyWetKm = base?.nearbyWetKm,
                nearbySnowStations = base?.nearbySnowStations,
                stationReports = base?.stationReports,
            )
            if (base != null && base.isLocal && base.windSpeed != null) {

                merged.windSpeed = base.windSpeed

                merged.windDirection = base.windDirection ?: merged.windDirection

                merged.windGusts = base.windGusts ?: merged.windGusts

            }
            return merged
        }
    }
}

/** US National Weather Service observations. */
class NWSObservationProvider(private val loader: HttpLoader = defaultLoader) : ObservationProvider {
    override suspend fun observation(near: Coordinate): Observation? {
        if (!Region.inUS(near)) return null
        val c = near.rounded
        val points = parseJson(loader.fetch("https://api.weather.gov/points/${dstr(c.latitude)},${dstr(c.longitude)}", "application/geo+json"))
        val stationsURL = points["properties"]["observationStations"].str ?: return null
        val features = parseJson(loader.fetch(stationsURL, "application/geo+json"))["features"].arr ?: return null
        val stations = features.mapNotNull { f ->
            val g = f["geometry"]["coordinates"].arr ?: return@mapNotNull null
            if (g.size < 2) return@mapNotNull null
            val lat = g[1].numOnly ?: return@mapNotNull null
            val lon = g[0].numOnly ?: return@mapNotNull null
            val d = distanceKm(near, Coordinate(lat, lon))
            val id = f["properties"]["stationIdentifier"].str ?: return@mapNotNull null
            if (d <= 40) Pair(Triple(id, f["properties"]["name"].str ?: id, d), Coordinate(lat, lon)) else null
        }.sortedBy { it.first.third }
        for ((s, at) in stations.take(3)) {
            val (id, name, d) = s
            val data = safely { loader.fetch("https://api.weather.gov/stations/$id/observations/latest", "application/geo+json") } ?: continue
            val o = safely { parseObservation(data, name, d, nowEpoch()) } ?: continue
            return o.copy(stationCoordinate = at)
        }
        return null
    }

    companion object {
        fun parseObservation(data: ByteArray, name: String, distance: Double, now: Epoch): Observation? {
            val p = parseJson(data)["properties"]
            val t = p["temperature"]["value"].numOnly ?: return null
            val time = p["timestamp"].str?.let { parseIsoDate(it) } ?: return null
            if (now - time >= 2 * 3600) return null
            var humidity = p["relativeHumidity"]["value"].numOnly
            if (humidity == null) p["dewpoint"]["value"].numOnly?.let { humidity = FeelsLike.relativeHumidity(t, it) }
            val text = p["textDescription"].str
            return Observation(name, time, t, humidity = humidity, windSpeed = p["windSpeed"]["value"].numOnly,
                windDirection = p["windDirection"]["value"].numOnly, condition = WeatherCondition.fromText(text),
                conditionText = if (text.isNullOrEmpty()) null else text, distanceKm = distance, dataProvider = "NWS")
        }
    }
}

/** Germany's DWD via Bright Sky. */
class BrightSkyProvider(private val loader: HttpLoader = defaultLoader) : ObservationProvider {
    override suspend fun observation(near: Coordinate): Observation? {
        if (!Region.inGermany(near)) return null
        val c = near.rounded
        val r = parseJson(loader.fetch("https://api.brightsky.dev/current_weather?lat=${dstr(c.latitude)}&lon=${dstr(c.longitude)}"))
        val w = r["weather"]
        val t = w["temperature"].numOnly ?: return null
        val time = w["timestamp"].str?.let { parseIsoDate(it) } ?: return null
        if (nowEpoch() - time >= 2 * 3600) return null
        val sources = r["sources"].arr
        val sid = w["source_id"].numOnly
        val source = sources?.firstOrNull { it["id"].numOnly == sid } ?: sources?.firstOrNull()
        val condition = when (w["condition"].str) {
            "rain" -> WeatherCondition.rain
            "sleet", "snow", "hail" -> WeatherCondition.snow
            "thunderstorm" -> WeatherCondition.thunderstorm
            "fog" -> WeatherCondition.fog
            else -> when (w["icon"].str) {
                "clear-day", "clear-night" -> WeatherCondition.clear
                "partly-cloudy-day", "partly-cloudy-night" -> WeatherCondition.partlyCloudy
                "cloudy" -> WeatherCondition.overcast
                else -> null
            }
        }
        return Observation(source["station_name"].str ?: "DWD station", time, t, humidity = w["relative_humidity"].numOnly,
            windSpeed = w["wind_speed_10"].numOnly, windDirection = w["wind_direction_10"].numOnly, condition = condition,
            distanceKm = source["distance"].numOnly?.let { it / 1000 }, dataProvider = "DWD",
            stationCoordinate = source["lat"].numOnly?.let { la -> source["lon"].numOnly?.let { lo -> Coordinate(la, lo) } })
    }
}

/** Airport METARs worldwide (NOAA Aviation Weather Center). */
class METARProvider(private val loader: HttpLoader = defaultLoader) : ObservationProvider {
    data class SkyFallback(
        val condition: WeatherCondition,
        val conditionText: String?,
        val stationName: String,
        val distanceKm: Double,
        val observedAt: Epoch,
    )

    override suspend fun observation(near: Coordinate): Observation? = observationAndSky(near).first

    suspend fun observationAndSky(near: Coordinate): Pair<Observation?, SkyFallback?> {
        val c = near.rounded
        val d = 0.75
        val bbox = ECCC.bbox(c.latitude - d, c.longitude - d * 1.5, c.latitude + d, c.longitude + d * 1.5)
        val data = loader.fetch("https://aviationweather.gov/api/data/metar?bbox=$bbox&format=json")
        val now = nowEpoch()
        val obs = parse(data, near, now, maxDistanceKm = Observation.neighbourMaxKm)
        val sky = if (obs?.condition == null) parseSkyFallback(data, near, now) else null
        return obs to sky
    }

    companion object {
    fun parseSkyFallback(
        data: ByteArray,
        near: Coordinate,
        now: Epoch,
        minDistanceKm: Double = 40.0,
        maxDistanceKm: Double = Observation.skyFallbackMaxKm,
    ): SkyFallback? {
        val list = parseJson(data).arr ?: return null
        val best = list.mapNotNull { m ->
            val lat = m["lat"].numOnly ?: return@mapNotNull null
            val lon = m["lon"].numOnly ?: return@mapNotNull null
            val t = m["obsTime"].numOnly ?: return@mapNotNull null
            val dist = distanceKm(near, Coordinate(lat, lon))
            if (dist <= minDistanceKm || dist > maxDistanceKm || now - t >= 3 * 3600) return@mapNotNull null
            val cond = WeatherCondition.fromMetar(m["wxString"].str, m["cover"].str) ?: return@mapNotNull null
            if (cond != WeatherCondition.thunderstorm && cond != WeatherCondition.thunderstormHail &&
                cond != WeatherCondition.freezingRain && cond != WeatherCondition.freezingDrizzle) return@mapNotNull null
            Triple(m, dist, cond to t)
        }.minByOrNull { it.second } ?: return null
        val (m, dist, pair) = best
        val name = (m["name"].str ?: m["icaoId"].str ?: "Airport").split(",").first()
        return SkyFallback(pair.first, m["wxString"].str, name, dist, pair.second)
    }

    fun parse(data: ByteArray, near: Coordinate, now: Epoch, maxDistanceKm: Double = 40.0): Observation? {
        val list = parseJson(data).arr ?: return null
        val candidates = list.mapNotNull { m ->
            val lat = m["lat"].numOnly ?: return@mapNotNull null
            val lon = m["lon"].numOnly ?: return@mapNotNull null
            m["temp"].numOnly ?: return@mapNotNull null
            val t = m["obsTime"].numOnly ?: return@mapNotNull null
            val dist = distanceKm(near, Coordinate(lat, lon))
            if (dist > maxDistanceKm || now - t >= 3 * 3600) return@mapNotNull null
            Triple(m, dist, t)
        }.sortedBy { it.second }
        val (m, distance, time) = candidates.firstOrNull() ?: return null
        val temp = m["temp"].numOnly!!
        val name = (m["name"].str ?: m["icaoId"].str ?: "Airport").split(",").first()
        var o = Observation(name, time, temp, humidity = m["dewp"].numOnly?.let { FeelsLike.relativeHumidity(temp, it) },
            windSpeed = m["wspd"].numOnly?.let { it * 1.852 }, windDirection = m["wdir"].num,
            condition = WeatherCondition.fromMetar(m["wxString"].str, m["cover"].str), distanceKm = distance, dataProvider = "METAR",
            stationCoordinate = Coordinate(m["lat"].numOnly!!, m["lon"].numOnly!!))
        if (!o.isLocal) {
            val neighbours = candidates.take(3).mapNotNull { (item, dist, t) ->
                val lat = item["lat"].numOnly ?: return@mapNotNull null
                val lon = item["lon"].numOnly ?: return@mapNotNull null
                val tempI = item["temp"].numOnly ?: return@mapNotNull null
                if (dist <= Observation.localRadiusKm || dist > Observation.neighbourMaxKm) return@mapNotNull null
                val nName = (item["name"].str ?: item["icaoId"].str ?: "Airport").split(",").first()
                NeighbourReading(nName, t, tempI, dist, Coordinate(lat, lon))
            }
            if (neighbours.size >= 2) o = o.copy(neighbourReadings = neighbours)
        }
        // The other airports within reach: drizzle or rain at two of them is widespread light rain.
        val others = list.mapNotNull { x ->
            if (x["icaoId"].str == m["icaoId"].str) return@mapNotNull null
            val lat = x["lat"].numOnly ?: return@mapNotNull null
            val lon = x["lon"].numOnly ?: return@mapNotNull null
            val t = x["obsTime"].numOnly ?: return@mapNotNull null
            val dist = distanceKm(near, Coordinate(lat, lon))
            if (dist > 40 || now - t >= 3 * 3600) return@mapNotNull null
            Triple(x, dist, t)
        }.sortedBy { it.second }
        for ((x, dist, t) in others) {
            val n = (x["name"].str ?: x["icaoId"].str ?: "Airport").split(",").first()
            val cond = WeatherCondition.fromMetar(x["wxString"].str, x["cover"].str)
            o.noteDrizzle(n, dist, cond, t, now)
            if (o.condition == null && cond != null) {
                o = o.copy(
                    condition = cond,
                    conditionText = x["wxString"].str,
                    skyStationName = n,
                    skyDataProvider = "METAR",
                    skyDistanceKm = dist,
                )
            }
        }
        return o
    }
    }
}

/** European national weather services served by the relay (MeteoSwiss, GeoSphere, SMHI, FMI, IMGW). */
class RelayOfficialProvider(
    private val baseURL: String = "https://weather-relay.khanofmilton.ca/v1/obs",
    private val loader: HttpLoader = defaultLoader,
) : ObservationProvider {
    override suspend fun observation(near: Coordinate): Observation? {
        if (!Region.inRelayOfficial(near)) return null
        val url = buildUrl(baseURL, "lat" to fmt("%.3f", near.latitude), "lon" to fmt("%.3f", near.longitude))
        return parse(loader.fetch(url, timeoutSeconds = 4))
    }

    companion object {
        fun parse(data: ByteArray): Observation? {
            val s = parseJson(data)["station"].obj ?: return null
            val name = s["name"].str ?: return null
            val obs = s["observed"].numOnly ?: return null
            val temp = s["temperature"].numOnly ?: return null
            return Observation(
                stationName = name,
                observedAt = obs,
                temperature = temp,
                humidity = s["humidity"].numOnly,
                windSpeed = s["wind_kmh"].numOnly,
                windDirection = s["wind_dir"].numOnly,
                windGusts = s["gust_kmh"].numOnly,
                distanceKm = s["distance_km"].numOnly,
                dataProvider = s["provider"].str ?: "Europe",
            )
        }
    }
}

/** Picks the right national services for the spot, falling back to the nearest airport anywhere. */
class WorldObservationProvider(
    private val canada: ObservationProvider = CanadaObservationProvider(),
    private val us: ObservationProvider = NWSObservationProvider(),
    private val germany: ObservationProvider = BrightSkyProvider(),
    private val europeNational: ObservationProvider = RelayOfficialProvider(),
    private val airports: ObservationProvider = METARProvider(),
    /** The blend's temperature at a station's own spot and time (null when unavailable). */
    private val modelAtStation: suspend (Coordinate, Epoch) -> Double? = { at, time ->
        OpenMeteoProvider().blendedTemperatureAtStation(at, time)
    },
) : ObservationProvider {
    companion object { const val airportDeadline = 5.0 }

    override suspend fun observation(near: Coordinate): Observation? = coroutineScope {
        val o = nearest(near) ?: return@coroutineScope null
        // For a station too far to stand in for the spot, what the blend says at the station
        // itself, so `Forecast.applying` can carry part of the models' error there to the spot.
        if (o.isLocal || (o.distanceKm ?: Double.POSITIVE_INFINITY) > Observation.neighbourMaxKm) return@coroutineScope o
        val readings = o.neighbourReadings
        if (!readings.isNullOrEmpty()) {
            val filled = deadline(3.0) {
                coroutineScope {
                    readings.take(3).map { r ->
                        async { r.copy(modelAtStation = r.modelAtStation ?: modelAtStation(r.coordinate, r.observedAt)) }
                    }.map { it.await() }
                }
            }
            if (filled != null) {
                return@coroutineScope o.copy(
                    neighbourReadings = filled,
                    modelAtStation = o.modelAtStation ?: filled.firstOrNull()?.modelAtStation,
                )
            }
        }
        val at = o.stationCoordinate
        if (at == null || o.modelAtStation != null) return@coroutineScope o
        o.copy(modelAtStation = deadline(3.0) { modelAtStation(at, o.observedAt) })
    }

    private suspend fun nearest(near: Coordinate): Observation? = coroutineScope {
        if (Region.inCanada(near)) {
            // The nearest airport too, only for drizzle (Hamilton's "DZ" is the best ground truth nearby).
            val metar = async { deadline(airportDeadline) { airports.observation(near) } }
            val o = safely { canada.observation(near) }
            if (o != null) {
                metar.await()?.let { m ->
                    o.noteDrizzle(m.stationName, m.distanceKm, m.condition, m.observedAt)
                    o.mergeNearbyReports(m)
                }
                return@coroutineScope o
            }
            metar.cancel()
        }
        val a = async { safely { us.observation(near) } }
        val b = async { safely { germany.observation(near) } }
        val c = async { safely { europeNational.observation(near) } }
        val d = async {
            if (airports is METARProvider) safely { airports.observationAndSky(near) } ?: (null to null)
            else safely { airports.observation(near) } to null
        }
        val (sky, skyFallback) = d.await()
        val best = listOfNotNull(a.await(), b.await(), c.await(), sky).minByOrNull { it.distanceKm ?: Double.POSITIVE_INFINITY }
            ?: return@coroutineScope null
        if (sky != null && sky.stationName != best.stationName) {
            best.noteDrizzle(sky.stationName, sky.distanceKm, sky.condition, sky.observedAt)
        }
        best.mergeNearbyReports(sky)
        if (best.condition == null && sky?.condition != null) {
            best.copy(
                condition = sky.condition,
                conditionText = sky.conditionText,
                skyStationName = sky.stationName,
                skyDataProvider = sky.dataProvider,
                skyDistanceKm = sky.distanceKm,
            )
        } else if (best.condition == null && skyFallback != null) {
            best.copy(
                condition = skyFallback.condition,
                conditionText = skyFallback.conditionText,
                skyStationName = skyFallback.stationName,
                skyDataProvider = "METAR",
                skyDistanceKm = skyFallback.distanceKm,
            )
        } else best
    }
}

object ObservationSource {
    /** On unless turned off, in the app and the widget alike. */
    const val hyperlocalDefault = true

    fun provider(hyperlocal: Boolean): ObservationProvider =
        if (hyperlocal) HyperlocalObservationProvider() else WorldObservationProvider()
}

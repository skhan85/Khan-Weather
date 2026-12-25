package com.khanweather.core

import kotlinx.serialization.Serializable

/** One home rain gauge's last hour, kept so the Stations list can show each one (iOS `GaugeReading`). */
@Serializable
data class GaugeReading(
    /** "Home station in Milton". */
    val name: String,
    val distanceKm: Double,
    /** Rain caught in the last hour, mm. */
    val mm: Double,
    val observedAt: Epoch,
)

/** A station or airport within `Observation.drizzleReachKm` reporting rain, drizzle or snow (iOS `StationReport`). */
@Serializable
data class StationReport(
    /** Plain name, the same as in `nearbyWetStations` ("Burlington Pier"). */
    val name: String,
    val distanceKm: Double,
    val condition: WeatherCondition,
    val observedAt: Epoch? = null,
)

/** One line in the list behind a box under Next 2 hours (tap Models or Stations). */
data class NowcastSourceRow(
    val id: String,
    /** "European (ECMWF)", "Home station in Milton", "Burlington Pier". */
    val title: String,
    /** "Rain from 4:00 pm", "Dry", "Light rain". */
    val value: String,
    /** "1.2 mm over the 2 hours", "3 km away, 3:21 pm". */
    val detail: String?,
    val wet: Boolean,
    /** Says the same as the card's headline (wet or dry), and counts toward it. */
    val agrees: Boolean,
    /** Counts toward the headline. A rain report over 10 km away doesn't while the gauges here are dry. */
    val counted: Boolean = true,
    /** Why it differs from the headline or doesn't count. */
    val note: String? = null,
)

/** The list behind the Models or Stations box: a summary line, one row per source, and how it's read. */
data class NowcastSourceList(
    val title: String,
    val summary: String,
    val rows: List<NowcastSourceRow>,
    val footnote: String?,
)

const val nowcastDiffersNote = "Differs from the line above"

/** "European (ECMWF)" for "ecmwf_ifs025". */
fun nowcastModelName(raw: String): String = WeatherModel.entries.firstOrNull { it.raw == raw }?.displayName ?: raw

/** A model's share of the blend here, for the Models list. Same as iOS `Forecast.modelTrust`. */
data class NowcastModelTrust(val rain: Double, val temperature: Double?) {
    /** "Trusted 14% for rain, 13% for temperature". */
    val text: String
        get() {
            fun pct(v: Double): String {
                val p = Math.round(v * 100).toInt()
                return if (p == 0 && v > 0) "under 1%" else "$p%"
            }
            val r = "Trusted ${pct(rain)} for rain"
            val t = temperature ?: return r
            return if (t > 0) "$r, ${pct(t)} for temperature" else "$r, not for temperature"
        }
}

/**
 * Each model's share of the blend here: of the rain amount (`ModelBlend.precipitationWeight`), and
 * of the temperature 6 hours out, the first hour the live station re-weighting no longer touches
 * (`ModelBlend.weight`, with what it has learned at this place). Temperature is null where the app
 * keeps best match's temperatures.
 */
fun nowcastModelTrust(raws: List<String>, region: BlendRegion, coordinate: Coordinate): Map<String, NowcastModelTrust> {
    val models = raws.mapNotNull { raw -> WeatherModel.entries.firstOrNull { it.raw == raw }?.let { raw to it } }
    val rain = models.map { ModelBlend.precipitationWeight(it.second) }
    val rainTotal = rain.sum()
    val temp = models.map { ModelBlend.weight(it.second, ModelBlend.liveWeightHours, region, coordinate, learned = true) }
    val tempTotal = temp.sum()
    return models.mapIndexed { i, (raw, _) ->
        raw to NowcastModelTrust(
            if (rainTotal > 0) rain[i] / rainTotal else 0.0,
            if (region.useBlend && tempTotal > 0) temp[i] / tempTotal else null,
        )
    }.toMap()
}

/** How fine a model's grid is at a spot, for the Models list. Same as iOS `Forecast.modelGrid`. */
data class NowcastModelGrid(val local: Boolean, val km: Double, val text: String)

/**
 * Local models (3 km or less here) see a single shower; global ones average it over 9 to 25 km.
 * Open-Meteo's GEM and GFS "seamless" runs are the 2.5 km HRDPS and 3 km HRRR/RRFS for the first
 * hours in North America.
 * `km` orders the list; the seamless runs sort just after the full-time local models.
 */
fun nowcastModelGrid(raw: String, region: BlendRegion): NowcastModelGrid? {
    val northAmerica = region.id.startsWith("na_")
    val europe = region.id.startsWith("europe")
    fun local(km: Double, text: String) = NowcastModelGrid(true, km, "Local, $text grid")
    fun global(km: Double, text: String) = NowcastModelGrid(false, km, "Global, $text grid")
    fun mixed(km: Double, text: String) = NowcastModelGrid(false, km, "$text grid")
    return when (raw) {
        "gem_hrdps_continental" -> local(2.5, "2.5 km")
        "gfs_hrrr" -> local(3.0, "3 km")
        "ncep_nbm_conus" -> local(2.5, "2.5 km")
        "gem_seamless" -> if (northAmerica) NowcastModelGrid(true, 2.6, "Local, 2.5 km grid for the first 2 days") else global(15.0, "15 km")
        "gfs_seamless" -> if (northAmerica) NowcastModelGrid(true, 3.1, "Local, 3 km grid in the first hours") else global(13.0, "13 km")
        "ecmwf_ifs" -> global(9.0, "9 km")
        "ecmwf_ifs025", "ecmwf_aifs025_single", "ncep_aigfs025" -> global(25.0, "25 km")
        "ukmo_seamless" -> if (europe) mixed(10.0, "2 km over the UK, 10 km") else global(10.0, "10 km")
        "icon_seamless" -> if (europe) mixed(2.0, "2 to 11 km") else global(11.0, "11 km")
        "meteofrance_seamless" -> mixed(1.5, "1.5 to 25 km")
        "knmi_seamless" -> local(2.0, "2 to 5.5 km")
        "dmi_seamless" -> local(2.0, "2 km")
        "metno_seamless" -> local(1.0, "1 km")
        "meteoswiss_icon_seamless" -> local(1.0, "1 to 2 km")
        "jma_seamless" -> mixed(5.0, "5 km over Japan, 55 km")
        "cma_grapes_global" -> global(15.0, "15 km")
        "jma_gsm" -> global(55.0, "55 km")
        else -> null
    }
}

/**
 * Each model's call for the next two hours and how much rain or snow it has, for the list behind
 * the Models box. Same as iOS `nowcastModelList`. `time` writes a clock time the way the app's
 * setting asks.
 */
fun Forecast.nowcastModelList(now: Epoch = nowEpoch(), time: (Epoch) -> String): NowcastSourceList? {
    val slots = nowcastSlots(now)
    if (slots.isEmpty()) return null
    val headlineWet = nowcast(now) != null
    val end = now + nowcastWindow
    val rows = mutableListOf<NowcastSourceRow>()
    fun call(first: Epoch, noun: String): String = if (first <= now + 5 * 60) "$noun now" else "$noun from ${time(first)}"

    // Each model in the blend, hour by hour over the next two hours.
    val window = hourly.filter { it.time + 3600 > now && it.time < end }.sortedBy { it.time }
    val totals = mutableMapOf<String, Double>()
    val firstWet = mutableMapOf<String, Pair<Epoch, HourlyForecast>>()
    for (h in window) {
        for ((model, mm) in h.modelPrecipitation ?: emptyMap()) {
            totals[model] = (totals[model] ?: 0.0) + maxOf(0.0, mm)
            if (mm >= ModelBlend.wetHourMm && model !in firstWet) firstWet[model] = maxOf(h.time, now) to h
        }
    }
    val region = BlendRegion.at(location)
    val trust = nowcastModelTrust(totals.keys.toList(), region, location)
    // Wet first, then the most rain, then the ones the app trusts most for rain here (11 Dec:
    // sorted by grid size, the list read as a ranking with NOAA on top).
    val models = totals.keys.sortedWith(
        compareBy<String> { if (it in firstWet) 0 else 1 }
            .thenByDescending { totals[it] ?: 0.0 }
            .thenByDescending { trust[it]?.rain ?: 0.0 }
            .thenByDescending { trust[it]?.temperature ?: 0.0 }
            .thenBy { nowcastModelName(it) }
    )
    for (model in models) {
        val total = totals[model] ?: 0.0
        val first = firstWet[model]
        val noun = when (first?.second?.precipitationKind) {
            PrecipitationKind.snow -> "Snow"
            PrecipitationKind.mixed -> "Rain and snow"
            else -> "Rain"
        }
        val wet = first != null
        rows += NowcastSourceRow(
            model, nowcastModelName(model),
            first?.let { call(it.first, noun) } ?: "Dry",
            listOfNotNull(
                nowcastModelGrid(model, region)?.text,
                trust[model]?.text,
                if (total >= 0.05) "${WeatherFormat.rainAmount(total)} over the 2 hours" else null,
            ).takeIf { it.isNotEmpty() }?.joinToString(". "),
            wet, wet == headlineWet, note = if (wet == headlineWet) null else nowcastDiffersNote,
        )
    }

    // The 15-minute data the Models box itself reads, first. It isn't one of the models counted
    // in the summary (11 Dec: "None of the 10 models" above 11 rows).
    nowcastEvidence?.let { ev ->
        val first = ev.modelFirstWet
        val wet = first != null && first < end
        val source = if (region.id.startsWith("na_")) "NOAA's high-res RRFS. " else ""
        val counted = when (models.size) {
            0 -> ""
            1 -> " Not the model below."
            else -> " Not one of the ${models.size} below."
        }
        rows.add(0, NowcastSourceRow(
            "minutely", "15-minute forecast",
            if (wet) call(first!!, ev.modelKind?.noun ?: "Rain") else "Dry",
            "${source}What the Models box shows.$counted",
            wet, wet == headlineWet, note = if (wet == headlineWet) null else nowcastDiffersNote,
        ))
    }

    val n = models.size
    val wetCount = firstWet.size
    val summary = when {
        n == 0 -> "Model-by-model rain isn't available here, only the 15-minute forecast."
        wetCount == 0 && n == 1 -> "The model below has no rain or snow in the next 2 hours."
        wetCount == 0 -> "None of the $n models below have rain or snow in the next 2 hours."
        else -> "$wetCount of the $n models below ${if (wetCount == 1) "has" else "have"} rain or snow in the next 2 hours."
    }
    val locals = models.count { nowcastModelGrid(it, region)?.local == true }
    val hasTemperature = trust.values.any { it.temperature != null }
    val footnote = buildString {
        append("These are all the models the app blends here, wet ones first, then by how much it trusts each for rain. ")
        if (locals > 0) {
            append("Local models run on a grid of 3 km or less, fine enough to see a single shower; global ones blur it over 9 to 25 km. ")
        }
        if (hasTemperature) {
            append("Temperature shares are from 6 hours out; sooner than that the app also leans toward the models closest to the stations near you. ")
        }
        append("A model counts as wet from ${WeatherFormat.rainAmount(ModelBlend.wetHourMm)} in an hour. Next 2 hours also weighs radar and the rain gauges near you (in Stations), so it can differ from most models.")
    }
    return NowcastSourceList("Models", summary, rows, footnote)
}

/** Why a dry home rain gauge is left out below freezing. */
const val gaugeSnowNote = "Not counted: home rain gauges aren't heated and can't catch snow"

/**
 * Each rain gauge near you and each station reporting rain, drizzle or snow, for the list behind
 * the Stations box, with the ones that don't count marked. Same as iOS `nowcastStationList`.
 */
fun Forecast.nowcastStationList(now: Epoch = nowEpoch(), time: (Epoch) -> String): NowcastSourceList? {
    val o = observation ?: return null
    if (nowcastSlots(now).isEmpty()) return null
    val headlineWet = nowcast(now) != null
    val dryHere = o.gaugesSayDry && current.temperature > 1
    val rows = mutableListOf<NowcastSourceRow>()
    fun detail(km: Double?, at: Epoch?): String? {
        val parts = listOfNotNull(km?.let { "${WeatherFormat.roughDistance(it)} away" }, at?.let(time))
        return if (parts.isEmpty()) null else parts.joinToString(", ")
    }

    // Rain gauges: Netatmo home stations, or the official station's own gauge.
    var gauges = o.rainGaugeReadings ?: emptyList()
    val official = o.rainLastHourMm
    if (gauges.isEmpty() && (o.rainGauges ?: 0) > 0 && official != null) {
        gauges = listOf(GaugeReading(WeatherFormat.plainStationName(o.stationName), o.distanceKm ?: 0.0, official, o.observedAt))
    }
    // Below freezing a dry home gauge says nothing: it isn't heated and can't catch snow (iOS, 25 Dec).
    val frozen = current.temperature <= 1
    gauges.sortedBy { it.distanceKm }.forEachIndexed { i, g ->
        val wet = g.mm >= 0.1
        val ignored = frozen && !wet
        rows += NowcastSourceRow(
            "gauge-$i", g.name,
            if (wet) "${WeatherFormat.rainAmount(g.mm)} last hour" else "Dry last hour",
            detail(g.distanceKm, g.observedAt),
            wet, !ignored && wet == headlineWet, !ignored,
            note = if (ignored) gaugeSnowNote else if (wet == headlineWet) null else nowcastDiffersNote,
        )
    }

    // The sky station within 10 km, when it reports rain or snow itself.
    val c = o.condition
    if (c != null && c.isPrecipitation && o.skyIsLocal) {
        rows += NowcastSourceRow(
            "sky", WeatherFormat.plainStationName(o.skyStationName ?: o.stationName), o.conditionText ?: c.description,
            detail(if (o.skyStationName == null) o.distanceKm else o.skyDistanceKm, o.observedAt),
            true, headlineWet, note = if (headlineWet) null else nowcastDiffersNote,
        )
    }

    // Stations and airports farther out reporting rain, drizzle or snow.
    val counting = rainReportsHere.toSet()
    val snowHere = snowReportsHere.toSet()
    (o.stationReports ?: emptyList()).sortedBy { it.distanceKm }.forEachIndexed { i, r ->
        val drizzle = r.name == o.nearbyDrizzleStation
        val snow = !r.condition.isRainLike
        val counted: Boolean
        var note: String? = null
        if (drizzle) {
            counted = true
            note = "Counts: drizzle is too light for gauges and radar"
        } else if (snow) {
            counted = snowAirNow && r.name in snowHere
            if (!counted) note = if (!snowAirNow) "Not counted: too warm for snow here"
                else "Not counted: over ${WeatherFormat.roughDistance(Observation.localRadiusKm)} away, the air here is dry and the models have no snow"
        } else {
            counted = r.name in counting
            if (!counted) {
                note = if (dryHere && r.distanceKm > Observation.localRadiusKm)
                    "Not counted: over ${WeatherFormat.roughDistance(Observation.localRadiusKm)} away, and the gauges here are dry"
                else "Not counted"
            }
        }
        if (counted && !headlineWet && note == null) note = nowcastDiffersNote
        rows += NowcastSourceRow(
            "report-$i", r.name, r.condition.description, detail(r.distanceKm, r.observedAt),
            true, counted && headlineWet, counted, note,
        )
    }

    // Each gauge when the home stations sent them one by one; otherwise only the count and the wettest.
    val listed = !o.rainGaugeReadings.isNullOrEmpty()
    val n = if (listed) gauges.size else (o.rainGauges ?: 0)
    val peak = gauges.maxOfOrNull { it.mm } ?: 0.0
    val wetGauges = gauges.count { it.mm >= 0.1 }
    val summary = when {
        n == 0 -> "No rain gauges report near you."
        peak < 0.1 && frozen -> if (n == 1) "The rain gauge near you can't catch snow, so it doesn't count below freezing."
            else "The $n rain gauges near you can't catch snow, so they don't count below freezing."
        peak < 0.1 -> if (n == 1) "The rain gauge near you was dry in the last hour."
            else "All $n rain gauges near you were dry in the last hour."
        listed || n == 1 -> "$wetGauges of $n rain gauge${if (n == 1) "" else "s"} near you caught rain in the last hour."
        else -> "Rain gauges near you caught up to ${WeatherFormat.rainAmount(peak)} in the last hour."
    }
    return NowcastSourceList(
        "Stations", summary, rows,
        "Rain gauges within ${WeatherFormat.roughDistance(Observation.localRadiusKm)} decide. While they're dry, rain reported farther away doesn't count, except drizzle, which is too light for gauges and radar to catch.",
    )
}

/**
 * How far ahead Next 2 hours (the 15-minute nowcast) reaches from `now`, in seconds. Heads-ups
 * planned from the hourly forecast start after it, so they can't contradict "Dry for at least the
 * next 2 hours" on screen. Same as iOS `nowcastReach`.
 */
fun Forecast.nowcastReach(now: Epoch = nowEpoch()): Double {
    val last = nowcastSlots(now).lastOrNull() ?: return 0.0
    return maxOf(0.0, last.time + 900 - now)
}

/** Why a "rain starting" heads-up was sent, for its last sentence (iOS `RainStartBacking`). */
data class RainStartBacking(
    val modelsWet: Int?,
    val modelCount: Int?,
    val radar: Boolean,
    val report: Boolean,
    val modelsAgree: Boolean,
) {
    /** "7 of 10 models agree, and radar shows it coming." null when there's nothing to name. */
    val text: String?
        get() {
            val parts = mutableListOf<String>()
            if (modelsAgree && modelsWet != null && modelCount != null) parts += "$modelsWet of $modelCount models agree"
            if (radar) parts += if (parts.isEmpty()) "Radar shows it coming" else "radar shows it coming"
            if (report && parts.isEmpty()) parts += "A report nearby says it has started"
            if (parts.isEmpty()) return null
            return parts.joinToString(", and ") + "."
        }
}

/**
 * What backs a "rain starting" heads-up, or null when it rests on too little to send. Sent when the
 * models and radar agree: most models wet around the start and a radar echo arriving, or most
 * models wet where there's no radar look-ahead. A national radar's own extrapolation or a family
 * report is enough by itself. Radar motion alone against most models isn't (11 Dec, 7:03 am in
 * Milton: rain 10 minutes away with every model and gauge dry). Same as iOS `rainStartBacking`.
 */
fun Forecast.rainStartBacking(nowcast: Nowcast, now: Epoch = nowEpoch()): RainStartBacking? {
    val c = nowcast.change as? Nowcast.Change.Starting ?: return null
    val start = now + c.minutes * 60.0
    val counts = hourly
        .filter { it.time + 3600 > start && it.time < start + 3600 }
        .mapNotNull { h ->
            val n = h.modelCount ?: return@mapNotNull null
            val w = h.modelsWet ?: return@mapNotNull null
            if (n < 3) null else w to n
        }
    val best = counts.maxByOrNull { it.first.toDouble() / it.second }
    val modelsAgree = best?.let { it.first.toDouble() / it.second >= modelsWetDrizzleShare }
    val ev = nowcastEvidence
    val echo = radar?.isPrecipitating == true || (ev?.radarFirstEcho?.let { it <= start + 30 * 60 } ?: false)
    val national = ev?.radarSource?.let { it in nationalRadarSources } ?: false
    val lookAhead = ev?.radarSource != null
    val report = ev?.reportWet == true

    val backed = report ||
        (echo && modelsAgree != false) ||
        (echo && national) ||
        (!lookAhead && modelsAgree != false)
    if (!backed) return null
    return RainStartBacking(best?.first, best?.second, echo, report, modelsAgree == true)
}

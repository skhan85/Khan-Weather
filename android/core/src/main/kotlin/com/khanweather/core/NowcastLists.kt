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

    // The 15-minute data the Models box itself reads.
    nowcastEvidence?.let { ev ->
        val first = ev.modelFirstWet
        val wet = first != null && first < end
        rows += NowcastSourceRow(
            "minutely", "15-minute forecast",
            if (wet) call(first!!, ev.modelKind?.noun ?: "Rain") else "Dry",
            "What the Models box shows",
            wet, wet == headlineWet, note = if (wet == headlineWet) null else nowcastDiffersNote,
        )
    }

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
    val models = totals.keys.sortedWith(
        compareBy<String> { if (it in firstWet) 0 else 1 }
            .thenByDescending { totals[it] ?: 0.0 }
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
            if (total >= 0.05) "${WeatherFormat.rainAmount(total)} over the 2 hours" else null,
            wet, wet == headlineWet, note = if (wet == headlineWet) null else nowcastDiffersNote,
        )
    }

    val n = models.size
    val wetCount = firstWet.size
    val summary = when {
        n == 0 -> "Model-by-model rain isn't available here, only the 15-minute forecast."
        wetCount == 0 -> "None of the $n models have rain or snow in the next 2 hours."
        else -> "$wetCount of $n models have rain or snow in the next 2 hours."
    }
    return NowcastSourceList(
        "Models", summary, rows,
        "A model counts as wet from ${WeatherFormat.rainAmount(ModelBlend.wetHourMm)} in an hour. Next 2 hours also weighs radar and the rain gauges near you, so it can differ from most models.",
    )
}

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
    gauges.sortedBy { it.distanceKm }.forEachIndexed { i, g ->
        val wet = g.mm >= 0.1
        rows += NowcastSourceRow(
            "gauge-$i", g.name,
            if (wet) "${WeatherFormat.rainAmount(g.mm)} last hour" else "Dry last hour",
            detail(g.distanceKm, g.observedAt),
            wet, wet == headlineWet, note = if (wet == headlineWet) null else nowcastDiffersNote,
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
    (o.stationReports ?: emptyList()).sortedBy { it.distanceKm }.forEachIndexed { i, r ->
        val drizzle = r.name == o.nearbyDrizzleStation
        val snow = !r.condition.isRainLike
        val counted: Boolean
        var note: String? = null
        if (drizzle) {
            counted = true
            note = "Counts: drizzle is too light for gauges and radar"
        } else if (snow) {
            counted = snowAirNow && (o.nearbySnowStations ?: emptyList()).contains(r.name)
            if (!counted) note = "Not counted: too warm for snow here"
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

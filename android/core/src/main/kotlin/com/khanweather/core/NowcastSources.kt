package com.khanweather.core

import kotlinx.serialization.Serializable

/**
 * What each source said about the next two hours before they were merged into `minutely`, for the
 * chips under Next 2 hours. Same as iOS `NowcastEvidence`.
 */
@Serializable
data class NowcastEvidence(
    /** The models' own 15-minute data: when it first turns wet (null: dry for the window). */
    val modelFirstWet: Epoch? = null,
    val modelKind: Nowcast.Kind? = null,
    /** The relay's radar extrapolation: its name and first frame with rain or snow over the spot. */
    val radarSource: String? = null,
    val radarFirstEcho: Epoch? = null,
    val reportText: String? = null,
    val reportTime: Epoch? = null,
    val reportMine: Boolean? = null,
    val reportWet: Boolean? = null,
    /** What the relay's second look at a "that's wrong" report found (`ReportCheck.line`). Same as iOS. */
    val reportCheck: String? = null,
    /**
     * The radar was asked for this spot and nothing came back: no checked reading over the spot and no
     * extrapolation from the relay. Next 2 hours then shows a "No reading" Radar box. Same as iOS.
     */
    val radarNoReading: Boolean? = null,
) {
    companion object {
        /** Lightest echo (mm/h, or cm/h of snow) that counts on the chip. */
        const val echoFloor = 0.2

        /** From the models' 15-minute slots, before radar, gauges and reports touch them. */
        fun models(slots: List<PrecipitationSlot>, start: Epoch): NowcastEvidence {
            val window = slots.filter { it.time + 900 > start && it.time < start + nowcastWindow }.sortedBy { it.time }
            val i = window.indexOfFirst { it.isWet }
            if (i < 0) return NowcastEvidence()
            return NowcastEvidence(modelFirstWet = window[i].time, modelKind = Nowcast.kind(window.drop(i).takeWhile { it.isWet }))
        }
    }
}

/** Relay nowcast sources that are a national weather service's own radar extrapolation (iOS `RelayNowcast.nationalRadarSources`). */
val nationalRadarSources = setOf("ECCC Radar 1km", "MET Norway Radar", "DWD Radar 1km")

/** One chip under Next 2 hours: a source and what it says. */
data class NowcastChip(
    val source: String,
    val value: String,
    val detail: String?,
    val wet: Boolean,
    /** Says the same as the card's headline (wet or dry). */
    val agrees: Boolean,
)

/** "Dry for at least the next 2 hours", or "Dry for the next 45 min" when the data ends sooner. */
fun Forecast.dryHeadline(now: Epoch = nowEpoch()): String? {
    val slots = nowcastSlots(now)
    val last = slots.lastOrNull() ?: return null
    if (nowcast(now) != null) return null
    val minutes = ((last.time + 900 - now) / 60).toInt()
    if (minutes >= 115) return "Dry for at least the next 2 hours"
    return "Dry for the next ${Nowcast.duration(maxOf(5, minutes / 5 * 5))}"
}

/**
 * Notes that the radar was asked for this spot and gave nothing back. Call after `applyingRadarNowcast`,
 * once both the radar check and the relay have answered or timed out. Same as iOS `markingRadarNoReading`.
 */
fun Forecast.markingRadarNoReading(noReading: Boolean): Forecast {
    if (!noReading) return this
    return copy(nowcastEvidence = (nowcastEvidence ?: NowcastEvidence()).copy(radarNoReading = true))
}

/**
 * True when the radar covers the spot, both radar answers are in (or timed out), and neither gave
 * anything: no checked reading and no relay extrapolation with frames. Same as iOS `radarGaveNoReading`.
 */
fun radarGaveNoReading(covered: Boolean, checkDone: Boolean, relayDone: Boolean, check: RadarNow?, relayHasFrames: Boolean): Boolean =
    covered && checkDone && relayDone && check == null && !relayHasFrames

/** "ECCC radar", "MET Norway radar", "Radar motion". */
fun radarName(source: String): String = when {
    source.startsWith("ECCC") -> "ECCC radar"
    source.startsWith("MET Norway") -> "MET Norway radar"
    source.contains("rainviewer", ignoreCase = true) || source.contains("motion", ignoreCase = true) -> "Radar motion"
    source.contains("xweather", ignoreCase = true) -> "Xweather nowcast"
    else -> source
}

/** What radar, the models, nearby stations and family reports each say. Same as iOS `nowcastChips`. */
fun Forecast.nowcastChips(now: Epoch = nowEpoch()): List<NowcastChip> {
    val slots = nowcastSlots(now)
    if (slots.isEmpty()) return emptyList()
    val headlineWet = nowcast(now) != null
    val end = now + nowcastWindow
    val ev = nowcastEvidence
    val chips = mutableListOf<NowcastChip>()
    fun add(source: String, value: String, detail: String?, wet: Boolean) {
        chips += NowcastChip(source, value, detail, wet, wet == headlineWet)
    }
    fun noun(at: Epoch): String {
        val slot = slots.lastOrNull { it.time <= at } ?: slots[0]
        if (slot.isWet) return when (slot.kind) { PrecipitationKind.snow -> "Snow"; PrecipitationKind.mixed -> "Rain and snow"; else -> "Rain" }
        return if (current.temperature <= 0) "Snow" else "Rain"
    }
    fun whenText(at: Epoch, noun: String): String =
        if (at <= now + 5 * 60) "$noun now" else "$noun in ${Nowcast.duration(Nowcast.minutes(now, at))}"

    val r = radar
    val firstEcho = ev?.radarFirstEcho
    val radarSource = ev?.radarSource
    when {
        r != null && r.isPrecipitating -> {
            val unitInches = UnitSettings.current.precipitation == PrecipitationUnit.inches
            val rate = if (r.isSnowing) {
                if (unitInches) String.format(java.util.Locale.US, "%.1f in/h", r.snowCmPerHour / 2.54) else String.format(java.util.Locale.US, "%.1f cm/h", r.snowCmPerHour)
            } else {
                if (unitInches) String.format(java.util.Locale.US, "%.2f in/h", r.rainMmPerHour / 25.4) else String.format(java.util.Locale.US, "%.1f mm/h", r.rainMmPerHour)
            }
            val what = if (r.isSnowing) "Snow" else if (r.rainMmPerHour < drizzleRate) "Light rain" else "Rain"
            add("Radar", "$what now", rate, true)
        }
        firstEcho != null && firstEcho < end ->
            add("Radar", whenText(maxOf(firstEcho, now + 6 * 60), noun(firstEcho)), radarSource?.let { radarName(it) }, true)
        radarSource != null -> add("Radar", "Dry", radarName(radarSource), false)
        // Only the reading over the spot came back, dry, with no look-ahead (1 Jan 2027, Milton).
        r != null -> add("Radar", "Dry", "Over this spot", false)
        // Grey, like a box that disagrees: it says nothing either way.
        ev?.radarNoReading == true -> chips.add(NowcastChip("Radar", "No reading", "Radar didn't answer", wet = false, agrees = false))
    }

    if (ev != null) {
        val first = ev.modelFirstWet
        if (first != null && first < end) {
            val h = hourly.lastOrNull { it.time <= maxOf(first, now) }
            val count = h?.modelCount
            val w = h?.modelsWet
            add("Models", whenText(first, ev.modelKind?.noun ?: "Rain"), if (count != null && w != null && count >= 2) "$w of $count agree" else null, true)
        } else {
            // Blend under the wet line but some models still have rain in these hours (same as iOS:
            // 23 Dec, 11:14 pm in Milton, "Dry" while HRDPS and ECMWF had light rain).
            val split = modelsSplit(now, end)
            if (split != null) {
                val most = split.first * 2 >= split.second
                add("Models", if (most) "Light rain" else "Mostly dry", "${split.first} of ${split.second} show rain", most)
            } else {
                add("Models", "Dry", null, false)
            }
        }
    }

    observation?.let { o ->
        val drizzle = o.nearbyDrizzleStation
        val wet = rainReportsHere
        val snow = snowReportsHere
        val mm = o.rainLastHourMm
        when {
            drizzle != null -> add("Stations", "Drizzle", listOfNotNull(drizzle, o.nearbyDrizzleKm?.let { WeatherFormat.roughDistance(it) }).joinToString(", "), true)
            !snow.isNullOrEmpty() && snowAirNow -> add("Stations", "Snow", if (snow.size > 1) "${snow[0]} +${snow.size - 1}" else snow[0], true)
            wet.isNotEmpty() -> add("Stations", "Rain", if (wet.size > 1) "${wet[0]} +${wet.size - 1}" else wet[0], true)
            mm != null && mm >= 0.1 && (o.rainGauges ?: 0) > 0 -> {
                val amount = if (UnitSettings.current.precipitation == PrecipitationUnit.inches) String.format(java.util.Locale.US, "%.2f in", mm / 25.4)
                    else String.format(java.util.Locale.US, "%.1f mm", mm)
                add("Stations", "Rain", "$amount last hour", true)
            }
            o.condition?.isPrecipitation == true && o.skyIsLocal ->
                add("Stations", o.conditionText ?: "Rain", o.skyStationName?.let { WeatherFormat.plainStationName(it) }, true)
            o.gaugesSayDry && current.temperature > 1 -> {
                val n = o.rainGauges ?: 0
                add("Stations", "Dry", "$n rain gauge${if (n == 1) "" else "s"}", false)
            }
            else -> add("Stations", "Dry", if (current.temperature > 1) "None reporting rain" else "No snow reported", false)
        }
    }

    val text = ev?.reportText
    val time = ev?.reportTime
    if (text != null && time != null) {
        val mins = maxOf(0, ((now - time) / 60).toInt())
        val who = if (ev?.reportMine == true) "You" else "Nearby"
        add("Reports", text, "$who, ${if (mins < 1) "just now" else "$mins min ago"}", ev?.reportWet == true)
    }
    return chips
}

/** The hour from [now] to [end] with the most of the blend's models (at least 3) showing measurable
 *  rain, when at least one does: (models wet, models). null when every model is dry. Same as iOS. */
fun Forecast.modelsSplit(now: Epoch, end: Epoch): Pair<Int, Int>? =
    hourly.filter { it.time + 3600 > now && it.time < end }
        .mapNotNull { h ->
            val n = h.modelCount ?: return@mapNotNull null
            val w = h.modelsWet ?: return@mapNotNull null
            if (n >= 3 && w > 0) w to n else null
        }
        .maxByOrNull { it.first.toDouble() / it.second }

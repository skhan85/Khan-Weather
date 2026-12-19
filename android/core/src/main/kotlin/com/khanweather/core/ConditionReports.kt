package com.khanweather.core

import kotlinx.serialization.Serializable
import java.util.UUID

/**
 * What someone standing outside says the sky is doing (same as ConditionReports.swift). 27 Nov,
 * 7:48 pm in Mississauga the card said "Overcast" while it drizzled: radar beams pass over drizzle
 * and stations are kilometres away, so a fresh report from the spot beats every guess.
 */
@Suppress("EnumEntryName")
enum class ReportKind {
    clear, partlyCloudy, cloudy, fog,
    drizzle, rain, heavyRain, thunderstorm,
    flurries, snow, rainAndSnow, freezingRain;

    fun label(isDay: Boolean = true): String = when (this) {
        clear -> if (isDay) "Sunny" else "Clear"
        partlyCloudy -> "Some clouds"
        cloudy -> "Cloudy"
        fog -> "Foggy"
        drizzle -> "Drizzle"
        rain -> "Raining"
        heavyRain -> "Pouring"
        thunderstorm -> "Thunder"
        flurries -> "Flurries"
        snow -> "Snowing"
        rainAndSnow -> "Rain and snow"
        freezingRain -> "Freezing rain"
    }

    val condition: WeatherCondition get() = when (this) {
        clear -> WeatherCondition.clear
        partlyCloudy -> WeatherCondition.partlyCloudy
        cloudy -> WeatherCondition.overcast
        fog -> WeatherCondition.fog
        drizzle -> WeatherCondition.drizzle
        rain, heavyRain, rainAndSnow -> WeatherCondition.rain
        thunderstorm -> WeatherCondition.thunderstorm
        flurries, snow -> WeatherCondition.snow
        freezingRain -> WeatherCondition.freezingRain
    }

    val conditionText: String get() = when (this) {
        clear -> "Clear"
        partlyCloudy -> "Partly cloudy"
        cloudy -> "Cloudy"
        fog -> "Fog"
        drizzle -> "Drizzle"
        rain -> "Rain"
        heavyRain -> "Heavy rain"
        thunderstorm -> "Thunderstorm"
        flurries -> "Flurries"
        snow -> "Snow"
        rainAndSnow -> "Rain and snow"
        freezingRain -> "Freezing rain"
    }

    val isWet: Boolean get() = this !in listOf(clear, partlyCloudy, cloudy, fog)

    /** The current 15-minute slot: rain mm and snow cm, in the chart's band for that word. */
    internal val slot: Pair<Double, Double> get() = when (this) {
        clear, partlyCloudy, cloudy, fog -> 0.0 to 0.0
        drizzle -> 0.1 to 0.0
        rain -> 0.4 to 0.0
        heavyRain -> 2.5 to 0.0
        thunderstorm -> 1.5 to 0.0
        flurries -> 0.0 to 0.1
        snow -> 0.0 to 0.12
        rainAndSnow -> 0.15 to 0.15
        freezingRain -> 0.3 to 0.0
    }

    companion object {
        /** The report that means what the Now card showed, so the relay can tell a "that's wrong"
         *  report from one that agrees (null when the card's condition isn't known). */
        fun fromShown(c: WeatherCondition): ReportKind? = when (c) {
            WeatherCondition.clear, WeatherCondition.mainlyClear -> clear
            WeatherCondition.partlyCloudy -> partlyCloudy
            WeatherCondition.mostlyCloudy, WeatherCondition.overcast -> cloudy
            WeatherCondition.fog -> fog
            WeatherCondition.drizzle -> drizzle
            WeatherCondition.freezingDrizzle, WeatherCondition.freezingRain -> freezingRain
            WeatherCondition.rain, WeatherCondition.rainShowers -> rain
            WeatherCondition.snow, WeatherCondition.snowGrains, WeatherCondition.snowShowers -> snow
            WeatherCondition.thunderstorm, WeatherCondition.thunderstormHail -> thunderstorm
            WeatherCondition.unknown -> null
        }
    }
}

/**
 * What the relay found when it looked again at a report that disagreed with the Now card
 * (tools/learn/recheck.py): fresh radar, nearby stations and the models at the spot.
 */
@Serializable
data class ReportCheck(
    /** "rain" (wet against dry), "type" (snow against rain) or "sky" (sunny against cloudy, fog). */
    val miss: String? = null,
    val verdict: Verdict,
    /** What backed the report, or went against it: "radar", a station's name, "most models". */
    val backing: List<String> = emptyList(),
    val against: List<String> = emptyList(),
    /** The report counts for the forecast (and on other phones): the relay's weighing, from the
     *  second look, the reporter's track record and other reports nearby. */
    val counts: Boolean = true,
) {
    @Suppress("EnumEntryName")
    @Serializable
    enum class Verdict(val wire: String) {
        /** The relay is still looking. */
        pending("pending"), backsReport("backs_report"), backsForecast("backs_forecast"), unclear("unclear");

        companion object {
            fun fromWire(s: String): Verdict? = entries.firstOrNull { it.wire == s }
        }
    }

    /** The Now card's line under "Sky from your report". [reportWet]: the report says rain or snow. */
    fun line(reportWet: Boolean): String {
        fun join(names: List<String>): String =
            if (names.size == 1) names[0] else names.dropLast(1).joinToString(", ") + " and " + names.last()
        val learns = if (miss == "rain") " Logged as a miss so the rain forecast here learns from it."
                     else " Logged as a miss."
        val tail = if (counts) learns else " Your report stays on your phone until someone nearby reports the same."
        return when {
            verdict == Verdict.pending -> "Checking your report against radar and nearby stations…"
            verdict == Verdict.backsReport && backing.isNotEmpty() ->
                "Checked again: ${join(backing)} ${if (backing.size == 1) "backs" else "back"} your report." + learns
            verdict == Verdict.backsForecast && against.isNotEmpty() -> {
                val one = against.size == 1
                val says = if (miss == "rain") {
                    if (reportWet) (if (one) "reads dry here" else "read dry here")
                    else (if (one) "still shows rain here" else "still show rain here")
                } else if (one) "agrees with the forecast" else "agree with the forecast"
                "Checked again: ${join(against)} $says." + tail
            }
            else -> "Checked again: nothing nearby could confirm it or rule it out." + tail
        }
    }
}

@Serializable
data class ConditionReport(
    val id: String = UUID.randomUUID().toString(),
    val kind: ReportKind,
    val time: Epoch = nowEpoch(),
    val latitude: Double,
    val longitude: Double,
    /** True for a report made on this phone. */
    val mine: Boolean = true,
    /** What the Now card showed before the report, sent so the relay can check a disagreement. */
    val shown: ReportKind? = null,
    /** The relay's second look (this phone's own report, or one from the relay's list). */
    val check: ReportCheck? = null,
    /** From the relay: this report doesn't carry enough weight to count (one person, and radar,
     *  stations and models all said otherwise). Other phones don't apply it. */
    val doubt: Boolean? = null,
) {
    /** The report disagrees with what the card showed, so the relay looks again. */
    val isMiss: Boolean get() = shown != null && shown != kind

    val coordinate: Coordinate get() = Coordinate(latitude, longitude)

    /** Holds for 45 minutes within 8 km of where it was made, whoever made it (one rule, so the
     *  widget and every phone say the same). */
    fun applies(at: Coordinate, now: Epoch = nowEpoch()): Boolean {
        // Someone else's report that the relay doesn't believe: one bad tap mustn't change
        // everyone's card. This phone's own report always shows here.
        if (!mine && doubt == true) return false
        val age = now - time
        return age >= -300 && age <= MAX_AGE && distanceKm(coordinate, at) <= MAX_KM
    }

    companion object {
        const val MAX_AGE = 45 * 60.0
        const val MAX_KM = 8.0
        /** This phone's reports plus the relay's, without counting this phone's twice. When the
         *  relay's copy of this phone's report has a finished second look and this phone's doesn't
         *  yet, the relay's look is kept. */
        fun merged(mine: List<ConditionReport>, relay: List<ConditionReport>) =
            mine.map { r ->
                val theirs = relay.firstOrNull { it.id == r.id }?.check
                if ((r.check == null || r.check.verdict == ReportCheck.Verdict.pending) &&
                    theirs != null && theirs.verdict != ReportCheck.Verdict.pending) r.copy(check = theirs) else r
            } + relay.filter { r -> mine.none { it.id == r.id } }
    }
}

/** The newest report that holds here, or null. */
fun Forecast.activeReport(reports: List<ConditionReport>, now: Epoch = nowEpoch()): ConditionReport? =
    reports.filter { it.applies(location, now) }.maxByOrNull { it.time }

/**
 * Runs last, after radar and the nowcast: a fresh report sets the sky, the card's words, the first
 * hour and the current 15-minute slot of Next 2 hours, so every screen and the widget agree.
 */
fun Forecast.applyingReports(reports: List<ConditionReport>, now: Epoch = nowEpoch()): Forecast {
    val report = activeReport(reports, now) ?: return this
    val copy = deepCopy()
    copy.current.condition = report.kind.condition
    copy.observation?.conditionText = report.kind.conditionText
    if (!report.kind.isWet || report.kind == ReportKind.thunderstorm) copy.radar = null
    copy.nowcastEvidence = (copy.nowcastEvidence ?: NowcastEvidence()).copy(
        reportText = report.kind.conditionText, reportTime = report.time,
        reportMine = report.mine, reportWet = report.kind.isWet,
        reportCheck = if (report.mine) report.check?.line(report.kind.isWet) else null)
    val minutes = kotlin.math.max(0, kotlin.math.round((now - report.time) / 60).toInt())
    val ago = if (minutes < 1) "just now" else "$minutes min ago"
    copy.skySource = if (report.mine) "your report, $ago" else {
        val km = distanceKm(report.coordinate, location)
        val away = if (km < 1) "nearby" else "${WeatherFormat.roughDistance(km)} away"
        "someone's report $away, $ago"
    }
    val i = copy.minutely.indexOfFirst { it.time <= now && it.time + 900 > now }
    if (i >= 0) {
        val (rain, snow) = report.kind.slot
        val old = copy.minutely[i]
        val keep = report.kind.isWet && old.isWet && old.kind == PrecipitationSlot.kindOf(rain, snow)
        if (!keep) {
            copy.minutely = copy.minutely.toMutableList().also {
                it[i] = PrecipitationSlot(old.time, rain + snow * 0.7, rain, snow)
            }
        }
    }
    return copy
}

/** A report as the relay sends it, in GET /v1/reports and the bundle's reports part. */
@Serializable
data class ReportWire(
    val id: String,
    val kind: String,
    val t: Double,
    val lat: Double,
    val lon: Double,
    val counts: Boolean? = null,
    val doubt: Boolean? = null,
    val check: CheckWire? = null,
) {
    @Serializable
    data class CheckWire(
        val miss: String? = null,
        val verdict: String,
        val backing: List<String>? = null,
        val against: List<String>? = null,
    )

    fun report(): ConditionReport? {
        val k = ReportKind.entries.firstOrNull { it.name == kind } ?: return null
        val c = check?.let { w ->
            ReportCheck.Verdict.fromWire(w.verdict)?.let {
                ReportCheck(w.miss, it, w.backing ?: emptyList(), w.against ?: emptyList(), counts ?: true)
            }
        }
        return ConditionReport(id, k, t, lat, lon, mine = false, check = c, doubt = doubt)
    }
}

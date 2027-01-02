@file:Suppress("EnumEntryName")

package com.khanweather.core

import kotlin.math.max

/** "Rain starting in about 20 min" style summary of the next two hours. */
data class Nowcast(
    val kind: Kind,
    val change: Change,
    /**
     * With [Change.Stopping]: minutes from now until it starts again within the two hours, null when
     * it stays dry. 23 Dec, 6:10 pm in Milton: "Rain stopping in about 5 min" and "then dry" over bars
     * that were wet again from 7:15, while The Weather Network said "On and off rain".
     */
    val resumesInMinutes: Int? = null,
    /**
     * With [Change.Starting]: no radar shows it coming, only the models' 15-minute rain (1 Jan 2027,
     * 3:11 pm in Milton: "Rain starting in about 5 min" with no radar reading, and it stayed dry).
     * Models know the hour, not the minute, so no countdown (iOS `unconfirmed`).
     */
    val unconfirmed: Boolean = false,
) {
    private val possibleText: String?
        get() {
            val c = change as? Change.Starting ?: return null
            if (!unconfirmed) return null
            return "${kind.noun} possible ${if (c.minutes <= 60) "within the hour" else "in the next 2 hours"}"
        }

    enum class Kind(val noun: String) { rain("Rain"), snow("Snow"), mixed("Rain and snow") }

    sealed class Change {
        data class Starting(val minutes: Int) : Change()
        data class Stopping(val minutes: Int) : Change()
        /** Wet now and for the whole window. */
        data object Continuing : Change()
        /** Wet right now (from a nearby station or live radar pixel), with no end-time forecast. */
        data object Now : Change()
        /** Drizzle now (the Now card says "Drizzle") with real rain arriving in [minutes] (6 Dec, Milton). */
        data class Heavier(val minutes: Int) : Change()
    }

    /** Minutes until the change, null while it rains or snows on through the window. */
    val minutesUntilChange: Int?
        get() = if (unconfirmed && change is Change.Starting) null else when (val c = change) {
            is Change.Starting -> c.minutes
            is Change.Stopping -> c.minutes
            is Change.Heavier -> c.minutes
            Change.Continuing, Change.Now -> null
        }

    val text: String
        get() = possibleText ?: when (val c = change) {
            is Change.Starting -> "${kind.noun} starting in about ${duration(c.minutes)}"
            is Change.Stopping -> if (resumesInMinutes != null) "On and off ${kind.noun.lowercase()} for the next 2 hours"
                else "${kind.noun} stopping in about ${duration(c.minutes)}"
            Change.Continuing -> "${kind.noun} for at least the next 2 hours"
            Change.Now -> "${kind.noun} now"
            is Change.Heavier -> "Drizzle now, rain in about ${duration(c.minutes)}"
        }

    /** Fits a small widget: "Rain in 25 min", "Snow ends in 1 hr". */
    val shortText: String
        get() = if (unconfirmed && change is Change.Starting) "${kind.noun} possible" else when (val c = change) {
            is Change.Starting -> "${kind.noun} in ${duration(c.minutes)}"
            is Change.Stopping -> if (resumesInMinutes != null) "On and off ${kind.noun.lowercase()}"
                else "${kind.noun} ends in ${duration(c.minutes)}"
            Change.Continuing -> "${kind.noun} next 2 hr"
            Change.Now -> "${kind.noun} now"
            is Change.Heavier -> "Rain in ${duration(c.minutes)}"
        }

    companion object {
        fun duration(minutes: Int): String {
            val h = minutes / 60
            val m = minutes % 60
            return when {
                h == 0 -> "$m min"
                m == 0 -> "$h hr"
                else -> "$h hr $m min"
            }
        }

        fun kind(slots: List<PrecipitationSlot>): Kind {
            var rain = 0.0
            var snow = 0.0
            for (s in slots) { rain += s.rain; snow += s.snowfall }
            return when (PrecipitationSlot.kindOf(rain, snow)) {
                PrecipitationKind.rain -> Kind.rain
                PrecipitationKind.snow -> Kind.snow
                PrecipitationKind.mixed -> Kind.mixed
            }
        }

        /** Minutes from `now` to `date`, rounded to 5 and at least 5. */
        fun minutes(now: Epoch, date: Epoch): Int {
            val raw = max(0.0, date - now) / 60
            return max(5, (raw / 5).rnd().toInt() * 5)
        }
    }
}

const val nowcastWindow = 2.0 * 3600

/**
 * The 15-minute slots of the next two hours that the nowcast reads, with live gauges and radar
 * folded into the current slot. Empty when the data is missing or stale.
 */
fun Forecast.nowcastSlots(now: Epoch = nowEpoch()): List<PrecipitationSlot> {
    val slots = minutely.filter { it.time + 900 > now && it.time < now + nowcastWindow }.sortedBy { it.time }.toMutableList()
    if (slots.isEmpty() || slots[0].time > now) return emptyList()
    val r = radar
    // Home gauges aren't heated and miss snow, so they only overrule rain, above freezing. A trace of
    // snow in a rain slot doesn't count as snow (11 Dec, 8:45 am in Milton: "Light rain" with all 5
    // gauges dry, because the model's slot carried a trace of snow at 3°). See Nowcast.swift.
    val gaugesDry = localGaugesSayDry
    if (gaugesDry && slots[0].isMostlyRain) {
        slots[0] = PrecipitationSlot(slots[0].time, 0.0, 0.0, 0.0)
    } else if (r != null && r.isPrecipitating && !slots[0].isWet) {
        val hourlyRate = max(r.rainMmPerHour, r.snowCmPerHour)
        val slotAmount = max(PrecipitationSlot.wetThreshold, hourlyRate / 4.0)
        val rainPart = if (r.isRaining) max(if (r.isSnowing) PrecipitationSlot.wetThreshold else slotAmount, r.rainMmPerHour / 4.0) else 0.0
        val snowPart = if (r.isSnowing) max(if (r.isRaining) PrecipitationSlot.wetThreshold else slotAmount, r.snowCmPerHour / 4.0) else 0.0
        slots[0] = PrecipitationSlot(slots[0].time, max(slotAmount, rainPart + snowPart), rainPart, snowPart)
    }
    // With the gauges dry, rain in the next hour that only one model's 15-minute data has, while fewer
    // than half the blend's models have rain then, is set aside ("4 of 10 agree", 11 Dec 8:45 am).
    if (gaugesDry) {
        for (i in 1 until slots.size) {
            if (restsOnModelMinority(slots[i], now)) slots[i] = PrecipitationSlot(slots[i].time, 0.0, 0.0, 0.0)
        }
    }
    // The Now card and this line must agree: card wet now but slot dry -> a light amount now.
    // When more is due within the hour, the dry gap before it is filled too.
    if (!slots[0].isWet && current.condition.isPrecipitation) {
        val snow = !current.condition.isRainLike
        val w = PrecipitationSlot.wetThreshold
        val nextWet = slots.indexOfFirst { it.isWet }
        val fill = if (nextWet in 1..drizzleLeadSlots) nextWet else 1
        for (i in 0 until fill) slots[i] = PrecipitationSlot(slots[i].time, w, if (snow) 0.0 else w, if (snow) w / 0.7 else 0.0)
    }
    // Same rain-or-snow call as the hour's (models' vote): no "Mixed" for a trace of model snow in rain.
    val kindNow = modelPrecipitationKind(now)
    return slots.map { s ->
        if (!s.isWet || (s.rain <= 0.0 && s.snowfall <= 0.0)) return@map s
        // A Now card that says rain or snow decides the type until the blend's own type changes (1 Jan
        // 2027, 5:52 pm in Milton: card "Rain" at 1°, Next 2 hours "Snow stopping in about 1 hr 55 min").
        // A later hour the blend calls differently (rain turning to snow) keeps its own type. Same as iOS.
        val models = modelPrecipitationKind(s.time)
        if (current.condition.isPrecipitation && (s.time < now + 900 || models == null || models == kindNow)) {
            return@map if (current.condition.isRainLike) PrecipitationSlot(s.time, s.precipitation, max(s.rain, s.precipitation), 0.0)
            else PrecipitationSlot(s.time, s.precipitation, 0.0, max(s.snowfall, s.precipitation / 0.7))
        }
        val hour = hourly.lastOrNull { it.time <= s.time }
        // The first hour uses the air measured now (as the Now card does); later ones the forecast's.
        val firstHour = s.time < now + 3600
        val temp = if (firstHour) current.temperature else hour?.temperature ?: current.temperature
        val rh = if (firstHour) current.humidity else hour?.humidity ?: current.humidity
        val wetBulb = rh?.let { RadarNow.wetBulb(temp, it) } ?: temp
        val snowNearby = firstHour && snowReportedNearby
        if (models == null && wetBulb < 3 && !(snowNearby && wetBulb <= RadarNow.snowWetBulb)) return@map s
        val typed = RadarNow(s.rain, s.snowfall, s.time).typed(temp, models, rh, snowNearby)
        when {
            typed.snowCmPerHour == 0.0 -> PrecipitationSlot(s.time, s.precipitation, max(s.rain, s.precipitation), 0.0)
            typed.rainMmPerHour == 0.0 -> PrecipitationSlot(s.time, s.precipitation, 0.0, max(s.snowfall, s.precipitation / 0.7))
            else -> s
        }
    }
}

/**
 * The Now card follows the first 15 minutes of Next 2 hours when those are wet and the card isn't
 * (27 Nov, 8:54 am: "Overcast" under "Rain for at least the next 2 hours" while it drizzled).
 */
fun Forecast.agreeingNowWithNowcast(now: Epoch = nowEpoch()): Forecast = withSteadySkies().nowFollowingNowcast(now)

private fun Forecast.nowFollowingNowcast(now: Epoch): Forecast {
    val c = current.condition
    if (c.isPrecipitation || c == WeatherCondition.thunderstorm || c == WeatherCondition.thunderstormHail) return this
    val slots = nowcastSlots(now)
    val first = slots.firstOrNull() ?: return this
    if (!first.isWet) return flurriesRadarCantSee(slots) ?: drizzlingRadarCantSee(slots)
    val copy = deepCopy()
    val text: String
    when (first.kind) {
        PrecipitationKind.snow -> {
            copy.current.condition = WeatherCondition.snow
            text = RadarNow.snowDescription(first.snowfall * 4)
        }
        PrecipitationKind.mixed -> {
            copy.current.condition = if (current.temperature <= 0) WeatherCondition.freezingRain else WeatherCondition.rain
            text = "Rain and snow"
        }
        PrecipitationKind.rain -> {
            val r = max(first.rain, first.precipitation) * 4
            copy.current.condition = if (r < 0.5) WeatherCondition.drizzle else WeatherCondition.rain
            text = if (r < 0.5) "Drizzle" else if (r < 2.5) "Light rain" else if (r < 7.6) "Moderate rain" else "Heavy rain"
        }
    }
    copy.observation?.conditionText = text
    return copy
}

/** Share of the blend's models (at least 3) with measurable rain (0.2 mm) in the hour holding now. */
val Forecast.modelWetShareNow: Double? get() = modelWetShare(current.time)

/** Share of the blend's models (at least 3) with measurable rain (0.2 mm) in the hour holding [time]. */
fun Forecast.modelWetShare(time: Epoch): Double? {
    val h = hourly.lastOrNull { it.time <= time } ?: return null
    if (time - h.time >= 3600) return null
    val n = h.modelCount ?: return null
    val w = h.modelsWet ?: return null
    return if (n >= 3) w.toDouble() / n else null
}

/**
 * Home rain gauges here caught nothing in the last hour, it's above freezing (the gauges aren't heated
 * and miss snow), and the radar over the spot shows nothing falling.
 */
val Forecast.localGaugesSayDry: Boolean
    get() = observation?.gaugesSayDry == true && current.temperature > 1 && radar?.isPrecipitating != true

/**
 * Stations and airports reporting rain that still say something about here. Light rain at a station
 * 20 km off doesn't outweigh home gauges here that caught nothing in the last hour (11 Dec, 8:46 am in
 * Milton: Burlington Pier, Hamilton and Pearson flipped the Stations chip to "Rain" while it was dry).
 * A report within `Observation.localRadiusKm` still counts.
 */
val Forecast.rainReportsHere: List<String>
    get() {
        val o = observation ?: return emptyList()
        val wet = o.nearbyWetStations
        if (wet.isNullOrEmpty()) return emptyList()
        if (o.gaugesSayDry && current.temperature > 1 &&
            (o.nearbyWetKm ?: Double.POSITIVE_INFINITY) > Observation.localRadiusKm) return emptyList()
        return wet
    }

/**
 * Stations and airports reporting snow that still say something about here. 25 Dec, 7:41 am in Milton:
 * Pearson (about 30 km) had a snow shower and Burlington Pier reported snow, a 0.2 cm/h echo crossed
 * the spot, and the card said "Flurries" while it was dry: every model had nothing this hour and the
 * air here was at 66-73%. Past `Observation.localRadiusKm`, a snow report counts only when the air here
 * is damp or some of the models have snow falling now. A report within that radius still counts.
 */
val Forecast.snowReportsHere: List<String>
    get() {
        val o = observation ?: return emptyList()
        val snow = o.nearbySnowStations
        if (snow.isNullOrEmpty()) return emptyList()
        val km = (o.stationReports ?: emptyList()).filter { it.name in snow }.minOfOrNull { it.distanceKm }
        if (km != null && km <= Observation.localRadiusKm) return snow
        val share = modelWetShareNow
        if ((current.humidity?.toDouble() ?: 100.0) < distantSnowHumidity && share != null && share == 0.0) return emptyList()
        return snow
    }

/** Below this humidity (%), with every model dry, snow reported past `Observation.localRadiusKm` is a shower elsewhere. */
const val distantSnowHumidity = 80.0

/**
 * A wet slot in the next hour that rests only on the models' own 15-minute rain (one model) while fewer
 * than half the blend's models have rain in that hour: no radar echo reaches it and no report says it's wet.
 */
fun Forecast.restsOnModelMinority(s: PrecipitationSlot, now: Epoch): Boolean {
    if (!s.isWet || !s.isMostlyRain || s.time >= now + 3600) return false
    val share = modelWetShare(s.time) ?: return false
    if (share >= modelsWetDrizzleShare) return false
    val echo = nowcastEvidence?.radarFirstEcho
    if (echo != null && echo < s.time + 900) return false
    return nowcastEvidence?.reportWet != true
}
/** Stations or airports within 40 km reporting rain or drizzle that make it "widespread". */
const val widespreadWetReports = 1 // one is enough: Milton 27 Nov 8:50 pm, see Nowcast.swift
/** Share of models wet now that, in damp air under cloud, says it's drizzling. */
const val modelsWetDrizzleShare = 0.5

/** Rain this many 15-minute slots away (an hour) counts as "due" for drizzle. */
const val drizzleLeadSlots = 4
/** Without a nearby drizzle report, the air must be at least this damp (%). */
const val damperDrizzleHumidity = 90.0
/** When two or more nearby stations report rain, slightly lower surface RH still counts. */
const val regionalWetHumidity = 86.0

/**
 * Flurries that the radar over the spot doesn't show (7 Dec, 4:05 pm in Milton: flurrying at 3.8° in
 * dry air, Pearson reporting snow showers, light echoes coming and going, card "Cloudy"). All together:
 * snow reported within 40 km in the last 90 minutes, air that keeps snow frozen here, some cloud, and
 * snow due within the hour or most models with snow falling now.
 */
fun Forecast.flurriesRadarCantSee(slots: List<PrecipitationSlot>): Forecast? {
    val c = current.condition
    if (c != WeatherCondition.overcast && c != WeatherCondition.mostlyCloudy && c != WeatherCondition.partlyCloudy) return null
    val station = snowReportsHere.firstOrNull() ?: return null
    if (!snowAirNow || radar?.isPrecipitating == true) return null
    val snowSoon = slots.take(drizzleLeadSlots).any { it.isWet && it.kind != PrecipitationKind.rain }
    if (!snowSoon && (modelWetShareNow ?: 0.0) < modelsWetDrizzleShare) return null
    val copy = deepCopy()
    copy.current.condition = WeatherCondition.snow
    copy.observation?.conditionText = "Flurries"
    copy.skySource = "snow reported at ${WeatherFormat.plainStationName(station)}, with snow showers about (radar can't see light flurries)"
    return copy
}

/**
 * Drizzle that neither the radar nor the 15-minute data shows (27 Nov, 10:36 am in Milton: drizzling,
 * card "Overcast", radar dry, "Rain starting in about 40 min"). Either says it is drizzling: an airport
 * or station within 40 km reports drizzle, with damp air and cloud here; or very damp air under cloud
 * with rain due within the hour.
 */
fun Forecast.drizzlingRadarCantSee(slots: List<PrecipitationSlot>): Forecast {
    val c = current.condition
    if (c != WeatherCondition.overcast && c != WeatherCondition.mostlyCloudy && c != WeatherCondition.partlyCloudy && c != WeatherCondition.fog) return this
    if (current.temperature <= -3 || current.temperature >= 15 || radar?.isPrecipitating == true) return this
    val rh = current.humidity?.toDouble() ?: return this
    val nearby = observation?.nearbyDrizzleStation
    val rainSoon = slots.take(drizzleLeadSlots).any { it.isWet && it.kind == PrecipitationKind.rain } &&
        rainDueIsBacked(slots)
    val wet = rainReportsHere
    // 1 Jan 2027, 3:11 pm in Milton: Campbellville (8 km) reported rain, 7 of 10 models wet, rain due in
    // 5 min, card "Overcast" at 87% (one report needed 90%). A report within 10 km with rain due this
    // hour counts like two farther ones (iOS `wetReportIsLocal`).
    val wetReportIsLocal = (observation?.nearbyWetKm ?: Double.POSITIVE_INFINITY) <= Observation.localRadiusKm
    val source = if (nearby != null && rh >= drizzleHumidity && c != WeatherCondition.partlyCloudy) {
        val km = observation?.nearbyDrizzleKm?.let { ", ${WeatherFormat.roughDistance(it)} away" } ?: ""
        "drizzle reported at $nearby$km (radar can't see drizzle)"
    } else if (wet.size >= widespreadWetReports && (modelWetShareNow ?: 0.0) >= modelsWetDrizzleShare &&
        current.temperature > 1 &&
        rh >= (if (wet.size >= 2 || (rainSoon && wetReportIsLocal)) regionalWetHumidity else damperDrizzleHumidity) &&
        c != WeatherCondition.partlyCloudy) {
        "light rain reported at ${wet.take(2).joinToString(" and ")} (radar can't see it here)"
    } else if (rainSoon && rh >= damperDrizzleHumidity && c != WeatherCondition.partlyCloudy) {
        "damp air with rain due within the hour (radar can't see drizzle)"
    } else if ((modelWetShareNow ?: 0.0) >= modelsWetDrizzleShare && current.temperature > 1 &&
        rh >= damperDrizzleHumidity && c != WeatherCondition.partlyCloudy) {
        "most forecast models have light rain falling now (radar can't see drizzle)"
    } else return this
    val copy = deepCopy()
    val freezing = current.temperature <= 0
    copy.current.condition = if (freezing) WeatherCondition.freezingDrizzle else WeatherCondition.drizzle
    copy.observation?.conditionText = if (freezing) "Freezing drizzle" else "Drizzle"
    copy.skySource = source
    return copy
}

/**
 * Whether rain "due within the hour" rests on more than a radar guess (iOS `rainDueIsBacked`). 11 Dec,
 * 7:03 am in Milton: RainViewer's radar motion put light rain 10 minutes away, every model and all 5 rain
 * gauges were dry, and the card said "Drizzle". It wasn't. Radar motion and Xweather's minutely forecast
 * move echoes along; they can't tell drizzle is falling here now. The models' own 15-minute rain, a
 * national radar's extrapolation or a wet family report can back the clue. With no note of the sources,
 * the slots are the models' own.
 */
fun Forecast.rainDueIsBacked(slots: List<PrecipitationSlot>): Boolean {
    val ev = nowcastEvidence ?: return true
    val start = slots.firstOrNull()?.time ?: return true
    val end = start + drizzleLeadSlots * 900
    val m = ev.modelFirstWet
    if (m != null && m < end && ev.modelKind != Nowcast.Kind.snow) return true
    val e = ev.radarFirstEcho
    if (ev.radarSource in nationalRadarSources && e != null && e < end) return true
    if (ev.reportWet == true) return true
    return ev.radarSource == null
}

/** Below this many mm an hour, rain is drizzle (the Now card's own line). */
const val drizzleRate = 0.5

/** Rain in mm an hour at this slot's pace. */
val PrecipitationSlot.hourlyRate: Double get() = max(rain, precipitation) * 4

/** What precipitation is doing over the next two hours, or null when it stays dry. */
fun Forecast.nowcast(now: Epoch = nowEpoch()): Nowcast? {
    val slots = nowcastSlots(now)
    if (slots.isEmpty()) return null
    if (slots[0].isWet) {
        val run = slots.takeWhile { it.isWet }
        val kind = Nowcast.kind(run)
        // Drizzle on the card with rain on its way: say so, not "Rain stopping in..." under "Drizzle".
        if (kind == Nowcast.Kind.rain && current.condition == WeatherCondition.drizzle && slots[0].hourlyRate < drizzleRate) {
            val heavier = run.drop(1).firstOrNull { it.hourlyRate >= drizzleRate }
            if (heavier != null) return Nowcast(kind, Nowcast.Change.Heavier(Nowcast.minutes(now, heavier.time)))
        }
        // When slots[0] was only filled from a live station/radar condition and neither models nor
        // radar extrapolation have any precipitation after it, don't invent a stopping time at
        // the end of the current 15-minute clock bucket.
        val rawFirstWet = minutely
            .filter { it.time + 900 > now && it.time < now + nowcastWindow }
            .minByOrNull { it.time }?.isWet == true
        if (!rawFirstWet && slots.drop(1).none { it.isWet }) {
            return Nowcast(kind, Nowcast.Change.Now)
        }
        val dryIndex = slots.indexOfFirst { !it.isWet }
        if (dryIndex < 0) return Nowcast(kind, Nowcast.Change.Continuing)
        // Wet again later in the two hours: "On and off rain", with the dry break's times.
        val back = slots.drop(dryIndex).firstOrNull { it.isWet }
        return Nowcast(kind, Nowcast.Change.Stopping(Nowcast.minutes(now, slots[dryIndex].time)),
            back?.let { Nowcast.minutes(now, it.time) })
    }
    val start = slots.indexOfFirst { it.isWet }
    if (start < 0) return null
    val run = slots.drop(start).takeWhile { it.isWet }
    // Radar that shows nothing coming (or didn't answer) leaves only the models' timing.
    val unconfirmed = nowcastEvidence?.let { it.radarFirstEcho == null && it.reportWet != true } ?: false
    return Nowcast(Nowcast.kind(run), Nowcast.Change.Starting(Nowcast.minutes(now, startTime(slots[start], now))), unconfirmed = unconfirmed)
}

/**
 * When rain or snow starts within a wet 15-minute slot: the radar's 6-minute frame when its first
 * echo falls inside the slot, otherwise the slot's start (same as iOS `startTime(of:after:)`).
 */
fun Forecast.startTime(slot: PrecipitationSlot, now: Epoch): Epoch {
    val echo = nowcastEvidence?.radarFirstEcho
    return if (echo != null && echo >= slot.time && echo < slot.time + 900 && echo > now) echo else slot.time
}

/** When a "rain starting soon" notification is worth sending. */
object RainHeadsUp {
    const val lookAhead = 60
    const val quietPeriod = 3.0 * 3600

    /**
     * Rain starting later than [lookAhead] but within Next 2 hours: when to send its heads-up (20
     * minutes before) and when it starts, so it comes on time even if no background check runs then.
     */
    fun plannedSoon(nowcast: Nowcast?, now: Epoch = nowEpoch()): Pair<Epoch, Epoch>? {
        val c = nowcast?.change as? Nowcast.Change.Starting ?: return null
        if (c.minutes <= lookAhead || nowcast.unconfirmed) return null
        val start = now + c.minutes * 60.0
        return (start - 20 * 60) to start
    }

    /** How long a Now card that said rain, drizzle or snow keeps "starting soon" heads-ups away. */
    const val shownWetHolds = 45.0 * 60

    /**
     * [shownWet]: the app showed rain, drizzle or snow falling here within [shownWetHolds].
     * [quietPeriod]: the cooldown from the "Rain & storm frequency" setting.
     */
    fun shouldNotify(
        nowcast: Nowcast?,
        lastNotified: Epoch?,
        now: Epoch = nowEpoch(),
        shownWet: Boolean = false,
        quietPeriod: Double = RainHeadsUp.quietPeriod,
    ): Nowcast? {
        if (shownWet) return null
        val c = nowcast?.change as? Nowcast.Change.Starting ?: return null
        if (c.minutes > lookAhead) return null
        if (lastNotified != null && now - lastNotified < quietPeriod) return null
        return nowcast
    }

    /** Up to `maxCount` distinct upcoming wet windows between `from` and `within` hours ahead. */
    fun upcomingWetWindows(
        hourly: List<HourlyForecast>,
        now: Epoch = nowEpoch(),
        from: Double = 0.0,
        within: Int = 24,
        gap: Double = 2.0 * 3600,
        maxCount: Int = 3,
    ): List<Pair<Epoch, Boolean>> {
        fun wet(h: HourlyForecast): Boolean {
            val amount = (h.precipitation ?: 0.0) >= 0.3 || (h.rain ?: 0.0) >= 0.3 || (h.snowfall ?: 0.0) >= 0.3
            if (!amount) return false
            val n = h.modelCount
            val w = h.modelsWet
            if (n != null && n > 0 && w != null) return w.toDouble() / n >= 0.6
            return (h.precipitationProbability ?: 100.0) >= 60
        }
        val sorted = hourly.sortedBy { it.time }
        val startAfter = now + from
        val end = now + within * 3600.0
        val result = mutableListOf<Pair<Epoch, Boolean>>()
        var wasWet = false
        var lastDryAt: Epoch? = now
        val current = sorted.lastOrNull { it.time <= now }
        if (current != null && current.time + 3600 > now) {
            wasWet = wet(current)
            if (wasWet) lastDryAt = null
        }
        for (h in sorted) {
            if (h.time <= now || h.time > end) continue
            val isWet = wet(h)
            if (isWet) {
                val enoughDryGap = lastDryAt?.let { h.time - it >= gap } ?: false
                if (!wasWet && h.time > startAfter && (result.isEmpty() || enoughDryGap)) {
                    result += h.time to ((h.snowfall ?: 0.0) > 0 && (h.rain ?: 0.0) < 0.3)
                    if (result.size >= maxCount) break
                }
                wasWet = true
                lastDryAt = null
            } else {
                if (wasWet || lastDryAt == null) lastDryAt = h.time
                wasWet = false
            }
        }
        return result
    }

    /** The first wet hour, between `from` seconds and `within` hours ahead, that most models agree on. */
    fun upcomingWetHour(hourly: List<HourlyForecast>, now: Epoch = nowEpoch(), from: Double = 0.0,
                        within: Int = 6): Pair<Epoch, Boolean>? =
        upcomingWetWindows(hourly, now, from, within, maxCount = 1).firstOrNull()
}

/** Daily morning forecast briefing scheduled ahead for the next 7:30 AM local window. */
object MorningBriefing {
    data class Message(val title: String, val body: String, val dayKey: String, val fireAt: Epoch)

    fun next(forecast: Forecast, hour: Int = 7, minute: Int = 30, now: Epoch = nowEpoch()): Message? {
        val cal = forecast.cal
        val todayTarget = cal.settingHour(now, hour, minute)
        val fireAt = if (todayTarget > now + 60) todayTarget else cal.addingDays(todayTarget, 1)
        val day = forecast.daily.firstOrNull { cal.isSameDay(it.date, fireAt) } ?: return null
        val dayKey = AccuracyLog.dayString(fireAt, cal.zone)
        val title = "Today: ${day.summary ?: day.condition.description} · ${WeatherFormat.temperature(day.high)} / ${WeatherFormat.temperature(day.low)}"
        val notes = mutableListOf<String>()
        val prevDayDate = cal.addingDays(day.date, -1)
        val prevDay = forecast.daily.firstOrNull { cal.isSameDay(it.date, prevDayDate) }
        val diffC = if (prevDay != null) day.high - prevDay.high else forecast.changeSinceYesterday(fireAt)
        if (diffC != null && kotlin.math.abs(diffC) >= 3.0) {
            val scale = if (UnitSettings.current.temperature == TemperatureUnit.fahrenheit) 1.8 else 1.0
            val shown = (kotlin.math.abs(diffC) * scale).rndInt()
            if (shown > 0) {
                val dir = if (diffC > 0) "warmer" else "colder"
                notes += "$shown° $dir than yesterday"
            }
        }
        val pop = day.precipitationProbability
        if (pop != null && pop >= 20) {
            val rounded = ((pop / 10.0).rndInt()) * 10
            notes += "$rounded% chance of ${day.precipitationKind.noun}"
        } else {
            notes += "Dry day expected"
        }
        val gust = day.windGustsMax
        if (gust != null && gust >= 45) notes += "gusts to ${WeatherFormat.wind(gust)}"
        if (day.low <= 0) notes += "freezing tonight"
        else day.uvIndexMax?.takeIf { it >= 6 }?.let { notes += "high UV (${it.rndInt()})" }
        val joined = notes.joinToString(" · ")
        val body = joined.replaceFirstChar { it.uppercase() } + "."
        return Message(title, body, dayKey, fireAt)
    }
}

package com.khanweather.core

import kotlinx.serialization.Serializable

/**
 * Keeps score of Next 2 hours at the user's own location. Each refresh notes the call the card made
 * (rain due or dry) and what was seen on the ground: the nearby home rain gauges, the radar and the
 * user's own reports. Two hours later each call is graded against what came after it.
 *
 * Asked for on 13 Dec after 7:18 am in Milton: the card said "Dry for at least the next 2 hours",
 * the radar showed rain over the town and five home gauges caught nothing, and there was no way to
 * tell afterwards how often the card is right here. Same as iOS `RainScorecard`.
 */
@Serializable
data class RainScorecard(
    val calls: MutableList<Call> = mutableListOf(),
    val samples: MutableList<Sample> = mutableListOf(),
) {
    /** What Next 2 hours said at one moment: rain or snow due within two hours, else dry. */
    @Serializable
    data class Call(val time: Epoch, val latitude: Double, val longitude: Double, val wet: Boolean)

    /** What the ground and the radar showed at one refresh. */
    @Serializable
    data class Sample(
        val time: Epoch,
        val latitude: Double,
        val longitude: Double,
        /** Most rain any nearby home gauge caught in the last hour (mm), and how many gauges reported. */
        val gaugeMm: Double? = null,
        val gauges: Int? = null,
        /** The radar showed rain or snow over the spot now (null: no radar answer). */
        val radarWet: Boolean? = null,
        /** The user's own report in effect and when they made it. */
        val reportWet: Boolean? = null,
        val reportTime: Epoch? = null,
    )

    enum class Verdict { right, missedRain, falseAlarm, unclear }

    /** One graded call and why. [radarOnly]: the ground stayed dry while the radar showed rain. */
    data class Graded(val call: Call, val verdict: Verdict, val reason: String?, val radarOnly: Boolean)

    data class Summary(
        var right: Int = 0,
        var missedRain: Int = 0,
        var falseAlarm: Int = 0,
        var unclear: Int = 0,
        /** Calls where the ground stayed dry but the radar showed rain. */
        var radarOnly: Int = 0,
    ) {
        /** Calls with a clear answer. */
        val checked: Int get() = right + missedRain + falseAlarm
    }

    /** Notes what the card says now and what the ground and radar show, from the forecast on screen. */
    fun record(forecast: Forecast, now: Epoch = nowEpoch()) {
        val lat = forecast.location.latitude
        val lon = forecast.location.longitude
        val wetDue = forecast.nowcast(now) != null
        if (wetDue || forecast.dryHeadline(now) != null) {
            val last = calls.lastOrNull()
            val moved = last?.let { km(it.latitude, it.longitude, lat, lon) > NEAR_KM } ?: true
            if (last == null || moved || last.wet != wetDue || now - last.time >= CALL_GAP) {
                calls.add(Call(now, lat, lon, wetDue))
            }
        }
        val sample = sample(forecast, now)
        val lastSample = samples.lastOrNull()
        val reportChanged = lastSample?.let { it.reportTime != sample.reportTime || it.reportWet != sample.reportWet } ?: true
        if (lastSample == null || reportChanged || now - lastSample.time >= SAMPLE_GAP) samples.add(sample)
        val cutoff = now - KEEP_DAYS * 86_400.0
        calls.removeAll { it.time < cutoff }
        samples.removeAll { it.time < cutoff }
    }

    /** The call's grade once its two hours (and a little after, for the gauges) are over; null before. */
    fun grade(call: Call, now: Epoch = nowEpoch()): Graded? {
        val end = call.time + WINDOW
        if (now < end + 15 * 60) return null
        val near = samples.filter { km(it.latitude, it.longitude, call.latitude, call.longitude) <= NEAR_KM }
        // The user's own reports made after the call and within its two hours.
        val reports = mutableMapOf<Epoch, Boolean>()
        for (s in near) {
            val t = s.reportTime ?: continue
            val wet = s.reportWet ?: continue
            if (t > call.time && t <= end) reports[t] = wet
        }
        val reportWet = reports.values.contains(true)
        val reportDry = reports.values.contains(false)
        // A gauge's last hour, read 45 min to 2 h 15 min after the call, sits mostly inside its two hours.
        val gaugeReads = near.filter { it.gaugeMm != null && it.time >= call.time + 45 * 60 && it.time <= end + 15 * 60 }
        val wettest = gaugeReads.mapNotNull { it.gaugeMm }.maxOrNull()
        val gaugeWet = (wettest ?: 0.0) >= WET_GAUGE_MM
        val gaugeDry = !gaugeWet && gaugeReads.any { (it.gauges ?: 0) >= 2 && (it.gaugeMm ?: 1.0) == 0.0 }
        val radarWet = near.any { it.time > call.time && it.time <= end && it.radarWet == true }

        val groundWet = reportWet || (gaugeWet && !reportDry)
        val groundDry = !groundWet && (reportDry || gaugeDry)
        val reason = when {
            groundWet -> if (reportWet) "Your report said rain" else "Gauges caught ${WeatherFormat.rainAmount(wettest ?: 0.0)}"
            groundDry -> if (reportDry) "Your report said dry" else "Gauges caught nothing"
            else -> null
        }
        val verdict = when {
            groundWet -> if (call.wet) Verdict.right else Verdict.missedRain
            groundDry -> if (call.wet) Verdict.falseAlarm else Verdict.right
            else -> Verdict.unclear
        }
        return Graded(call, verdict, reason, groundDry && radarWet)
    }

    /** Every call that can be graded, newest first. */
    fun graded(now: Epoch = nowEpoch()): List<Graded> = calls.asReversed().mapNotNull { grade(it, now) }

    fun summary(now: Epoch = nowEpoch()): Summary {
        val s = Summary()
        for (g in graded(now)) {
            when (g.verdict) {
                Verdict.right -> s.right++
                Verdict.missedRain -> s.missedRain++
                Verdict.falseAlarm -> s.falseAlarm++
                Verdict.unclear -> s.unclear++
            }
            if (g.radarOnly) s.radarOnly++
        }
        return s
    }

    companion object {
        const val KEEP_DAYS = 14
        /** A new call is noted at most this often, unless the card changes its mind. */
        const val CALL_GAP = 30 * 60.0
        /** A new sample is noted at most this often, unless a report changes. */
        const val SAMPLE_GAP = 10 * 60.0
        /** The span a call speaks for. */
        const val WINDOW = 2 * 3600.0
        /** Samples count for a call only this close to where it was made. */
        const val NEAR_KM = 3.0
        /** A gauge catching this much in an hour (mm) means it rained. */
        const val WET_GAUGE_MM = 0.2
        /** Station readings older than this when sampled don't count. */
        const val GAUGE_MAX_AGE = 30 * 60.0

        fun sample(f: Forecast, now: Epoch): Sample {
            val o = f.observation
            val n = o?.rainGauges ?: 0
            val mm = o?.rainLastHourMm
            val gaugesFresh = o != null && n > 0 && mm != null && now - o.observedAt <= GAUGE_MAX_AGE
            val ev = f.nowcastEvidence
            val echo = ev?.radarFirstEcho
            val radarWet = when {
                f.radar?.isPrecipitating == true -> true
                echo != null && echo <= now + 6 * 60 -> true
                ev?.radarSource != null -> false
                else -> null
            }
            val mine = ev?.reportMine == true && ev?.reportWet != null
            return Sample(
                time = now,
                latitude = f.location.latitude,
                longitude = f.location.longitude,
                gaugeMm = if (gaugesFresh) mm else null,
                gauges = if (gaugesFresh) n else null,
                radarWet = radarWet,
                reportWet = if (mine) ev?.reportWet else null,
                reportTime = if (mine) ev?.reportTime else null,
            )
        }

        fun km(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double =
            distanceKm(Coordinate(lat1, lon1), Coordinate(lat2, lon2))
    }
}

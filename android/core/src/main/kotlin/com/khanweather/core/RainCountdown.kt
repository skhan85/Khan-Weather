package com.khanweather.core

/**
 * What the lock-screen rain countdown shows: rain (or snow) starting or ending at a time, read
 * from the same nowcast as the "Rain starting in" line and the heads-up notification. Mirrors
 * the iPhone app's RainCountdown, which drives its Live Activity; on Android it drives an
 * ongoing notification with a running timer.
 */
data class RainCountdown(
    val kind: Nowcast.Kind,
    val phase: Phase,
    /** When it starts or ends; null while [Phase.ongoing]. */
    val at: Epoch?,
    /** When this was worked out, the start of the countdown. */
    val updated: Epoch,
    /** Drizzle now, heavier rain at [at]. */
    val drizzleNow: Boolean = false,
    /** Confidence in the arrival/ending time and ±minutes uncertainty window. */
    val confidence: ForecastConfidence? = null,
    val uncertaintyMinutes: Int? = null,
) {
    enum class Phase {
        /** Dry now, wet at [at]. */
        starting,
        /** Wet now, dry at [at]. */
        ending,
        /** Wet now and for the whole two-hour window; no time to count to. */
        ongoing,
    }

    /** Whether a new countdown should appear for this. Only rain on the way starts one. */
    val startsCountdown: Boolean get() = phase == Phase.starting

    /** "Rain starting in", "Snow ending in", "Rain for at least the next 2 hours". */
    val title: String
        get() = when (phase) {
            Phase.starting -> "${kind.noun} starting in"
            Phase.ending -> "${kind.noun} ending in"
            Phase.ongoing -> "${kind.noun} for at least the next 2 hours"
        }

    /** A line under the title, when there's something to add. */
    val subtitle: String?
        get() {
            val parts = mutableListOf<String>()
            if (drizzleNow) parts.add("Drizzle now")
            else if (phase == Phase.ending) parts.add("${kind.noun} now")
            val w = uncertaintyMinutes
            val c = confidence
            if (w != null && c != null && phase != Phase.ongoing) {
                val label = when (c) {
                    ForecastConfidence.sure -> "high confidence"
                    ForecastConfidence.fair -> "moderate confidence"
                    ForecastConfidence.unsure -> "low confidence"
                }
                parts.add("±$w min ($label)")
            }
            return if (parts.isEmpty()) null else parts.joinToString(" · ")
        }

    /** After this the countdown is out of date: a quarter hour past the change, or past the window while it rains on. */
    val staleAfter: Epoch
        get() = (at ?: (updated + nowcastWindow - 900)) + 900

    companion object {
        /** Only count down to rain this close; further out the forecast moves too much to put a clock on it. */
        const val startWithin = RainHeadsUp.lookAhead

        /** The countdown for a nowcast, or null when there's nothing to show (dry, or rain too far off). */
        fun from(nowcast: Nowcast?, motionQuality: Double? = null, now: Epoch = nowEpoch()): RainCountdown? {
            nowcast ?: return null
            // No countdown for a start only the models time (`Nowcast.unconfirmed`).
            if (nowcast.unconfirmed) return null
            // A ± window only when the radar track's quality is known, as on iPhone.
            fun assess(minutes: Int): Pair<ForecastConfidence?, Int?> {
                val q = motionQuality ?: return Pair(null, null)
                val w = RadarMotion.arrivalWindowMinutes(q, minutes)
                val c = when {
                    w <= 5 -> ForecastConfidence.sure
                    w <= 10 -> ForecastConfidence.fair
                    else -> ForecastConfidence.unsure
                }
                return c to w
            }
            return when (val c = nowcast.change) {
                is Nowcast.Change.Starting ->
                    if (c.minutes <= startWithin) {
                        val (conf, w) = assess(c.minutes)
                        RainCountdown(nowcast.kind, Phase.starting, now + c.minutes * 60.0, now, confidence = conf, uncertaintyMinutes = w)
                    } else null
                is Nowcast.Change.Heavier ->
                    if (c.minutes <= startWithin) {
                        val (conf, w) = assess(c.minutes)
                        RainCountdown(Nowcast.Kind.rain, Phase.starting, now + c.minutes * 60.0, now, drizzleNow = true, confidence = conf, uncertaintyMinutes = w)
                    } else null
                is Nowcast.Change.Stopping -> {
                    val (conf, w) = assess(c.minutes)
                    RainCountdown(nowcast.kind, Phase.ending, now + c.minutes * 60.0, now, confidence = conf, uncertaintyMinutes = w)
                }
                Nowcast.Change.Continuing -> RainCountdown(nowcast.kind, Phase.ongoing, null, now, confidence = ForecastConfidence.sure)
                Nowcast.Change.Now -> null
            }
        }
    }
}

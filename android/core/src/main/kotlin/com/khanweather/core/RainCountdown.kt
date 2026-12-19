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
        get() = when {
            drizzleNow -> "Drizzle now"
            phase == Phase.ending -> "${kind.noun} now"
            else -> null
        }

    /** After this the countdown is out of date: a quarter hour past the change, or past the window while it rains on. */
    val staleAfter: Epoch
        get() = (at ?: (updated + nowcastWindow - 900)) + 900

    companion object {
        /** Only count down to rain this close; further out the forecast moves too much to put a clock on it. */
        const val startWithin = RainHeadsUp.lookAhead

        /** The countdown for a nowcast, or null when there's nothing to show (dry, or rain too far off). */
        fun from(nowcast: Nowcast?, now: Epoch = nowEpoch()): RainCountdown? {
            nowcast ?: return null
            return when (val c = nowcast.change) {
                is Nowcast.Change.Starting ->
                    if (c.minutes <= startWithin) RainCountdown(nowcast.kind, Phase.starting, now + c.minutes * 60.0, now) else null
                is Nowcast.Change.Heavier ->
                    if (c.minutes <= startWithin) RainCountdown(Nowcast.Kind.rain, Phase.starting, now + c.minutes * 60.0, now, drizzleNow = true) else null
                is Nowcast.Change.Stopping -> RainCountdown(nowcast.kind, Phase.ending, now + c.minutes * 60.0, now)
                Nowcast.Change.Continuing -> RainCountdown(nowcast.kind, Phase.ongoing, null, now)
                Nowcast.Change.Now -> null
            }
        }
    }
}

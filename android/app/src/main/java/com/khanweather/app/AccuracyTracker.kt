package com.khanweather.app

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.TrackChanges
import androidx.compose.material.icons.filled.Umbrella
import androidx.compose.material.icons.filled.WbSunny
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.khanweather.core.*
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.Json
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/**
 * Writes down tomorrow's forecast from each model, and later checks it against what Environment
 * Canada's nearest climate station (or the local station readings) recorded. Runs for the
 * current location only. Port of the iOS AccuracyTracker.swift.
 */
object AccuracyTracker {
    private const val LOG_KEY = "accuracyLog"
    private const val LAST_RUN_KEY = "accuracyLastRun"
    private const val LOCAL_KEY = "accuracyLocalRanges"
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }
    private val rangesSerializer = MapSerializer(String.serializer(), AccuracyLog.LocalRange.serializer())

    var log: AccuracyLog
        get() = Prefs.prefs.getString(LOG_KEY, null)?.let { runCatching { json.decodeFromString(AccuracyLog.serializer(), it) }.getOrNull() } ?: AccuracyLog()
        set(v) { Prefs.prefs.edit().putString(LOG_KEY, json.encodeToString(AccuracyLog.serializer(), v)).apply() }

    private var localRanges: Map<String, AccuracyLog.LocalRange>
        get() = Prefs.prefs.getString(LOCAL_KEY, null)?.let { runCatching { json.decodeFromString(rangesSerializer, it) }.getOrNull() } ?: emptyMap()
        set(v) { Prefs.prefs.edit().putString(LOCAL_KEY, json.encodeToString(rangesSerializer, v)).apply() }

    /** Notes the day's temperature range from a nearby station (up to 25 km away when no hyperlocal reading exists). */
    private fun recordObservation(obs: Observation?, shown: Double, zone: ZoneId, now: Epoch) {
        if (obs == null) return
        val sample = when {
            obs.isLocal && shown.isFinite() -> shown
            (obs.distanceKm ?: Double.POSITIVE_INFINITY) <= 25.0 && obs.temperature.isFinite() -> obs.temperature
            else -> return
        }
        val today = AccuracyLog.dayString(now, zone)
        val night = AccuracyLog.LocalRange.isNight(now, zone)
        val ranges = localRanges.toMutableMap()
        val existing = ranges[today]
        if (existing != null) existing.add(sample, obs.stationName, night)
        else ranges[today] = AccuracyLog.LocalRange.start(today, sample, obs.stationName, night)
        // Keep about two weeks.
        val oldest = AccuracyLog.dayString(now, zone, offsetDays = -14)
        localRanges = ranges.filterKeys { it >= oldest }
    }

    @Synchronized private fun claimRun(now: Epoch): Boolean {
        val last = Prefs.prefs.getLong(LAST_RUN_KEY, 0L).toDouble()
        if (now - last < 3 * 3600) return false
        Prefs.prefs.edit().putLong(LAST_RUN_KEY, now.toLong()).apply()
        return true
    }

    suspend fun update(forecast: Forecast, now: Epoch = nowEpoch()) {
        val zone = forecast.cal.zone
        val location = forecast.location
        synchronized(this) { recordObservation(forecast.observation, forecast.current.temperature, zone, now) }
        val tomorrow = AccuracyLog.dayString(now, zone, offsetDays = 1)
        // The app's own numbers for tomorrow, the first time they're seen today (kept even when the
        // models' are written down later, see AccuracyLog.record).
        forecast.appTomorrow(now)?.let { (high, low) ->
            synchronized(this) {
                val l = this.log
                if (l.forecasts.none { it.day == tomorrow && it.appHigh != null }) {
                    l.record(AccuracyLog.Forecast(tomorrow, emptyMap(), emptyMap(), high, low))
                    this.log = l
                }
            }
        }
        if (!claimRun(now)) return
        val log = this.log
        val today = AccuracyLog.dayString(now, zone)

        if (log.forecasts.none { it.day == tomorrow && it.highs.isNotEmpty() }) {
            val rows = runCatching { ModelComparisonProvider().days(location) }.getOrNull()
            if (rows != null) {
                val next = rows.filter { AccuracyLog.dayString(it.date, zone) == tomorrow }
                val highs = mutableMapOf<String, Double>(); val lows = mutableMapOf<String, Double>()
                for (row in next) {
                    row.high?.let { highs[row.model.raw] = it }
                    row.low?.let { lows[row.model.raw] = it }
                }
                if (highs.isNotEmpty()) {
                    val existing = log.forecasts.firstOrNull { it.day == tomorrow }
                    if (existing != null && existing.highs.isEmpty()) { existing.highs = highs; existing.lows = lows }
                    else log.record(AccuracyLog.Forecast(tomorrow, highs, lows))
                }
            }
        }

        // Climate stations post a day's record the next morning or so; try the three oldest open days.
        // A day the climate station still hasn't posted after a full extra day falls back to the
        // local readings, if they covered the night and the day.
        val ranges = localRanges
        for (day in log.unscoredDays(before = today).takeLast(3)) {
            val seen = runCatching { ClimateDailyProvider().observed(day, location) }.getOrNull()
            val local = ranges[day]
            if (seen != null) log.record(seen)
            else if (local != null && local.usable(today)) log.record(AccuracyLog.Observed(day, local.high, local.low, local.station))
        }
        this.log = log
    }
}

/** "How we did yesterday: we said 4° / -2°, it was 5° / -1°", or null before a day is checked. */
fun AccuracyTracker.howWeDidLine(zone: ZoneId, now: Epoch = nowEpoch()): String? {
    val today = AccuracyLog.dayString(now, zone)
    return log.latestAppCheck(today)?.let { AccuracyLog.checkLine(it, today) }
}

/** Keeps the Next 2 hours scorecard for the user's current location (see `RainScorecard`). Port of the iOS RainScorecardStore. */
object RainScorecardStore {
    private const val KEY = "rainScorecard"
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }
    private var cached: RainScorecard? = null

    val card: RainScorecard
        @Synchronized get() = cached ?: (Prefs.prefs.getString(KEY, null)
            ?.let { runCatching { json.decodeFromString(RainScorecard.serializer(), it) }.getOrNull() }
            ?: RainScorecard()).also { cached = it }

    /** A copy for the screen, so a refresh noting a new call can't change it mid-draw. */
    @Synchronized fun snapshot(): RainScorecard = card.let { RainScorecard(it.calls.toMutableList(), it.samples.toMutableList()) }

    /** Called on every redraw of the forecast on screen; saves only when something new was noted. */
    @Synchronized fun record(forecast: Forecast, now: Epoch = nowEpoch()) {
        val card = card
        val before = card.calls.size to card.samples.size
        val firstBefore = card.samples.firstOrNull()?.time
        card.record(forecast, now)
        if (before != (card.calls.size to card.samples.size) || firstBefore != card.samples.firstOrNull()?.time) {
            Prefs.prefs.edit().putString(KEY, json.encodeToString(RainScorecard.serializer(), card)).apply()
        }
    }
}

/** How close each model's day-ahead high and low have been to what was recorded. */
@Composable
fun AccuracyScreen() {
    val log = remember { AccuracyTracker.log }
    var windowDays by remember { mutableStateOf(30) }
    val scores = remember(log, windowDays) { log.scores(days = windowDays) }
    val app = remember(log, windowDays) { log.appScoreDetail(days = windowDays) }
    Column(Modifier.verticalScroll(rememberScrollState()).padding(vertical = 8.dp)) {
        RainScorecardSection()
        Section("Model performance & history", Icons.Filled.TrackChanges) {
            Row(Modifier.fillMaxWidth().padding(bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                listOf(7, 30, 90).forEach { days ->
                    val selected = windowDays == days
                    androidx.compose.material3.FilterChip(
                        selected = selected,
                        onClick = { windowDays = days },
                        label = { Text("${days}d", style = style(12.sp, FontWeight.Bold)) },
                    )
                }
            }
            if (scores.isEmpty() && app == null) {
                Text("Khan Weather writes down tomorrow's forecast from every model each day, then checks it against Environment Canada's nearest climate station or nearby station readings. Results show here after the first day is checked, usually within two days.",
                    style = style(15.sp, FontWeight.Medium))
            } else {
                app?.let { a ->
                    Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Filled.WbSunny, null, tint = Gold, modifier = Modifier.width(26.dp))
                        Column(Modifier.weight(1f)) {
                            Text("Khan Weather", style = style(15.sp, FontWeight.Black))
                            Text("${a.days}d · ${(a.within2C * 100).toInt()}% within 2° · RMSE ${error(a.rmse)}", style = style(12.sp, color = Color.White.copy(alpha = 0.7f)))
                        }
                        Column(horizontalAlignment = Alignment.End) {
                            Text("High ±${error(a.highError)}", style = style(12.sp, FontWeight.SemiBold))
                            Text("Low ±${error(a.lowError)}", style = style(12.sp, FontWeight.SemiBold))
                        }
                    }
                    RowDivider()
                }
                scores.forEachIndexed { rank, score ->
                    Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("${rank + 1}", style = style(17.sp, FontWeight.Black, if (rank == 0) Gold else Color.White.copy(alpha = 0.7f)),
                            modifier = Modifier.width(26.dp))
                        Column(Modifier.weight(1f)) {
                            val badge = if (rank == 0) " · Best locally" else ""
                            Text("${score.model.displayName}$badge", style = style(15.sp, FontWeight.Bold))
                            Text("${score.days}d · ${(score.within2C * 100).toInt()}% within 2° · RMSE ${error(score.rmse)}", style = style(12.sp, color = Color.White.copy(alpha = 0.7f)))
                        }
                        Column(horizontalAlignment = Alignment.End) {
                            Text("High ±${error(score.highError)}", style = style(12.sp, FontWeight.SemiBold))
                            Text("Low ±${error(score.lowError)}", style = style(12.sp, FontWeight.SemiBold))
                        }
                    }
                    if (rank < scores.size - 1) RowDivider()
                }
            }
        }
        val station = log.observed.lastOrNull()?.let { " Checked against ${it.station}." } ?: ""
        Text("Tracks your current location over the last ${AccuracyLog.KEEP_DAYS} days.$station Smaller is better.",
            style = style(12.sp, color = Color.White.copy(alpha = 0.8f)), modifier = Modifier.padding(horizontal = 32.dp).padding(bottom = 14.dp))
    }
}

/** An error in the user's temperature unit, one decimal. */
private fun error(celsius: Double): String {
    val value = if (UnitSettings.current.temperature != TemperatureUnit.celsius) celsius * 9 / 5 else celsius
    return fmt("%.1f°", value)
}

/** Next 2 hours, graded two hours later against your reports, the home gauges and the radar. */
@Composable
private fun RainScorecardSection() {
    val now = remember { nowEpoch() }
    val card = remember { RainScorecardStore.snapshot() }
    val summary = remember(card) { card.summary(now) }
    val recent = remember(card) { card.graded(now).take(8) }
    val timeFormat = remember { DateTimeFormatter.ofPattern("EEE h:mm a", Locale.getDefault()) }
    Section("Rain calls, next 2 hours", Icons.Filled.Umbrella) {
        if (recent.isEmpty()) {
            Text("Khan Weather writes down what Next 2 hours says each time it refreshes here, then checks it two hours later against your own reports and the nearby home rain gauges. Results show here once the app has been open again after the first two hours.",
                style = style(15.sp, FontWeight.Medium))
        } else {
            Text(if (summary.checked == 0) "No calls checked yet" else "${summary.right} of ${summary.checked} calls right",
                style = style(17.sp, FontWeight.Black, Gold))
            Text(rainTally(summary), style = style(12.sp, color = Color.White.copy(alpha = 0.7f)),
                modifier = Modifier.padding(bottom = 6.dp))
            RowDivider()
            recent.forEachIndexed { i, g ->
                Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        val time = Instant.ofEpochMilli((g.call.time * 1000).toLong()).atZone(ZoneId.systemDefault())
                        Text(timeFormat.format(time), style = style(15.sp, FontWeight.Bold))
                        Text(if (g.call.wet) "Said rain" else "Said dry", style = style(12.sp, color = Color.White.copy(alpha = 0.7f)))
                    }
                    Column(horizontalAlignment = Alignment.End) {
                        Text(verdictText(g.verdict), style = style(12.sp, FontWeight.SemiBold, verdictColor(g.verdict)))
                        g.reason?.let { Text(it, style = style(11.sp, color = Color.White.copy(alpha = 0.7f))) }
                    }
                }
                if (i < recent.size - 1) RowDivider()
            }
        }
    }
    val radar = if (summary.radarOnly > 0) " The radar showed rain the ground didn't get on ${summary.radarOnly} call${if (summary.radarOnly == 1) "" else "s"}." else ""
    Text("Your own reports count first, then two or more home rain gauges. Only checks while the app is open at your current location, over the last ${RainScorecard.KEEP_DAYS} days.$radar",
        style = style(12.sp, color = Color.White.copy(alpha = 0.8f)), modifier = Modifier.padding(horizontal = 32.dp).padding(bottom = 14.dp))
}

private fun rainTally(s: RainScorecard.Summary): String {
    val parts = mutableListOf<String>()
    if (s.missedRain > 0) parts += "${s.missedRain} missed rain"
    if (s.falseAlarm > 0) parts += "${s.falseAlarm} false alarm${if (s.falseAlarm == 1) "" else "s"}"
    if (s.unclear > 0) parts += "${s.unclear} with nothing to check against"
    return if (parts.isEmpty()) "No misses" else parts.joinToString(" · ")
}

private fun verdictText(v: RainScorecard.Verdict) = when (v) {
    RainScorecard.Verdict.right -> "Right"
    RainScorecard.Verdict.missedRain -> "Missed rain"
    RainScorecard.Verdict.falseAlarm -> "False alarm"
    RainScorecard.Verdict.unclear -> "Can't tell"
}

private fun verdictColor(v: RainScorecard.Verdict) = when (v) {
    RainScorecard.Verdict.right -> Color(0xFF7CD992)
    RainScorecard.Verdict.missedRain, RainScorecard.Verdict.falseAlarm -> Color(0xFFFFB061)
    RainScorecard.Verdict.unclear -> Color.White.copy(alpha = 0.6f)
}

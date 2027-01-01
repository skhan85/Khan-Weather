package com.khanweather.app

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.work.*
import com.khanweather.app.widget.Widgets
import com.khanweather.core.*
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.Json
import java.util.concurrent.TimeUnit
import android.net.Uri
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.net.HttpURLConnection
import java.net.URL

/**
 * The app's own notifications, no third-party service: every 30 minutes or so WorkManager runs
 * [CheckWorker], which refreshes the widgets and asks the official alert services about the
 * current location and saved places, then posts anything new. Rain and frost heads-ups follow
 * the same rules as the iPhone app: storm heads-ups, the frequency setting's cooldown, rain
 * spells scheduled up to 24 hours ahead, the 7:30 AM briefing and the lock-screen rain countdown.
 */
object Notifier {
    private const val ALERTS = "alerts"
    private const val RAIN = "rain"
    private const val FROST = "frost"
    private const val WINTER = "winter"
    private const val MORNING = "morning"
    private const val STORM = "storm"
    private const val COUNTDOWN = "countdown"
    private const val UPDATES = "updates"
    private const val TRAVEL = "travel_commute_alerts"
    private const val COUNTDOWN_ID = 5
    private const val COMMUTE_COOLDOWN = 3 * 3600.0
    private val json = Json

    fun createChannels(context: Context) {
        if (Build.VERSION.SDK_INT < 26) return
        val nm = context.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(ALERTS, "Weather alerts", NotificationManager.IMPORTANCE_HIGH))
        nm.createNotificationChannel(NotificationChannel(RAIN, "Rain and snow starting", NotificationManager.IMPORTANCE_DEFAULT))
        nm.createNotificationChannel(NotificationChannel(FROST, "Frost tonight", NotificationManager.IMPORTANCE_DEFAULT))
        nm.createNotificationChannel(NotificationChannel(WINTER, "Freezing rain, icy roads and snow tonight", NotificationManager.IMPORTANCE_DEFAULT))
        nm.createNotificationChannel(NotificationChannel(MORNING, "Morning briefing", NotificationManager.IMPORTANCE_DEFAULT))
        nm.createNotificationChannel(NotificationChannel(STORM, "Storm heading your way", NotificationManager.IMPORTANCE_HIGH))
        // Silent, and shown in full on the lock screen, like the iPhone's Live Activity.
        nm.createNotificationChannel(NotificationChannel(COUNTDOWN, "Rain countdown on the lock screen", NotificationManager.IMPORTANCE_LOW).apply {
            lockscreenVisibility = android.app.Notification.VISIBILITY_PUBLIC
            setShowBadge(false)
        })
        nm.createNotificationChannel(NotificationChannel(UPDATES, "App updates", NotificationManager.IMPORTANCE_DEFAULT))
        nm.createNotificationChannel(NotificationChannel(TRAVEL, "Travel Alerts", NotificationManager.IMPORTANCE_DEFAULT))
    }

    /** Background checks also keep the widgets fresh, so they always run. */
    fun schedule(context: Context) {
        val request = PeriodicWorkRequestBuilder<CheckWorker>(30, TimeUnit.MINUTES)
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
            .build()
        WorkManager.getInstance(context).enqueueUniquePeriodicWork("checks", ExistingPeriodicWorkPolicy.KEEP, request)
    }

    // Alerts already notified or seen in the app, with when to forget them.
    private var notified: Map<String, Double>
        get() = Prefs.prefs.getString("notifiedAlertIDs", null)?.let {
            runCatching { json.decodeFromString(MapSerializer(String.serializer(), Double.serializer()), it) }.getOrNull()
        } ?: emptyMap()
        set(v) = Prefs.prefs.edit().putString("notifiedAlertIDs", json.encodeToString(MapSerializer(String.serializer(), Double.serializer()), v)).apply()

    private fun forgetTime(a: WeatherAlert) = (a.expiresAt ?: a.eventEndsAt ?: (nowEpoch() + 2 * 86400)) + 86400

    /** Alerts shown on screen don't need a notification later. */
    fun markSeen(alerts: List<WeatherAlert>) {
        val seen = notified.toMutableMap()
        for (a in alerts) seen[a.id] = forgetTime(a)
        notified = seen
    }

    fun shouldNotify(a: WeatherAlert, includeAdvisories: Boolean) = when (a.kind) {
        WeatherAlert.Kind.warning, WeatherAlert.Kind.watch -> true
        else -> includeAdvisories
    }

    /** Opening the app shows the same "rain starting" line, so don't repeat it as a notification. */
    fun markShownNow(forecast: Forecast) {
        if (forecast.current.condition.isWetOrStorm) Prefs.prefs.edit().putString("lastShownWet", nowEpoch().toString()).apply()
    }

    /** Kept for callers; as on iPhone, glancing at the app no longer locks out upcoming rain reminders. */
    @Suppress("UNUSED_PARAMETER")
    fun markRainSeen(nowcast: Nowcast?) {}

    private fun canPost(context: Context) = Build.VERSION.SDK_INT < 33 ||
        ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

    internal fun post(context: Context, channel: String, id: Int, title: String, body: String) {
        if (!canPost(context)) return
        val hour = java.time.LocalTime.now().hour
        if (id != 1 && QuietHours.isQuiet(hour, Prefs.quietHoursEnabled) && (channel != ALERTS || !Prefs.quietHoursAllowSevere)) return
        val open = PendingIntent.getActivity(context, 0, Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val icon = if (channel == ALERTS) android.R.drawable.ic_dialog_alert else R.drawable.ic_weather_notif
        val n = NotificationCompat.Builder(context, channel)
            .setSmallIcon(icon)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        try { NotificationManagerCompat.from(context).notify(id, n) } catch (_: SecurityException) {}
    }

    fun sendTest(context: Context) = post(context, RAIN, 1, "Khan Weather test", "Notifications from Khan Weather reach this phone.")

    /** Everything one background run does. */
    suspend fun checkAll(context: Context) = coroutineScope {
        Prefs.lastBackgroundCheck = nowEpoch()
        val here = LocationHelper.lastKnown(context)
        val target = here ?: Coordinate.fallback
        // Fresh widget data: the same steps as the app.
        val obs = async { WeatherLoader.observation(target) }
        val radar = async { WeatherLoader.radar(target) }
        val alertsHere = async { WeatherLoader.alerts(target) }
        val name = async { if (here != null) PlaceNames.name(context, target) else "Toronto" }
        // A wet Now card here is noted even while the app is closed, for today's row (`FellToday`).
        val forecast = runCatching { WeatherLoader.full(target, obs.await(), radar.await(), cacheDir = context.cacheDir) }.getOrNull()
            ?.let { FellTodayStore.remember(it) }
        if (forecast != null) {
            val old = SnapshotStore.load(context, null, 48 * 3600.0)
            SnapshotStore.save(context, null, Snapshot(forecast, name.await() ?: old?.placeName, alertsHere.await() ?: old?.alerts ?: emptyList(),
                old?.airQuality, nowEpoch(), here != null))
        }
        Widgets.updateAll(context)
        val commute = async { runCatching { checkPinnedRoutes(context) } }
        if (Prefs.alertNotifications) checkAlerts(context, here, alertsHere.await())
        if (Prefs.stormNotifications && here != null) runCatching { checkStorm(context, here) }
        if (forecast != null && here != null) planHeadsUps(context, forecast)
        else {
            val wm = WorkManager.getInstance(context)
            if (!Prefs.rainNotifications) wm.cancelAllWorkByTag(RAIN_AHEAD)
            if (!Prefs.frostNotifications) wm.cancelAllWorkByTag(FROST_AHEAD)
            if (!Prefs.morningBriefing) wm.cancelAllWorkByTag(MORNING_AHEAD)
            if (!Prefs.winterNotifications) wm.cancelAllWorkByTag(WINTER_AHEAD)
        }
        commute.await()
    }

    private var commuteAlertEpochs: Map<String, Double>
        get() = Prefs.prefs.getString("commuteAlertEpochs", null)?.let {
            runCatching { json.decodeFromString(MapSerializer(String.serializer(), Double.serializer()), it) }.getOrNull()
        } ?: emptyMap()
        set(v) = Prefs.prefs.edit().putString("commuteAlertEpochs", json.encodeToString(MapSerializer(String.serializer(), Double.serializer()), v)).apply()

    suspend fun checkPinnedRoutes(context: Context) {
        val pinned = loadSavedRoutes().filter { it.pinned }
        if (pinned.isEmpty()) return
        for (route in pinned) {
            val report = WeatherLoader.fetchTravel(
                originLat = route.originLat,
                originLon = route.originLon,
                destLat = route.destLat,
                destLon = route.destLon,
                compare = false,
            ) ?: continue
            notifyIfCommuteHazard(context, route.id, route.originName, route.destName, report)
        }
    }

    internal fun notifyIfCommuteHazard(
        context: Context,
        routeId: String,
        origin: String,
        dest: String,
        report: TravelWeatherReport,
    ) {
        val hazard = TravelFormatting.hazardRank(report.summary.worst_hazard_level) >= 2
        val delay = report.summary.traffic_delay_s >= 600
        if (!hazard && !delay) return
        val now = nowEpoch()
        val active = commuteAlertEpochs.filterValues { now - it < COMMUTE_COOLDOWN }.toMutableMap()
        if (active.containsKey(routeId)) return
        active[routeId] = now
        commuteAlertEpochs = active
        val id = 9400 + (routeId.hashCode() and 0xFF)
        post(
            context = context,
            channel = TRAVEL,
            id = id,
            title = "Travel Alert: $origin → $dest",
            body = "${TravelFormatting.durationText(report.summary.duration_s)} · ${report.summary.headline}",
        )
    }

    // MARK: Heads-ups planned ahead, like the iPhone's scheduled notifications.

    private const val RAIN_AHEAD = "rain-ahead"
    private const val FROST_AHEAD = "frost-ahead"
    private const val MORNING_AHEAD = "morning-briefing"
    private const val WINTER_AHEAD = "winter-ahead"
    private val quietPeriod get() = Prefs.quietPeriodSeconds
    private fun epochPref(key: String) = Prefs.prefs.getString(key, null)?.toDoubleOrNull()
    private fun setEpochPref(key: String, v: Epoch) = Prefs.prefs.edit().putString(key, v.toString()).apply()

    // Heads-ups waiting to fire: unique work name → when.
    private var scheduled: Map<String, Double>
        get() = Prefs.prefs.getString("scheduledHeadsUps", null)?.let {
            runCatching { json.decodeFromString(MapSerializer(String.serializer(), Double.serializer()), it) }.getOrNull()
        } ?: emptyMap()
        set(v) = Prefs.prefs.edit().putString("scheduledHeadsUps", json.encodeToString(MapSerializer(String.serializer(), Double.serializer()), v)).apply()

    /**
     * Rain, frost, morning briefing and the countdown from one forecast for where you are. The
     * open app calls it too ([foreground]), so the countdown appears as soon as rain shows up.
     */
    fun planHeadsUps(context: Context, forecast: Forecast, foreground: Boolean = false, now: Epoch = nowEpoch()) {
        updateRainCountdown(context, forecast, now)
        if (foreground) return
        settleScheduled(context, now)
        val wm = WorkManager.getInstance(context)
        if (Prefs.rainNotifications) checkRain(context, forecast, now) else wm.cancelAllWorkByTag(RAIN_AHEAD)
        if (Prefs.frostNotifications) checkFrost(context, forecast, now) else wm.cancelAllWorkByTag(FROST_AHEAD)
        if (Prefs.morningBriefing) checkMorningBriefing(context, forecast, now) else wm.cancelAllWorkByTag(MORNING_AHEAD)
        if (Prefs.winterNotifications) {
            checkIce(context, forecast, now)
            checkRefreeze(context, forecast, now)
            checkSnowTonight(context, forecast, now)
        } else wm.cancelAllWorkByTag(WINTER_AHEAD)
        checkThresholds(context, forecast, now = now)
    }

    private fun checkThresholds(context: Context, forecast: Forecast, airQuality: AirQuality? = null, now: Epoch) {
        val rules = ThresholdAlerts.Rules(
            gustKmh = Prefs.thresholdGustKmh.takeIf { it > 0 },
            dewPointC = Prefs.thresholdDewPointC.takeIf { it > 0 },
            aqhi = Prefs.thresholdAqhi.takeIf { it > 0 },
        )
        if (rules.gustKmh == null && rules.dewPointC == null && rules.aqhi == null) return
        val hits = ThresholdAlerts.evaluate(
            forecast = forecast,
            airQuality = airQuality,
            rules = rules,
            now = now,
            hourText = { TimeText.hour(it, forecast.timeZoneIdentifier) },
        )
        val cooldown = Prefs.quietPeriodSeconds
        for ((idx, hit) in hits.withIndex()) {
            val key = "lastThreshold_${hit.kind}"
            val last = Prefs.prefs.getFloat(key, 0f).toDouble()
            if (last > 0 && now - last < cooldown) continue
            Prefs.prefs.edit().putFloat(key, now.toFloat()).apply()
            post(context, RAIN, 20 + idx, hit.title, hit.body)
        }
    }

    /**
     * Heads-ups still in the future are replaced with the newer forecast below. One whose time
     * has come is left to fire; it marks itself as sent, so nothing is posted twice.
     */
    private fun settleScheduled(context: Context, now: Epoch) {
        val wm = WorkManager.getInstance(context)
        val keep = mutableMapOf<String, Double>()
        for ((name, at) in scheduled) {
            if (at > now + 60) wm.cancelUniqueWork(name) else if (at > now - 6 * 3600) keep[name] = at
        }
        scheduled = keep
    }

    private fun planAt(
        context: Context, name: String, tag: String, at: Epoch, channel: String, id: Int, title: String, body: String,
        markKey: String, markValue: String?, now: Epoch,
    ) {
        val data = workDataOf(
            "channel" to channel, "id" to id, "title" to title, "body" to body,
            "markKey" to markKey, "markValue" to markValue,
        )
        val request = OneTimeWorkRequestBuilder<HeadsUpWorker>()
            .setInitialDelay(((at - now) * 1000).toLong().coerceAtLeast(0), TimeUnit.MILLISECONDS)
            .setInputData(data)
            .addTag(tag)
            .build()
        WorkManager.getInstance(context).enqueueUniqueWork(name, ExistingWorkPolicy.REPLACE, request)
        scheduled = scheduled + (name to at)
    }

    /** A planned heads-up's time came: post it unless one like it already went out. */
    internal fun firePlanned(context: Context, data: Data, now: Epoch = nowEpoch()) {
        val markKey = data.getString("markKey") ?: return
        val markValue = data.getString("markValue")
        if (markValue == null) {
            // Rain: the cooldown counts heads-ups from either path.
            val last = epochPref(markKey)
            if (last != null && now - last < quietPeriod) return
            setEpochPref(markKey, now)
        } else {
            if (Prefs.prefs.getString(markKey, null) == markValue) return
            Prefs.prefs.edit().putString(markKey, markValue).apply()
        }
        post(context, data.getString("channel") ?: RAIN, data.getInt("id", 2), data.getString("title") ?: return, data.getString("body") ?: return)
    }

    // MARK: Storm heading your way

    /**
     * A thunderstorm, downpour or snow squall on radar upwind of you and due within the hour or so
     * (or thunder forecast right here where there's no radar). Once per cooldown, and it also
     * counts as the rain heads-up so the two don't both fire.
     */
    private suspend fun checkStorm(context: Context, here: Coordinate, now: Epoch = nowEpoch()) {
        val last = epochPref("lastStormNotification")
        val storm = StormWatch.shouldNotify(StormWatchProvider().check(here, now), lastNotified = last,
            quietPeriod = quietPeriod, now = now) ?: return
        setEpochPref("lastStormNotification", now)
        setEpochPref("lastRainNotification", now)
        val first = scheduled.keys.filter { it.startsWith(RAIN_AHEAD) }.minByOrNull { scheduled[it] ?: 0.0 }
        if (first != null && (scheduled[first] ?: 0.0) > now + 60) {
            WorkManager.getInstance(context).cancelUniqueWork(first)
            scheduled = scheduled - first
        }
        val body = storm.body(now, java.util.TimeZone.getDefault().id,
            distance = { WeatherFormat.distance(it) ?: "${it.toInt()} km" }, speed = { WeatherFormat.wind(it) })
        post(context, STORM, 6, storm.title, body)
    }

    // MARK: Rain countdown on the lock screen

    /**
     * Keeps the lock-screen rain countdown in step with the nowcast where you are: it appears when
     * rain is due within the hour, follows it through to the end and goes once it's dry. Between
     * checks the timer runs on its own.
     */
    fun updateRainCountdown(context: Context, forecast: Forecast, now: Epoch = nowEpoch()) {
        val nm = NotificationManagerCompat.from(context)
        val countdown = if (Prefs.rainCountdown) RainCountdown.from(forecast.nowcast(now), now = now) else null
        val showing = runCatching {
            context.getSystemService(NotificationManager::class.java).activeNotifications.any { it.id == COUNTDOWN_ID }
        }.getOrDefault(false)
        if (countdown == null || (!showing && !countdown.startsCountdown) || !canPost(context)) {
            nm.cancel(COUNTDOWN_ID)
            return
        }
        val open = PendingIntent.getActivity(context, 0, Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val b = NotificationCompat.Builder(context, COUNTDOWN)
            .setSmallIcon(R.drawable.ic_weather_notif)
            .setContentTitle(countdown.title)
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setCategory(NotificationCompat.CATEGORY_STATUS)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setTimeoutAfter(((countdown.staleAfter - now) * 1000).toLong().coerceAtLeast(60_000))
        countdown.subtitle?.let { b.setContentText(it) }
        val at = countdown.at
        if (at != null) {
            b.setWhen((at * 1000).toLong()).setShowWhen(true).setUsesChronometer(true).setChronometerCountDown(true)
            if (countdown.subtitle == null) b.setContentText("Around ${TimeText.time(at, forecast.timeZoneIdentifier)}")
        } else {
            b.setShowWhen(false)
        }
        try { nm.notify(COUNTDOWN_ID, b.build()) } catch (_: SecurityException) {}
    }

    private suspend fun checkAlerts(context: Context, here: Coordinate?, hereAlerts: List<WeatherAlert>?) {
        val include = Prefs.advisoryNotifications
        val seen = notified.filter { it.value > nowEpoch() }.toMutableMap()
        val places = mutableListOf<Pair<String, List<WeatherAlert>?>>()
        if (here != null) places += "your location" to hereAlerts
        for (p in Prefs.places) places += p.name to WeatherLoader.alerts(p.coordinate)
        for ((place, alerts) in places) {
            for (a in alerts ?: continue) {
                if (seen[a.id] != null || !shouldNotify(a, include)) continue
                seen[a.id] = forgetTime(a)
                post(context, ALERTS, a.id.hashCode(), "${a.title} for $place", a.notificationBody)
            }
        }
        notified = seen
    }

    private fun checkRain(context: Context, forecast: Forecast, now: Epoch) {
        val last = epochPref("lastRainNotification")
        val nowcast = forecast.nowcast(now)
        // The app showed rain or drizzle here lately, or this forecast does: no "starting" heads-up under it.
        val shownAt = epochPref("lastShownWet")
        val shownWet = forecast.current.condition.isWetOrStorm ||
            (shownAt != null && now - shownAt in -60.0..RainHeadsUp.shownWetHolds)
        var skipFirstHour = false
        // Starting within the hour: post now (respecting the cooldown), when the models and radar
        // back it (radar motion alone against most models isn't enough, 11 Dec in Milton).
        val soon = RainHeadsUp.shouldNotify(nowcast, last, now, shownWet, quietPeriod)
        val backing = soon?.let { forecast.rainStartBacking(it, now) }
        if (soon != null && backing != null) {
            skipFirstHour = true
            setEpochPref("lastRainNotification", now)
            post(context, RAIN, 2, if (soon.kind == Nowcast.Kind.snow) "Snow on the way" else "Rain on the way",
                rainBody(soon, now, forecast.timeZoneIdentifier, backing.text))
        }
        val lastNow = epochPref("lastRainNotification")
        var planned: Epoch? = null
        // Rain due later in Next 2 hours, backed: 20 minutes before it, at the nowcast's time.
        val plan = if (!skipFirstHour && !shownWet) RainHeadsUp.plannedSoon(nowcast, now) else null
        val planBacking = if (plan != null && nowcast != null) forecast.rainStartBacking(nowcast, now) else null
        if (plan != null && nowcast != null && planBacking != null && plan.first > now + 60 &&
            (lastNow == null || plan.first - lastNow >= quietPeriod)) {
            val what = nowcast.kind.noun
            planAt(context, "$RAIN_AHEAD-soon-${plan.second.toLong()}", RAIN_AHEAD, plan.first, RAIN, 2,
                if (nowcast.kind == Nowcast.Kind.snow) "Snow on the way" else "Rain on the way",
                "$what expected to start around ${TimeText.time(plan.second, forecast.timeZoneIdentifier)}." +
                    (planBacking.text?.let { " $it" } ?: ""),
                "lastRainNotification", null, now)
            planned = plan.first
        }
        // Also plan up to 3 separate wet spells over the next 24 hours, 20 minutes ahead of each,
        // so heads-ups still come on time if a background check runs late. They start where Next 2
        // hours ends, so they can't contradict "Dry for at least the next 2 hours" on screen.
        val windows = RainHeadsUp.upcomingWetWindows(forecast.hourly, now,
            from = maxOf(if (skipFirstHour || shownWet) 3600.0 else 0.0, forecast.nowcastReach(now)), within = 24,
            gap = maxOf(quietPeriod, 2.0 * 3600), maxCount = 3)
        for ((time, snow) in windows) {
            val fireAt = time - 20 * 60
            if (fireAt <= now + 60) continue
            if (lastNow != null && fireAt - lastNow < quietPeriod) continue
            if (planned != null && fireAt - planned < quietPeriod) continue
            val what = if (snow) "Snow" else "Rain"
            planAt(context, "$RAIN_AHEAD-${time.toLong()}", RAIN_AHEAD, fireAt, RAIN, 2, "$what on the way",
                "$what expected to start around ${TimeText.time(time, forecast.timeZoneIdentifier)}. Open the app for the latest.",
                "lastRainNotification", null, now)
            planned = fireAt
        }
    }

    /** "Rain starting in about 25 min, around 3:40 PM." and what backs it ("7 of 10 models agree."). */
    fun rainBody(n: Nowcast, now: Epoch, zone: String, why: String? = null): String {
        val c = n.change as? Nowcast.Change.Starting ?: return n.text + "."
        return "${n.text}, around ${TimeText.time(now + c.minutes * 60.0, zone)}." + (why?.let { " $it" } ?: "")
    }

    /**
     * "Frost likely tonight", once a day, delivered in the afternoon or evening, when most models
     * agree. Found in the morning, it's planned for 2 PM.
     */
    private fun checkFrost(context: Context, forecast: Forecast, now: Epoch) {
        val cal = forecast.cal
        val hour = cal.hour(now)
        val today = AccuracyLog.dayString(now, cal.zone)
        if (hour > 22 || Prefs.prefs.getString("lastFrostNotificationDay", null) == today) return
        val frost = ModelAgreement.frost(forecast, now) ?: return
        val title = "Frost likely tonight"
        val body = "${frost.agreeing} of ${frost.total} forecast models drop to ${WeatherFormat.temperature(0.0)} or below by about ${TimeText.hour(frost.time, forecast.timeZoneIdentifier)}. Cover plants and watch for icy spots."
        if (hour >= 14) {
            Prefs.prefs.edit().putString("lastFrostNotificationDay", today).apply()
            post(context, FROST, 3, title, body)
        } else {
            planAt(context, "$FROST_AHEAD-$today", FROST_AHEAD, cal.settingHour(now, 14), FROST, 3, title, body,
                "lastFrostNotificationDay", today, now)
        }
    }

    /**
     * "Freezing rain likely": once per spell, as soon as it's found in the next 18 hours; found
     * overnight for later in the morning, it waits until 7 AM. Same rules and words as iPhone.
     */
    private fun checkIce(context: Context, forecast: Forecast, now: Epoch) {
        val ice = WinterHeadsUp.ice(forecast, now) ?: return
        // One heads-up per spell: a spell starting within 6 hours of the last one's end is the same one.
        val lastEnd = epochPref("lastIceNotificationEnd")
        if (lastEnd != null && ice.start <= lastEnd + 6 * 3600) return
        val zone = forecast.timeZoneIdentifier
        val title = WinterHeadsUp.iceTitle(ice)
        val body = WinterHeadsUp.iceBody(TimeText.hour(ice.start, zone), TimeText.hour(ice.end, zone),
            WeatherFormat.temperature(ice.coldest), startsNow = ice.start <= now)
        val at = ice.fireAt
        if (at == null) {
            setEpochPref("lastIceNotificationEnd", ice.end)
            post(context, WINTER, 7, title, body)
        } else {
            planAt(context, "$WINTER_AHEAD-ice", WINTER_AHEAD, at, WINTER, 7, title, body,
                "lastIceNotificationEnd", ice.end.toString(), now)
        }
    }

    /** "Icy roads possible": rain, then a freeze within 8 hours. Once per freeze, as on iPhone. */
    private fun checkRefreeze(context: Context, forecast: Forecast, now: Epoch) {
        val r = WinterHeadsUp.refreeze(forecast, now) ?: return
        val last = epochPref("lastRefreezeNotification")
        if (last != null && kotlin.math.abs(r.freezeAt - last) < 12 * 3600) return
        setEpochPref("lastRefreezeNotification", r.freezeAt)
        val zone = forecast.timeZoneIdentifier
        val body = WinterHeadsUp.refreezeBody(TimeText.hour(r.wetUntil, zone), TimeText.hour(r.freezeAt, zone),
            WeatherFormat.temperature(r.coldest), rainOver = r.wetUntil <= now)
        post(context, WINTER, 10, WinterHeadsUp.refreezeTitle, body)
    }

    /** "About 6 cm of snow tonight", once a night: at 6 PM, or when found later in the evening. */
    private fun checkSnowTonight(context: Context, forecast: Forecast, now: Epoch) {
        val snow = WinterHeadsUp.snowTonight(forecast, now) ?: return
        if (Prefs.prefs.getString("lastSnowTonightDay", null) == snow.dayKey) return
        val zone = forecast.timeZoneIdentifier
        val title = WinterHeadsUp.snowTitle(snow)
        val body = WinterHeadsUp.snowBody(TimeText.hour(snow.start, zone), TimeText.hour(snow.end, zone))
        val at = snow.fireAt
        if (at == null) {
            Prefs.prefs.edit().putString("lastSnowTonightDay", snow.dayKey).apply()
            post(context, WINTER, 8, title, body)
        } else {
            planAt(context, "$WINTER_AHEAD-snow-${snow.dayKey}", WINTER_AHEAD, at, WINTER, 8, title, body,
                "lastSnowTonightDay", snow.dayKey, now)
        }
    }

    /** The 7:30 AM briefing, planned ahead with the same title and lines as on iPhone. */
    private fun checkMorningBriefing(context: Context, forecast: Forecast, now: Epoch) {
        val msg = MorningBriefing.next(forecast, now = now) ?: return
        if (Prefs.prefs.getString("lastMorningBriefingDay", null) == msg.dayKey) return
        if (msg.fireAt - now <= 60) return
        planAt(context, "$MORNING_AHEAD-${msg.dayKey}", MORNING_AHEAD, msg.fireAt, MORNING, 4, msg.title, msg.body,
            "lastMorningBriefingDay", msg.dayKey, now)
    }

    /** Checks GitHub's fixed `android-latest` release at most once every 6 hours and notifies when a newer build is posted. */
    suspend fun checkAppUpdate(context: Context) {
        val now = nowEpoch()
        val lastCheck = Prefs.prefs.getString("lastUpdateCheck", null)?.toDoubleOrNull() ?: 0.0
        if (now - lastCheck < 6 * 3600.0) return
        Prefs.prefs.edit().putString("lastUpdateCheck", now.toString()).apply()

        val remoteBuild = withContext(Dispatchers.IO) {
            runCatching {
                val conn = (URL("https://api.github.com/repos/skhan85/Khan-Weather/releases/tags/android-latest").openConnection() as HttpURLConnection).apply {
                    connectTimeout = 6000; readTimeout = 6000
                    setRequestProperty("Accept", "application/vnd.github+json")
                    setRequestProperty("User-Agent", "KhanWeather-Android")
                }
                try {
                    if (conn.responseCode != 200) return@runCatching null
                    val obj = json.parseToJsonElement(conn.inputStream.bufferedReader().readText()).jsonObject
                    val body = obj["body"]?.jsonPrimitive?.content ?: ""
                    Regex("Android build (\\d+)").find(body)?.groupValues?.get(1)?.toIntOrNull()
                } finally {
                    conn.disconnect()
                }
            }.getOrNull()
        } ?: return

        val info = runCatching { context.packageManager.getPackageInfo(context.packageName, 0) }.getOrNull() ?: return
        val installed = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode.toInt() else @Suppress("DEPRECATION") info.versionCode
        val notifiedBuild = Prefs.prefs.getInt("notifiedUpdateBuild", 0)
        if (remoteBuild <= installed || remoteBuild <= notifiedBuild) return

        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) return

        createChannels(context)
        val downloadIntent = Intent(
            Intent.ACTION_VIEW,
            Uri.parse("https://github.com/skhan85/Khan-Weather/releases/download/android-latest/KhanWeather.apk"),
        )
        val pi = PendingIntent.getActivity(context, 9001, downloadIntent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val notif = NotificationCompat.Builder(context, UPDATES)
            .setSmallIcon(android.R.drawable.stat_sys_download_done)
            .setContentTitle("Khan Weather update available")
            .setContentText("Build $remoteBuild (v1.0.$remoteBuild) is ready — tap to download.")
            .setContentIntent(pi)
            .setAutoCancel(true)
            .build()
        NotificationManagerCompat.from(context).notify(9001, notif)
        Prefs.prefs.edit().putInt("notifiedUpdateBuild", remoteBuild).apply()
    }
}

/** Posts one heads-up planned ahead (rain spell, 2 PM frost, 7:30 briefing) when its time comes. */
class HeadsUpWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        Prefs.init(applicationContext)
        runCatching { Notifier.firePlanned(applicationContext, inputData) }
        return Result.success()
    }
}

class CheckWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        Prefs.init(applicationContext)
        runCatching { Notifier.checkAll(applicationContext) }
        runCatching { Notifier.checkAppUpdate(applicationContext) }
        return Result.success()
    }
}

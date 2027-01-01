package com.khanweather.app

import android.Manifest
import android.content.Intent
import android.net.Uri
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.khanweather.app.widget.Widgets
import com.khanweather.core.*

@Composable
fun SettingsScreen(onChanged: () -> Unit, onReload: () -> Unit = {}) {
    val context = LocalContext.current
    var version by remember { mutableIntStateOf(0) }
    var pendingTest by remember { mutableStateOf(false) }
    fun changed() { version++; onChanged(); Widgets.updateAllAsync(context) }
    val askNotifications = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (pendingTest) {
            pendingTest = false
            if (granted) Notifier.sendTest(context)
        }
        version++
    }
    fun ensureNotificationPermission() {
        if (Build.VERSION.SDK_INT >= 33) askNotifications.launch(Manifest.permission.POST_NOTIFICATIONS)
        Notifier.schedule(context)
    }
    fun openUrl(url: String) = context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
    var testMessage by remember { mutableStateOf<String?>(null) }
    val askBackgroundLocation = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { version++ }
    fun openAppSettings() = context.startActivity(
        Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}"))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    key(version) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(vertical = 8.dp)) {
            Section("Units", Icons.Filled.Straighten, PaddingValues(horizontal = 16.dp, vertical = 2.dp)) {
                Choice("Units", UnitPreset.entries, Prefs.units.preset, { it?.label ?: "Custom" }) { p -> p?.let { Prefs.saveUnits(it.settings) }; changed() }
                RowDivider()
                Choice("Temperature", TemperatureUnit.entries, Prefs.temperatureUnit, { it.label }) { Prefs.temperatureUnit = it; changed() }
                RowDivider()
                Choice("Wind", WindUnit.entries, Prefs.windUnit, { it.label }) { Prefs.windUnit = it; changed() }
                RowDivider()
                Choice("Rain and snow", PrecipitationUnit.entries, Prefs.precipitationUnit, { it.label }) { Prefs.precipitationUnit = it; changed() }
                RowDivider()
                Choice("Pressure", PressureUnit.entries, Prefs.pressureUnit, { it.label }) { Prefs.pressureUnit = it; changed() }
                RowDivider()
                Choice("Distance and visibility", DistanceUnit.entries, Prefs.distanceUnit, { it.label }) { Prefs.distanceUnit = it; changed() }
            }
            Note("Pick Canadian, US or UK, then change any single unit if you like. Home screen widgets use the same units.")
            Section("Notifications", Icons.Filled.Notifications, PaddingValues(horizontal = 16.dp, vertical = 2.dp)) {
                SettingSwitch("Severe weather alerts", Prefs.alertNotifications) { Prefs.alertNotifications = it; if (it) ensureNotificationPermission(); changed() }
                if (Prefs.alertNotifications) {
                    RowDivider()
                    SettingSwitch("Include advisories and statements", Prefs.advisoryNotifications) { Prefs.advisoryNotifications = it; changed() }
                }
                RowDivider()
                SettingSwitch("Rain or snow starting soon", Prefs.rainNotifications) { Prefs.rainNotifications = it; if (it) ensureNotificationPermission(); changed() }
                RowDivider()
                SettingSwitch("Rain countdown on the lock screen", Prefs.rainCountdown) {
                    Prefs.rainCountdown = it
                    if (it) ensureNotificationPermission() else androidx.core.app.NotificationManagerCompat.from(context).cancel(5)
                    changed()
                }
                RowDivider()
                SettingSwitch("Storm heading your way", Prefs.stormNotifications) { Prefs.stormNotifications = it; if (it) ensureNotificationPermission(); changed() }
                RowDivider()
                SettingSwitch("Frost tonight", Prefs.frostNotifications) { Prefs.frostNotifications = it; if (it) ensureNotificationPermission(); changed() }
                RowDivider()
                SettingSwitch("Freezing rain, icy roads and snow tonight", Prefs.winterNotifications) { Prefs.winterNotifications = it; if (it) ensureNotificationPermission(); changed() }
                RowDivider()
                SettingSwitch("Morning briefing (7:30 AM)", Prefs.morningBriefing) { Prefs.morningBriefing = it; if (it) ensureNotificationPermission(); changed() }
                RowDivider()
                Choice("Rain & storm frequency", listOf("frequent", "standard"), Prefs.notificationFrequency,
                    { if (it == "standard") "Standard (3 h cooldown)" else "Frequent (1 h cooldown)" }) { Prefs.notificationFrequency = it; changed() }
                RowDivider()
                SettingSwitch("Quiet hours (10 PM – 7 AM)", Prefs.quietHoursEnabled) { Prefs.quietHoursEnabled = it; changed() }
                if (Prefs.quietHoursEnabled) {
                    RowDivider()
                    SettingSwitch("Allow severe weather alerts", Prefs.quietHoursAllowSevere) { Prefs.quietHoursAllowSevere = it; changed() }
                }
                RowDivider()
                Choice("Wind gust alert", listOf(0.0, 40.0, 50.0, 60.0), Prefs.thresholdGustKmh,
                    { if (it <= 0) "Off" else "${it.toInt()}+ km/h" }) { Prefs.thresholdGustKmh = it; changed() }
                RowDivider()
                Choice("Muggy dew point alert", listOf(0.0, 18.0, 20.0, 22.0), Prefs.thresholdDewPointC,
                    { if (it <= 0) "Off" else "${it.toInt()}+ °C" }) { Prefs.thresholdDewPointC = it; changed() }
                RowDivider()
                Choice("AQHI alert", listOf(0.0, 5.0, 7.0, 9.0), Prefs.thresholdAqhi,
                    { if (it <= 0) "Off" else "${it.toInt()}+" }) { Prefs.thresholdAqhi = it; changed() }
            }
            Note("Alerts come from Environment Canada, the US National Weather Service and Germany's DWD, for your location and saved places. Heads-ups are for where you are, planned up to 24 hours ahead each time the app or a background check runs.")
            Section("Notification status", Icons.Filled.NotificationsActive, PaddingValues(horizontal = 16.dp, vertical = 2.dp)) {
                fun granted(p: String) = androidx.core.content.ContextCompat.checkSelfPermission(context, p) ==
                    android.content.pm.PackageManager.PERMISSION_GRANTED
                val notifGranted = (Build.VERSION.SDK_INT < 33 || granted(Manifest.permission.POST_NOTIFICATIONS)) &&
                    androidx.core.app.NotificationManagerCompat.from(context).areNotificationsEnabled()
                val power = context.getSystemService(android.os.PowerManager::class.java)
                val unrestricted = power?.isIgnoringBatteryOptimizations(context.packageName) == true
                val anyLocation = LocationHelper.hasPermission(context)
                val always = anyLocation && (Build.VERSION.SDK_INT < 29 || granted(Manifest.permission.ACCESS_BACKGROUND_LOCATION))
                val checksOK = Prefs.lastBackgroundCheck?.let { nowEpoch() - it < 6 * 3600 } ?: false
                val problems = listOf(notifGranted, unrestricted, always, checksOK, power?.isPowerSaveMode != true).count { !it }
                StatusSummary(problems)
                RowDivider()
                StatusRow("Notifications allowed", if (notifGranted) "Yes" else "No", notifGranted)
                RowDivider()
                StatusRow("Battery use", if (unrestricted) "Unrestricted" else "Optimized (checks may run late)", unrestricted)
                if (power?.isPowerSaveMode == true) {
                    RowDivider()
                    StatusRow("Battery Saver", "On (pauses checks)", false)
                }
                RowDivider()
                StatusRow("Location access", when { always -> "All the time"; anyLocation -> "While using the app"; else -> "Off" }, always)
                RowDivider()
                val lastCheck = Prefs.lastBackgroundCheck?.let { ts ->
                    val mins = maxOf(0, ((nowEpoch() - ts) / 60.0).toInt())
                    val age = if (mins < 2) "just now" else if (mins < 60) "$mins min ago" else "${mins / 60} hr ago"
                    "${TimeText.weekdayTime(ts, java.time.ZoneId.systemDefault().id)} ($age)"
                } ?: "Not yet"
                StatusRow("Last background check", lastCheck, checksOK)
                RowDivider()
                Text("Send a test notification", style = style(16.sp, FontWeight.SemiBold, ChanceBlue),
                    modifier = Modifier.fillMaxWidth().clickable {
                        if (notifGranted) {
                            Notifier.schedule(context)
                            Notifier.sendTest(context)
                            testMessage = "Sent. If no banner or sound came, Do Not Disturb or the channel settings may be holding it: swipe down to check, and look under Settings > Apps > Khan Weather > Notifications."
                        } else {
                            pendingTest = true
                            ensureNotificationPermission()
                        }
                    }.padding(vertical = 12.dp))
                testMessage?.let { Text(it, style = style(13.sp, color = White82), modifier = Modifier.padding(bottom = 8.dp)) }
                if (anyLocation && !always && Build.VERSION.SDK_INT >= 29) {
                    RowDivider()
                    Text("Allow location all the time", style = style(16.sp, FontWeight.SemiBold, ChanceBlue),
                        modifier = Modifier.fillMaxWidth().clickable {
                            askBackgroundLocation.launch(Manifest.permission.ACCESS_BACKGROUND_LOCATION)
                        }.padding(vertical = 12.dp))
                }
                if (!notifGranted || !always || !unrestricted) {
                    RowDivider()
                    Text("Open Android settings for Khan Weather", style = style(16.sp, FontWeight.SemiBold, ChanceBlue),
                        modifier = Modifier.fillMaxWidth().clickable { openAppSettings() }.padding(vertical = 12.dp))
                }
            }
            Note("Khan Weather checks about every 30 minutes in the background, and with location set to All the time, heads-ups follow where the phone is. Rain, frost and morning heads-ups are scheduled ahead whenever the app runs. Battery Saver and battery optimization can delay checks.")
            Section("Main screen", Icons.Filled.Home, PaddingValues(horizontal = 16.dp, vertical = 2.dp)) {
                Choice("Big number shows", listOf(false, true), Prefs.feelsLikeFirst, { if (it) "Feels like" else "Actual" }) { Prefs.feelsLikeFirst = it; changed() }
                RowDivider()
                Choice("Hourly forecast", listOf(24, 48), Prefs.hourlyCount, { "$it hours" }) { Prefs.hourlyCount = it; changed() }
                RowDivider()
                SettingSwitch("Today's details", Prefs.showDetails) { Prefs.showDetails = it; changed() }
                RowDivider()
                SettingSwitch("Outdoor wellbeing (air, pollen and UV)", Prefs.showAirQuality) { Prefs.showAirQuality = it; changed() }
            }
            Section("Observations", Icons.Filled.Sensors, PaddingValues(horizontal = 16.dp, vertical = 2.dp)) {
                SettingSwitch("Home weather stations", Prefs.hyperlocal) { Prefs.hyperlocal = it; changed(); onReload() }
            }
            Note("Uses nearby personal weather stations when available, falling back to official stations. On by default.")
            Section("Display", Icons.Filled.Palette, PaddingValues(horizontal = 16.dp, vertical = 2.dp)) {
                Choice("Appearance", listOf("system", "light", "dark"), Prefs.appearance,
                    { when (it) { "light" -> "Light"; "dark" -> "Dark"; else -> "Automatic" } }) { Prefs.appearance = it; changed() }
                RowDivider()
                Choice("Time format", listOf("automatic", "twelveHour", "twentyFourHour"), Prefs.clock,
                    { when (it) { "twelveHour" -> "12-hour"; "twentyFourHour" -> "24-hour"; else -> "Automatic" } }) { Prefs.clock = it; changed() }
            }
            Section(null, null, PaddingValues(horizontal = 16.dp, vertical = 2.dp)) {
                Text("Reset to defaults", style = style(16.sp, FontWeight.SemiBold, Color(0xFFFF7A7A)),
                    modifier = Modifier.fillMaxWidth().clickable { Prefs.resetToDefaults(); changed(); onReload() }.padding(vertical = 12.dp))
            }
            Section("About", Icons.Filled.Info, PaddingValues(horizontal = 16.dp, vertical = 8.dp)) {
                val v = runCatching { context.packageManager.getPackageInfo(context.packageName, 0).versionName }.getOrNull()
                Labeled("Version", v ?: "")
                RowDivider()
                val build = runCatching {
                    val info = context.packageManager.getPackageInfo(context.packageName, 0)
                    if (Build.VERSION.SDK_INT >= 28) info.longVersionCode.toString() else @Suppress("DEPRECATION") info.versionCode.toString()
                }.getOrNull()
                Labeled("Build", build ?: "")
                RowDivider()
                SourceLink("Forecast and air quality: Open-Meteo.com (CC BY 4.0)") { openUrl("https://open-meteo.com/") }
                RowDivider()
                SourceLink("Canada: Environment and Climate Change Canada") { openUrl("https://weather.gc.ca/") }
                RowDivider()
                SourceLink("US: National Weather Service") { openUrl("https://www.weather.gov/") }
                RowDivider()
                SourceLink("US airport forecasts: NOAA LAMP and MOS via Iowa Environmental Mesonet") { openUrl("https://mesonet.agron.iastate.edu/mos/") }
                RowDivider()
                SourceLink("Germany: Deutscher Wetterdienst via Bright Sky") { openUrl("https://brightsky.dev/") }
                RowDivider()
                SourceLink("Airports: NOAA Aviation Weather Center") { openUrl("https://aviationweather.gov/") }
                RowDivider()
                SourceLink("Personal weather stations: Netatmo") { openUrl("https://weathermap.netatmo.com/") }
                Text("Khan Weather for Android. Same forecast, blend and sources as the iPhone app.",
                    style = style(13.sp, color = White82), modifier = Modifier.padding(top = 6.dp))
            }
        }
    }
}

/** A status line with a green tick when all is well and an orange warning when it isn't, as on iPhone. */
@Composable
private fun StatusRow(label: String, value: String, ok: Boolean) {
    Row(Modifier.fillMaxWidth().padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(label, style = style(16.sp), modifier = Modifier.weight(1f).padding(end = 12.dp))
        val tint = if (ok) Color(0xFF4CD964) else Color(0xFFFF9F0A)
        Icon(if (ok) Icons.Filled.CheckCircle else Icons.Filled.Warning, null, tint = tint, modifier = Modifier.size(16.dp))
        // Long values ("3 minutes ago, location change") wrap on the right instead of squeezing the label.
        Text(value, style = style(15.sp, color = tint), textAlign = TextAlign.End,
            modifier = Modifier.padding(start = 4.dp).weight(1f, fill = false))
    }
}

/** One line on top of Notification status: all good, or how many things need a look (matches iOS). */
@Composable
private fun StatusSummary(problems: Int) {
    val ok = problems == 0
    val tint = if (ok) Color(0xFF4CD964) else Color(0xFFFF9F0A)
    Row(Modifier.fillMaxWidth().padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(if (ok) Icons.Filled.CheckCircle else Icons.Filled.Warning, null, tint = tint, modifier = Modifier.size(26.dp))
        Column(Modifier.padding(start = 12.dp)) {
            Text(if (ok) "All set" else if (problems == 1) "1 thing needs a look" else "$problems things need a look",
                style = style(17.sp, FontWeight.SemiBold))
            Text(if (ok) "Alerts and heads-ups can reach you." else "Notifications may arrive late or not at all.",
                style = style(13.sp, color = Color.White.copy(alpha = 0.75f)))
        }
    }
}

@Composable
private fun Note(text: String) {
    Text(text, style = style(12.sp, color = Color.White.copy(alpha = 0.8f)), modifier = Modifier.padding(start = 32.dp, end = 32.dp, top = 0.dp, bottom = 14.dp).offset(y = (-8).dp))
}

@Composable
private fun SettingSwitch(title: String, on: Boolean, set: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().clickable { set(!on) }.padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, style = style(16.sp), modifier = Modifier.weight(1f))
        Switch(checked = on, onCheckedChange = set, colors = SwitchDefaults.colors(checkedTrackColor = Gold, checkedThumbColor = Color.White))
    }
}

@Composable
private fun <T> Choice(title: String, options: List<T>, selected: T, label: (T) -> String, set: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        Row(Modifier.fillMaxWidth().clickable { open = true }.padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(title, style = style(16.sp), modifier = Modifier.weight(1f))
            Text(label(selected), style = style(16.sp, color = White82))
            Icon(Icons.Filled.UnfoldMore, null, tint = White82, modifier = Modifier.size(18.dp))
        }
        DropdownMenu(open, { open = false }) {
            for (o in options) DropdownMenuItem(text = { Text(label(o)) }, onClick = { open = false; set(o) })
        }
    }
}

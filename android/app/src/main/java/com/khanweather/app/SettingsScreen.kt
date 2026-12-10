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
            Section("Notifications", Icons.Filled.Notifications, PaddingValues(horizontal = 16.dp, vertical = 2.dp)) {
                SettingSwitch("Severe weather alerts", Prefs.alertNotifications) { Prefs.alertNotifications = it; if (it) ensureNotificationPermission(); changed() }
                if (Prefs.alertNotifications) {
                    RowDivider()
                    SettingSwitch("Include advisories and statements", Prefs.advisoryNotifications) { Prefs.advisoryNotifications = it; changed() }
                }
                RowDivider()
                SettingSwitch("Rain or snow starting soon", Prefs.rainNotifications) { Prefs.rainNotifications = it; if (it) ensureNotificationPermission(); changed() }
                RowDivider()
                SettingSwitch("Storm heading your way", Prefs.stormNotifications) { Prefs.stormNotifications = it; if (it) ensureNotificationPermission(); changed() }
                RowDivider()
                SettingSwitch("Frost tonight", Prefs.frostNotifications) { Prefs.frostNotifications = it; if (it) ensureNotificationPermission(); changed() }
                RowDivider()
                SettingSwitch("Morning briefing (7:30 AM)", Prefs.morningBriefing) { Prefs.morningBriefing = it; if (it) ensureNotificationPermission(); changed() }
                RowDivider()
                Choice("Rain & storm frequency", listOf("frequent", "standard"), Prefs.notificationFrequency,
                    { if (it == "standard") "Standard (3 hours)" else "Frequent (1 hour)" }) { Prefs.notificationFrequency = it; changed() }
                RowDivider()
                val notifGranted = Build.VERSION.SDK_INT < 33 ||
                    androidx.core.content.ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) ==
                    android.content.pm.PackageManager.PERMISSION_GRANTED
                Labeled("Notification permission", if (notifGranted) "Allowed" else "Off")
                RowDivider()
                val lastCheck = Prefs.lastBackgroundCheck?.let { ts ->
                    val mins = maxOf(0, ((nowEpoch() - ts) / 60.0).toInt())
                    val age = if (mins < 2) "just now" else if (mins < 60) "$mins min ago" else "${mins / 60} hr ago"
                    "${TimeText.weekdayTime(ts, java.time.ZoneId.systemDefault().id)} ($age)"
                } ?: "Not yet"
                Labeled("Last background check", lastCheck)
                RowDivider()
                Text("Send a test notification", style = style(16.sp, FontWeight.SemiBold, ChanceBlue),
                    modifier = Modifier.fillMaxWidth().clickable {
                        if (notifGranted) {
                            Notifier.schedule(context)
                            Notifier.sendTest(context)
                        } else {
                            pendingTest = true
                            ensureNotificationPermission()
                        }
                    }.padding(vertical = 12.dp))
            }
            Note("Warnings and watches from Environment Canada, the US National Weather Service and Germany's DWD, for your location and saved places. Rain, storm and frost heads-ups are for your current location. Khan Weather checks about every 30 minutes in the background.")
            Section("Main screen", Icons.Filled.Home, PaddingValues(horizontal = 16.dp, vertical = 2.dp)) {
                Choice("Big number shows", listOf(false, true), Prefs.feelsLikeFirst, { if (it) "Feels like" else "Actual" }) { Prefs.feelsLikeFirst = it; changed() }
                RowDivider()
                Choice("Hourly forecast", listOf(24, 48), Prefs.hourlyCount, { "$it hours" }) { Prefs.hourlyCount = it; changed() }
                RowDivider()
                SettingSwitch("Today's details", Prefs.showDetails) { Prefs.showDetails = it; changed() }
                RowDivider()
                SettingSwitch("Air quality and pollen", Prefs.showAirQuality) { Prefs.showAirQuality = it; changed() }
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
                SourceLink("Forecast and air quality: Open-Meteo.com (CC BY 4.0)") { openUrl("https://open-meteo.com/") }
                RowDivider()
                SourceLink("Canada: Environment and Climate Change Canada") { openUrl("https://weather.gc.ca/") }
                RowDivider()
                SourceLink("US: National Weather Service") { openUrl("https://www.weather.gov/") }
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

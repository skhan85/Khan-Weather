package com.khanweather.app

import android.Manifest
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.khanweather.core.*

/** Screens reached from the main list. */
sealed class Screen {
    data object Main : Screen()
    data class Hour(val hour: HourlyForecast, val zone: String) : Screen()
    data class Day(val day: DailyForecast, val index: Int) : Screen()
    data class Models(val day: DailyForecast) : Screen()
    data object ModelGrid : Screen()
    data object Weekend : Screen()
    data object Month : Screen()
    data object Accuracy : Screen()
    data object Radar : Screen()
    data object Sources : Screen()
    data object Settings : Screen()
    data object Places : Screen()
    data object Travel : Screen()
}

class MainActivity : ComponentActivity() {
    private val model: WeatherViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Prefs.init(this)
        TimeText.is24hSystem = android.text.format.DateFormat.is24HourFormat(this)
        enableEdgeToEdge(statusBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT))
        val widgetPreview = intent?.getBooleanExtra("widgetPreview", false) == true
        // CI: open straight onto the full radar map.
        val radarScreen = intent?.getBooleanExtra("radarScreen", false) == true
        // CI screenshots: `--es units us` answers the first-launch question.
        // CI screenshots: open the report picker, or act as if this phone just reported drizzle.
        Prefs.prefs.edit().putBoolean("showReportSheet", intent?.getBooleanExtra("showReportSheet", false) == true).apply()
        Prefs.prefs.edit().putString("demoReport", intent?.getStringExtra("demoReport")).apply()
        // CI screenshots: open Customize weather screen, or start with a saved card order.
        Prefs.prefs.edit().putBoolean("customizeScreen", intent?.getBooleanExtra("customizeScreen", false) == true).apply()
        intent?.getStringExtra("homeCardOrder")?.let { Prefs.homeCardOrder = it }
        intent?.getStringExtra("homeCardsHidden")?.let { Prefs.homeCardsHidden = it }
        Prefs.prefs.edit().putString("hourlyMode", intent?.getStringExtra("hourlyMode")).apply()
        intent?.getStringExtra("units")?.let { name ->
            UnitPreset.entries.firstOrNull { it.name == name }?.let { Prefs.saveUnits(it.settings); Prefs.unitsChosen = true }
        }
        setContent {
            if (widgetPreview) Box(Modifier.fillMaxSize()) {
                SkyBackground(WeatherCondition.overcast, true)
                Box(Modifier.systemBarsPadding()) { com.khanweather.app.widget.WidgetPreviewScreen() }
            } else App(model, startOnRadar = radarScreen)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun App(model: WeatherViewModel, startOnRadar: Boolean = false) {
    var stack by remember { mutableStateOf(if (startOnRadar) listOf(Screen.Main, Screen.Radar) else listOf<Screen>(Screen.Main)) }
    var selectedId by remember { mutableStateOf(Prefs.selectedPlaceId?.takeIf { id -> Prefs.places.any { it.id == id } }) }
    var settingsVersion by remember { mutableIntStateOf(0) }
    var radarRefreshKey by remember { mutableIntStateOf(0) }
    var pendingTravelRoute by remember { mutableStateOf<SavedTravelRoute?>(null) }
    var unitsChosen by remember { mutableStateOf(Prefs.unitsChosen) }
    val screen = stack.last()
    fun nav(s: Screen) { stack = stack + s }
    fun back() { if (stack.size > 1) stack = stack.dropLast(1) }
    fun selectedPlace() = Prefs.places.firstOrNull { it.id == selectedId }
    fun reload() = model.reload(selectedPlace())
    BackHandler(enabled = stack.size > 1) { back() }

    val askLocation = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { reload() }
    val context = androidx.compose.ui.platform.LocalContext.current
    LaunchedEffect(Unit) {
        if (!LocationHelper.hasPermission(context)) {
            askLocation.launch(arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION))
        } else reload()
        Notifier.schedule(context)
    }
    // Coming back after two minutes refreshes (Open-Meteo answers HTTP 429 when hit too often).
    val owner = LocalLifecycleOwner.current
    DisposableEffect(owner) {
        val obs = LifecycleEventObserver { _, e ->
            if (e == Lifecycle.Event.ON_RESUME) {
                TimeText.is24hSystem = android.text.format.DateFormat.is24HourFormat(context)
                if (model.lastReload > 0 && nowEpoch() - model.lastReload > 120) reload()
            }
        }
        owner.lifecycle.addObserver(obs)
        onDispose { owner.lifecycle.removeObserver(obs) }
    }

    val state = model.state
    val forecast = (state as? LoadState.Loaded)?.forecast
    val sky = when (screen) {
        is Screen.Hour -> screen.hour.condition to screen.hour.isDay
        is Screen.Day -> screen.day.condition to true
        is Screen.Models -> screen.day.condition to true
        else -> (forecast?.current?.condition ?: WeatherCondition.partlyCloudy) to (forecast?.current?.isDay ?: true)
    }

    val darkScrim = when (Prefs.appearance) {
        "dark" -> true
        "light" -> false
        else -> isSystemInDarkTheme()
    }
    Box(Modifier.fillMaxSize()) {
        SkyBackground(sky.first, sky.second)
        if (darkScrim) Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.22f)))
        if (!unitsChosen) {
            Box(Modifier.fillMaxSize().systemBarsPadding()) {
                UnitsWelcomeScreen { unitsChosen = true; settingsVersion++; com.khanweather.app.widget.Widgets.updateAllAsync(context) }
            }
            return@Box
        }
        Column(Modifier.fillMaxSize().systemBarsPadding()) {
            TopBar(screen, forecast, onBack = ::back, onSettings = { nav(Screen.Settings) }, onPlaces = { nav(Screen.Places) },
                onRefreshRadar = { radarRefreshKey++ }, isSavedPlace = selectedId != null)
            Box(Modifier.weight(1f)) {
                key(settingsVersion) {
                    when (screen) {
                        Screen.Main -> PullToRefreshBox(isRefreshing = model.refreshing && forecast != null, onRefresh = { reload() }) {
                            run {
                                when (state) {
                                    LoadState.Loading -> Centered {
                                        CircularProgressIndicator(color = Color.White)
                                        Spacer(Modifier.height(12.dp))
                                        Text("Getting your weather…", style = style(16.sp))
                                    }
                                    is LoadState.Failed -> Centered {
                                        Icon(Icons.Filled.Warning, null, tint = Color.White, modifier = Modifier.size(40.dp))
                                        Text("Couldn't load weather", style = style(20.sp, FontWeight.Bold))
                                        Text(state.message, style = style(15.sp, color = White82))
                                        Spacer(Modifier.height(10.dp))
                                        OutlinedButton(onClick = { reload() }) { Text("Try again", color = Color.White) }
                                    }
                                    is LoadState.Loaded -> {
                                        @Suppress("UNUSED_VARIABLE") val v = model.reportVersion
                                        val here = selectedId == null && !model.usingFallbackLocation
                                        val compareSummary = Prefs.pinnedCompareId
                                            ?.takeIf { it != selectedId }
                                            ?.let { pinId -> Prefs.places.firstOrNull { it.id == pinId } }
                                            ?.let { pin ->
                                                model.cachedForecast(pin)?.let { cf ->
                                                    CommuteCompare.summarize(
                                                        primaryName = model.placeName ?: "Here",
                                                        primary = state.forecast,
                                                        compareName = pin.name,
                                                        compare = cf,
                                                        now = System.currentTimeMillis() / 1000.0,
                                                    )
                                                }
                                            }
                                        Column(Modifier.fillMaxSize()) {
                                            val pinnedRoute = remember(screen) { loadSavedRoutes().firstOrNull { it.pinned } }
                                            if (pinnedRoute != null) {
                                                val cachedSummary = remember(pinnedRoute.id) { loadCachedTravelReport(pinnedRoute.id)?.summary }
                                                Row(
                                                    Modifier
                                                        .fillMaxWidth()
                                                        .padding(horizontal = 16.dp, vertical = 4.dp)
                                                        .clip(RoundedCornerShape(12.dp))
                                                        .background(Color.Black.copy(alpha = 0.24f))
                                                        .border(1.dp, Color.White.copy(alpha = 0.14f), RoundedCornerShape(12.dp))
                                                        .clickable {
                                                            pendingTravelRoute = pinnedRoute
                                                            stack = listOf(Screen.Travel)
                                                        }
                                                        .padding(horizontal = 12.dp, vertical = 9.dp),
                                                    verticalAlignment = Alignment.CenterVertically,
                                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                                ) {
                                                    Icon(Icons.Filled.DirectionsCar, null, tint = Color(0xFFFFD54F), modifier = Modifier.size(16.dp))
                                                    Text(
                                                        "${pinnedRoute.originName} → ${pinnedRoute.destName}",
                                                        style = style(12.sp, FontWeight.SemiBold),
                                                        maxLines = 1,
                                                        modifier = Modifier.weight(1f),
                                                    )
                                                    cachedSummary?.let { s ->
                                                        Text(TravelFormatting.durationText(s.duration_s), style = style(12.sp, FontWeight.Bold))
                                                        val dotColor = when (s.worst_hazard_level.lowercase()) {
                                                            "severe" -> Color(0xFFEF5350)
                                                            "moderate" -> Color(0xFFFF9800)
                                                            "caution" -> Color(0xFFFFEB3B)
                                                            else -> Color(0xFF4CAF50)
                                                        }
                                                        Box(Modifier.size(7.dp).clip(androidx.compose.foundation.shape.CircleShape).background(dotColor))
                                                    }
                                                    Icon(Icons.Filled.ChevronRight, null, tint = White82, modifier = Modifier.size(16.dp))
                                                }
                                            }
                                            ForecastList(state.forecast, model.alerts, model.airQuality, model.normals,
                                                model.placeName, selectedId != null, model.usingFallbackLocation, ::nav,
                                                ownReport = if (here) model.activeOwnReport else null,
                                                // Reports are for where you're standing, so only on Current location.
                                                onReport = if (here) { k -> model.report(k) } else null,
                                                onUndoReport = { model.undoReport() },
                                                refreshing = model.refreshing,
                                                compareSummary = compareSummary)
                                        }
                                    }
                                }
                            }
                        }
                        is Screen.Hour -> HourScreen(screen.hour, screen.zone)
                        is Screen.Day -> forecast?.let { DayScreen(screen.day, it, model.normals, ::nav) }
                        is Screen.Models -> forecast?.let { ModelComparisonScreen(screen.day, it, ::nav) }
                        Screen.ModelGrid -> forecast?.let { ModelGridScreen(it) }
                        Screen.Weekend -> forecast?.let { WeekendScreen(it) }
                        Screen.Month -> forecast?.let { MonthScreen(it, model.normals) }
                        Screen.Accuracy -> AccuracyScreen()
                        Screen.Radar -> RadarScreen(
                            forecast?.location ?: Coordinate.fallback,
                            zoneId = forecast?.timeZoneIdentifier ?: java.time.ZoneId.systemDefault().id,
                            refreshKey = radarRefreshKey,
                        )
                        Screen.Sources -> forecast?.let { SourcesScreen(it, model.alerts, selectedId != null) }
                        Screen.Settings -> SettingsScreen(onChanged = { settingsVersion++; Prefs.applyUnits() }, onReload = ::reload)
                        Screen.Places -> PlacesScreen(
                            selectedId,
                            preview = { model.cachedPreview(it) },
                            onDeletedSelected = {
                                selectedId = null
                                Prefs.selectedPlaceId = null
                                reload()
                            },
                        ) { id ->
                            selectedId = id
                            Prefs.selectedPlaceId = id
                            back()
                            reload()
                        }
                        Screen.Travel -> TravelScreen(
                            currentLocation = Prefs.lastLocation ?: (if (selectedId == null) forecast?.location else null),
                            currentPlaceName = if (selectedId == null) model.placeName else "Current Location",
                            pendingRoute = pendingTravelRoute,
                            onConsumedPendingRoute = { pendingTravelRoute = null },
                        )
                    }
                }
            }
            if (screen is Screen.Main || screen is Screen.Travel) {
                NavigationBar(
                    containerColor = Color.Black.copy(alpha = 0.28f),
                    contentColor = Color.White,
                ) {
                    NavigationBarItem(
                        selected = screen is Screen.Main,
                        onClick = { stack = listOf(Screen.Main) },
                        icon = { Icon(Icons.Filled.WbSunny, "Weather") },
                        label = { Text("Weather") },
                        colors = NavigationBarItemDefaults.colors(
                            selectedIconColor = Color.White,
                            selectedTextColor = Color.White,
                            unselectedIconColor = White82,
                            unselectedTextColor = White82,
                            indicatorColor = Color.White.copy(alpha = 0.18f),
                        ),
                    )
                    NavigationBarItem(
                        selected = screen is Screen.Travel,
                        onClick = { stack = listOf(Screen.Travel) },
                        icon = { Icon(Icons.Filled.DirectionsCar, "Travel") },
                        label = { Text("Travel") },
                        colors = NavigationBarItemDefaults.colors(
                            selectedIconColor = Color.White,
                            selectedTextColor = Color.White,
                            unselectedIconColor = White82,
                            unselectedTextColor = White82,
                            indicatorColor = Color.White.copy(alpha = 0.18f),
                        ),
                    )
                }
            }
        }
    }
}

@Composable
private fun Centered(content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxSize().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center, content = content)
}

@Composable
private fun TopBar(screen: Screen, forecast: Forecast?, onBack: () -> Unit, onSettings: () -> Unit, onPlaces: () -> Unit, onRefreshRadar: () -> Unit = {}, isSavedPlace: Boolean) {
    val zone = forecast?.timeZoneIdentifier ?: java.time.ZoneId.systemDefault().id
    val title = when (screen) {
        is Screen.Hour -> TimeText.weekdayHour(screen.hour.time, screen.zone)
        is Screen.Day -> TimeText.weekdayMonthDay(screen.day.date, zone)
        is Screen.Models -> "Compare models"
        Screen.ModelGrid -> "10-day models"
        Screen.Weekend -> "Weekend"
        Screen.Month -> "Month"
        Screen.Accuracy -> "Forecast accuracy"
        Screen.Radar -> "Radar"
        Screen.Sources -> "Sources"
        Screen.Settings -> "Settings"
        Screen.Places -> "Places"
        Screen.Travel -> "Travel Weather"
        Screen.Main -> null
    }
    Row(Modifier.fillMaxWidth().height(52.dp).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        if (screen == Screen.Main) {
            IconButton(onClick = onSettings) { Icon(Icons.Filled.Settings, "Settings", tint = Color.White) }
            Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                Image(painterResource(R.drawable.logo), "Khan Weather",
                    Modifier.size(30.dp).clip(RoundedCornerShape(7.dp)).border(0.5.dp, Color.White.copy(alpha = 0.35f), RoundedCornerShape(7.dp)))
            }
            IconButton(onClick = onPlaces) {
                Icon(if (isSavedPlace) Icons.Filled.PinDrop else Icons.Filled.MyLocation, "Places", tint = Color.White)
            }
        } else if (screen == Screen.Travel) {
            Spacer(Modifier.width(48.dp))
            Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                Text("Travel Weather", style = style(17.sp, FontWeight.SemiBold), maxLines = 1)
            }
            Spacer(Modifier.width(48.dp))
        } else {
            IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back", tint = Color.White) }
            Text(title ?: "", style = style(17.sp, FontWeight.SemiBold), maxLines = 1, modifier = Modifier.weight(1f))
            if (screen == Screen.Radar) {
                IconButton(onClick = onRefreshRadar) { Icon(Icons.Filled.Refresh, "Refresh radar", tint = Color.White) }
            } else {
                Spacer(Modifier.width(48.dp))
            }
        }
    }
}

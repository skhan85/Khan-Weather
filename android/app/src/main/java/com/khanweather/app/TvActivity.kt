package com.khanweather.app

import android.Manifest
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.khanweather.core.*
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.json.Json

/**
 * Khan Weather on Android TV / Google TV: one big-screen dashboard (now, the next 12 hours and the
 * next 10 days) driven by the remote, fed by the same [WeatherViewModel] as the phone app.
 * Opened from the TV's home screen (LEANBACK_LAUNCHER in the manifest).
 */
class TvActivity : ComponentActivity() {
    private val model: WeatherViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Prefs.init(this)
        TimeText.is24hSystem = android.text.format.DateFormat.is24HourFormat(this)
        // A dashboard left up on the TV: keep the screen on while it's open.
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        setContent { MaterialTheme(colorScheme = darkColorScheme()) { TvApp(model) } }
    }
}

/** The TV's place. A TV box rarely knows where it is, so it's chosen once and kept. */
private object TvPlace {
    private const val KEY = "tvPlace"
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }

    var saved: SavedPlace?
        get() = Prefs.prefs.getString(KEY, null)?.let { runCatching { json.decodeFromString(SavedPlace.serializer(), it) }.getOrNull() }
        set(v) {
            Prefs.prefs.edit().apply {
                if (v == null) remove(KEY) else putString(KEY, json.encodeToString(SavedPlace.serializer(), v))
            }.apply()
        }
}

/**
 * Where the TV is, roughly, from its internet connection. Most TV boxes have no GPS and often no
 * network location either; without this the dashboard fell back to Toronto. City-level only, so it's
 * used only when the TV can't place itself, labelled "approximate", and never saved as the room's
 * place. ipwho.is: free, no key, HTTPS, 1,000 lookups a day per address. Same as TV/TVApproximatePlace.swift.
 */
private object TvApproximatePlace {
    private const val KEY = "tvApproximatePlace"
    private const val AT_KEY = "tvApproximatePlaceAt"
    private const val MAX_AGE = 24 * 3600L
    /** A fixed id, so the forecast cache treats repeat lookups as the same place. */
    private const val ID = "5e7a7e00-0000-4000-8000-00000000a1b2"
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }

    suspend fun lookUp(): SavedPlace? {
        val at = Prefs.prefs.getLong(AT_KEY, 0L)
        if (at > 0 && nowEpoch() - at < MAX_AGE) {
            Prefs.prefs.getString(KEY, null)?.let { saved ->
                runCatching { json.decodeFromString(SavedPlace.serializer(), saved) }.getOrNull()?.let { return it }
            }
        }
        val data = runCatching {
            defaultLoader.fetch("https://ipwho.is/?fields=success,city,region,country,latitude,longitude", "application/json", 10)
        }.getOrNull() ?: return null
        val place = runCatching { parse(data) }.getOrNull() ?: return null
        Prefs.prefs.edit().putString(KEY, json.encodeToString(SavedPlace.serializer(), place)).putLong(AT_KEY, nowEpoch().toLong()).apply()
        return place
    }

    private fun parse(data: ByteArray): SavedPlace? {
        val o = parseJson(data)
        if (o["success"].str == "false") return null
        val lat = o["latitude"].numOnly ?: return null
        val lon = o["longitude"].numOnly ?: return null
        if (kotlin.math.abs(lat) > 90 || kotlin.math.abs(lon) > 180 || (lat == 0.0 && lon == 0.0)) return null
        val city = o["city"].str?.ifEmpty { null }
        val region = o["region"].str?.ifEmpty { null }
        val country = o["country"].str?.ifEmpty { null }
        val name = city ?: region ?: country ?: return null
        val detail = listOfNotNull(region, country).filter { it != name }.joinToString(", ").ifEmpty { null }
        return SavedPlace(id = ID, name = name, detail = detail, coordinate = Coordinate(lat, lon))
    }
}

@Composable
private fun TvApp(model: WeatherViewModel) {
    var place by remember { mutableStateOf(TvPlace.saved) }
    // Rough place from the internet connection, used only while the TV can't place itself.
    var approximatePlace by remember { mutableStateOf<SavedPlace?>(null) }
    val shownPlace = place ?: approximatePlace
    var choosing by remember { mutableStateOf(false) }
    var shownAlert by remember { mutableStateOf<WeatherAlert?>(null) }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    val askLocation = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { model.reload(place ?: approximatePlace) }
    LaunchedEffect(Unit) {
        if (place == null && !LocationHelper.hasPermission(context)) {
            askLocation.launch(arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION))
        }
    }
    // First load, then every 15 minutes while the dashboard is up.
    LaunchedEffect(place?.id, approximatePlace?.id) {
        while (true) {
            model.reload(place ?: approximatePlace)
            delay(15 * 60 * 1000L)
        }
    }
    // The TV couldn't place itself (no permission, no location service, or no fix): try its internet
    // connection before settling for Toronto.
    LaunchedEffect(model.usingFallbackLocation, place?.id) {
        if (model.usingFallbackLocation && place == null && approximatePlace == null) {
            approximatePlace = TvApproximatePlace.lookUp()
        }
    }
    // Back on screen after a while: refresh (Open-Meteo answers HTTP 429 when hit too often).
    val owner = LocalLifecycleOwner.current
    DisposableEffect(owner) {
        val obs = LifecycleEventObserver { _, e ->
            if (e == Lifecycle.Event.ON_RESUME && model.lastReload > 0 && nowEpoch() - model.lastReload > 120) model.reload(place ?: approximatePlace)
        }
        owner.lifecycle.addObserver(obs)
        onDispose { owner.lifecycle.removeObserver(obs) }
    }

    val forecast = (model.state as? LoadState.Loaded)?.forecast
    Box(Modifier.fillMaxSize()) {
        SkyBackground(forecast?.current?.condition ?: WeatherCondition.partlyCloudy, forecast?.current?.isDay ?: true, Modifier.fillMaxSize())
        when {
            choosing -> TvPlacePicker(
                current = place,
                onPick = { picked ->
                    place = picked
                    TvPlace.saved = picked
                    choosing = false
                    // Back to "this TV's location": try the TV itself again before the rough place.
                    if (picked == null) approximatePlace = null
                    if (picked == null && !LocationHelper.hasPermission(context)) {
                        askLocation.launch(arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION))
                    }
                },
                onCancel = { choosing = false },
            )
            shownAlert != null -> TvAlertDetails(shownAlert!!) { shownAlert = null }
            forecast != null -> TvDashboard(
                forecast = forecast,
                title = shownPlace?.name ?: model.placeName ?: if (model.usingFallbackLocation) "Toronto" else "Current location",
                locationNote = when {
                    place == null && approximatePlace != null -> "Approximate location · "
                    place == null && model.usingFallbackLocation -> "Couldn't find this TV, pick a place · "
                    else -> ""
                },
                refreshing = model.refreshing,
                alerts = model.alerts,
                onRefresh = { scope.launch { model.reload(place ?: approximatePlace) } },
                onChangePlace = { choosing = true },
                onAlert = { shownAlert = it },
            )
            else -> {
                val failed = model.state as? LoadState.Failed
                Column(Modifier.align(Alignment.Center), horizontalAlignment = Alignment.CenterHorizontally) {
                    if (failed == null) {
                        CircularProgressIndicator(color = Color.White)
                        Spacer(Modifier.height(16.dp))
                        Text("Getting your weather…", style = style(20.sp))
                    } else {
                        Text("Couldn't load the weather", style = style(24.sp, FontWeight.SemiBold))
                        Text(failed.message, style = style(16.sp, color = Color.White.copy(alpha = 0.75f)))
                        Spacer(Modifier.height(20.dp))
                        TvButton("Try again", autoFocus = true) { model.reload(place ?: approximatePlace) }
                    }
                }
            }
        }
    }
}

@Composable
private fun TvDashboard(
    forecast: Forecast,
    title: String,
    locationNote: String,
    refreshing: Boolean,
    alerts: List<WeatherAlert>,
    onRefresh: () -> Unit,
    onChangePlace: () -> Unit,
    onAlert: (WeatherAlert) -> Unit,
) {
    val zone = forecast.timeZoneIdentifier
    Column(Modifier.fillMaxSize().padding(horizontal = 48.dp, vertical = 28.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        // Header: place, last update, buttons.
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(title, style = style(30.sp, FontWeight.Bold, shadow = true), maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(locationNote + if (refreshing) "Updating…" else "Updated " + TimeText.time(forecast.fetchedAt, zone),
                    style = style(14.sp, color = Color.White.copy(alpha = 0.75f)))
            }
            TvButton("Refresh", onClick = onRefresh)
            Spacer(Modifier.width(12.dp))
            TvButton("Change place", autoFocus = true, onClick = onChangePlace)
        }

        alerts.firstOrNull()?.let { a ->
            TvFocusBox(onClick = { onAlert(a) }, color = alertColor(a.risk).copy(alpha = 0.85f)) {
                Row(Modifier.padding(horizontal = 18.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("⚠  " + a.title, style = style(18.sp, FontWeight.SemiBold), modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (alerts.size > 1) Text("+${alerts.size - 1} more   ", style = style(14.sp, color = Color.White.copy(alpha = 0.8f)))
                    Text("Details", style = style(14.sp, color = Color.White.copy(alpha = 0.85f)))
                }
            }
        }

        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(32.dp)) {
            TvNow(forecast, Modifier.width(320.dp))
            TvHourly(forecast, zone, Modifier.weight(1f))
        }
        TvDaily(forecast, zone)
    }
}

@Composable
private fun TvNow(f: Forecast, modifier: Modifier) {
    val c = f.current
    // Same numbers as the phone's Now card: the day as displayed (rest-of-today high/low).
    val today = f.displayDay()
    Column(modifier, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            ConditionIcon(c.condition, c.isDay, size = 72.dp)
            Spacer(Modifier.width(16.dp))
            Text(WeatherFormat.temperature(c.temperature), style = style(84.sp, FontWeight.Light, shadow = true))
        }
        Text(f.observation?.conditionText ?: c.condition.description, style = style(22.sp, FontWeight.SemiBold, shadow = true), maxLines = 2)
        Text(WeatherFormat.feelsLikeLabel(c.feelsLikeKind) + " " + WeatherFormat.temperature(c.feelsLike), style = style(17.sp, color = Color.White.copy(alpha = 0.85f)))
        today?.let {
            Text("High ${WeatherFormat.temperature(it.high)} · Low ${WeatherFormat.temperature(it.low)}", style = style(17.sp, color = Color.White.copy(alpha = 0.85f)))
        }
        Text("Wind ${WeatherFormat.wind(c.windSpeed)} · Humidity ${WeatherFormat.percent(c.humidity)}", style = style(15.sp, color = Color.White.copy(alpha = 0.8f)))
        today?.summary?.takeIf { it.isNotBlank() }?.let {
            Text(it, style = style(14.sp, color = Color.White.copy(alpha = 0.8f)), maxLines = 3)
        }
    }
}

@Composable
private fun TvHourly(f: Forecast, zone: String, modifier: Modifier) {
    // Same hours as the phone's hourly list: the first one carries the Now card's numbers.
    val hours = f.hoursStartingNow(count = 12)
    Column(modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("Next 12 hours", style = style(16.sp, FontWeight.SemiBold, color = Color.White.copy(alpha = 0.8f)))
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            hours.forEachIndexed { i, h ->
                TvTile(Modifier.weight(1f)) {
                    Text(if (i == 0) "Now" else TimeText.hour(h.time, zone), style = style(13.sp, FontWeight.Medium), maxLines = 1)
                    ConditionIcon(h.condition, h.isDay, size = 28.dp)
                    Text(WeatherFormat.temperature(h.temperature), style = style(18.sp, FontWeight.SemiBold))
                    Text(chance(h.precipitationProbability), style = style(12.sp, color = RainBlue))
                }
            }
        }
    }
}

@Composable
private fun TvDaily(f: Forecast, zone: String) {
    // Same days as the phone's daily list (displayed highs/lows, today's rest-of-day).
    val days = f.displayDaily().take(10)
    val weekLow = days.minOfOrNull { it.low } ?: 0.0
    val weekHigh = days.maxOfOrNull { it.high } ?: 1.0
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("Next 10 days", style = style(16.sp, FontWeight.SemiBold, color = Color.White.copy(alpha = 0.8f)))
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            days.forEachIndexed { i, d ->
                TvTile(Modifier.weight(1f)) {
                    Text(if (i == 0) "Today" else TimeText.weekdayShort(d.date, zone), style = style(14.sp, FontWeight.SemiBold), maxLines = 1)
                    ConditionIcon(d.condition, true, size = 28.dp)
                    Text(WeatherFormat.temperature(d.high), style = style(17.sp, FontWeight.SemiBold))
                    TemperatureRangeBar(d.low, d.high, weekLow, weekHigh, null, Modifier.fillMaxWidth().padding(horizontal = 8.dp))
                    Text(WeatherFormat.temperature(d.low), style = style(15.sp, color = Color.White.copy(alpha = 0.7f)))
                    Text(chance(d.precipitationProbability), style = style(12.sp, color = RainBlue))
                }
            }
        }
    }
}

private val RainBlue = Color(0xFF80D9FF)

/** "40%" from 20% up; blank below, so dry hours stay quiet. */
private fun chance(p: Double?): String = if (p == null || p < 20) " " else "${(Math.round(p / 10) * 10)}%"

private fun alertColor(risk: WeatherAlert.Risk): Color = when (risk) {
    WeatherAlert.Risk.red -> Color(0xFFC72929)
    WeatherAlert.Risk.orange -> Color(0xFFDB7314)
    WeatherAlert.Risk.yellow -> Color(0xFFB8940D)
    WeatherAlert.Risk.unknown -> Color(0xFF59617A)
}

@Composable
private fun TvTile(modifier: Modifier, content: @Composable ColumnScope.() -> Unit) {
    Column(
        modifier.clip(RoundedCornerShape(12.dp)).background(Color.White.copy(alpha = 0.10f)).padding(vertical = 10.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp),
        content = content,
    )
}

/** Something the remote can land on: a white ring shows where focus is. */
@Composable
private fun TvFocusBox(
    onClick: () -> Unit,
    color: Color = Color.White.copy(alpha = 0.14f),
    autoFocus: Boolean = false,
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit,
) {
    val source = remember { MutableInteractionSource() }
    val focused by source.collectIsFocusedAsState()
    val requester = remember { FocusRequester() }
    if (autoFocus) LaunchedEffect(Unit) { runCatching { requester.requestFocus() } }
    val shape = RoundedCornerShape(14.dp)
    Box(
        modifier
            .focusRequester(requester)
            .clip(shape)
            .background(if (focused) color.copy(alpha = (color.alpha + 0.25f).coerceAtMost(1f)) else color)
            .border(if (focused) 3.dp else 0.dp, if (focused) Color.White else Color.Transparent, shape)
            .clickable(interactionSource = source, indication = null, onClick = onClick),
    ) { content() }
}

@Composable
private fun TvButton(label: String, autoFocus: Boolean = false, onClick: () -> Unit) {
    TvFocusBox(onClick = onClick, autoFocus = autoFocus) {
        Text(label, style = style(16.sp, FontWeight.SemiBold), modifier = Modifier.padding(horizontal = 20.dp, vertical = 10.dp))
    }
}

@Composable
private fun TvAlertDetails(alert: WeatherAlert, onClose: () -> Unit) {
    BackHandler(onBack = onClose)
    Column(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.55f)).padding(horizontal = 80.dp, vertical = 40.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(alert.title, style = style(28.sp, FontWeight.Bold), modifier = Modifier.weight(1f))
            TvButton("Close", autoFocus = true, onClick = onClose)
        }
        alert.area?.let { Text(it, style = style(16.sp, color = Color.White.copy(alpha = 0.75f))) }
        Spacer(Modifier.height(16.dp))
        // Each paragraph can take focus, so the remote scrolls through a long warning.
        LazyColumn(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            items(alert.readableParagraphs) { p ->
                Text(p, style = style(18.sp), modifier = Modifier.focusable())
            }
        }
    }
}

@Composable
private fun TvPlacePicker(current: SavedPlace?, onPick: (SavedPlace?) -> Unit, onCancel: () -> Unit) {
    BackHandler(onBack = onCancel)
    var query by remember { mutableStateOf("") }
    var results by remember { mutableStateOf<List<SavedPlace>>(emptyList()) }
    var message by remember { mutableStateOf<String?>(null) }
    var searching by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val fieldFocus = remember { FocusRequester() }
    LaunchedEffect(Unit) { runCatching { fieldFocus.requestFocus() } }

    fun search() {
        val q = query.trim()
        if (q.length < 2) return
        searching = true
        message = null
        scope.launch {
            try {
                results = PlaceSearch().search(q)
                if (results.isEmpty()) message = "No places found for \"$q\"."
            } catch (_: Exception) {
                message = "Place search didn't answer. Try again."
            } finally {
                searching = false
            }
        }
    }

    Column(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.45f)).padding(horizontal = 80.dp, vertical = 40.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Text("Change place", style = style(28.sp, FontWeight.Bold))
        OutlinedTextField(
            value = query,
            onValueChange = { query = it },
            placeholder = { Text("City or town, e.g. Milton") },
            singleLine = true,
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { search() }),
            textStyle = style(18.sp),
            modifier = Modifier.fillMaxWidth(0.6f).focusRequester(fieldFocus),
        )
        Row {
            TvButton("Search") { search() }
            Spacer(Modifier.width(12.dp))
            TvButton(if (current == null) "✓ Using this TV's location" else "Use this TV's location") { onPick(null) }
        }
        if (searching) CircularProgressIndicator(color = Color.White)
        message?.let { Text(it, style = style(16.sp, color = Color.White.copy(alpha = 0.8f))) }
        LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            items(results, key = { it.id }) { p ->
                TvFocusBox(onClick = { onPick(p) }, modifier = Modifier.fillMaxWidth(0.6f)) {
                    Column(Modifier.padding(horizontal = 18.dp, vertical = 10.dp)) {
                        Text(p.name, style = style(18.sp, FontWeight.SemiBold))
                        p.detail?.let { Text(it, style = style(14.sp, color = Color.White.copy(alpha = 0.75f))) }
                    }
                }
            }
        }
    }
}

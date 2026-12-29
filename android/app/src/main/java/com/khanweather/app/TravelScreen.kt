package com.khanweather.app

import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Looper
import androidx.core.app.NotificationCompat
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.google.android.gms.location.LocationCallback
import com.google.android.gms.location.LocationRequest
import com.google.android.gms.location.LocationResult
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority
import com.khanweather.core.*
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.text.SimpleDateFormat
import java.util.*

private const val SAVED_ROUTES_KEY = "savedTravelRoutesV1"
private const val REPORT_CACHE_KEY = "travelReportCacheV1"
private val routeJson = Json { ignoreUnknownKeys = true }

internal fun loadCachedTravelReport(id: String): TravelWeatherReport? {
    val raw = Prefs.prefs.getString(REPORT_CACHE_KEY, null) ?: return null
    val dict = runCatching { routeJson.decodeFromString<Map<String, TravelWeatherReport>>(raw) }.getOrNull() ?: return null
    return dict[id]
}

internal fun saveCachedTravelReport(report: TravelWeatherReport, id: String) {
    val existing = Prefs.prefs.getString(REPORT_CACHE_KEY, null)?.let { raw ->
        runCatching { routeJson.decodeFromString<Map<String, TravelWeatherReport>>(raw) }.getOrNull()
    } ?: emptyMap()
    val mutable = existing.toMutableMap()
    mutable[id] = report
    if (mutable.size > 6) {
        mutable.keys.firstOrNull { it != id }?.let { mutable.remove(it) }
    }
    Prefs.prefs.edit().putString(REPORT_CACHE_KEY, routeJson.encodeToString(mutable)).apply()
}

internal fun loadSavedRoutes(): List<SavedTravelRoute> {
    val raw = Prefs.prefs.getString(SAVED_ROUTES_KEY, null) ?: return emptyList()
    return runCatching { routeJson.decodeFromString<List<SavedTravelRoute>>(raw) }.getOrDefault(emptyList())
}

private fun persistSavedRoutes(routes: List<SavedTravelRoute>) {
    Prefs.prefs.edit().putString(SAVED_ROUTES_KEY, routeJson.encodeToString(routes)).apply()
}

@Composable
fun TravelScreen(
    currentLocation: Coordinate?,
    currentPlaceName: String?,
    pendingRoute: SavedTravelRoute? = null,
    onConsumedPendingRoute: () -> Unit = {},
) {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var gpsLocation by remember { mutableStateOf(Prefs.lastLocation ?: currentLocation) }
    var originPlace by remember { mutableStateOf<SavedPlace?>(null) }
    var viaPlace by remember { mutableStateOf<SavedPlace?>(null) }
    var destPlace by remember { mutableStateOf<SavedPlace?>(null) }
    var pickingFor by remember { mutableStateOf<String?>(null) } // "origin" | "via" | "dest"
    var selectedOffsetHours by remember { mutableIntStateOf(0) }
    var customDepartEpoch by remember { mutableStateOf<Double?>(null) }
    var showingDepartPicker by remember { mutableStateOf(false) }
    var report by remember { mutableStateOf<TravelWeatherReport?>(null) }
    var returnReport by remember { mutableStateOf<TravelWeatherReport?>(null) }
    var selectedAltIndex by remember { mutableIntStateOf(0) }
    var roundTrip by remember { mutableStateOf(false) }
    var returnDelayHours by remember { mutableIntStateOf(4) }
    var loading by remember { mutableStateOf(false) }
    var refreshing by remember { mutableStateOf(false) }
    var errorMessage by remember { mutableStateOf<String?>(null) }
    var mapColorByTraffic by remember { mutableStateOf(false) }
    var followLive by remember { mutableStateOf(false) }
    var scrubFraction by remember { mutableFloatStateOf(0f) }
    var savedRoutes by remember { mutableStateOf(loadSavedRoutes()) }

    @SuppressLint("MissingPermission")
    DisposableEffect(followLive) {
        if (!followLive) return@DisposableEffect onDispose {}
        val client = LocationServices.getFusedLocationProviderClient(context)
        val req = LocationRequest.Builder(Priority.PRIORITY_HIGH_ACCURACY, 4000L)
            .setMinUpdateDistanceMeters(20f)
            .build()
        val cb = object : LocationCallback() {
            override fun onLocationResult(result: LocationResult) {
                val loc = result.lastLocation ?: return
                gpsLocation = Coordinate(loc.latitude, loc.longitude)
            }
        }
        runCatching { client.requestLocationUpdates(req, cb, Looper.getMainLooper()) }
        onDispose { runCatching { client.removeLocationUpdates(cb) } }
    }

    LaunchedEffect(Unit) {
        LocationHelper.current(context)?.let { gpsLocation = it }
    }

    val effectiveOrigin: Pair<String, Coordinate>? = remember(originPlace, gpsLocation, currentLocation, currentPlaceName) {
        when {
            originPlace != null -> originPlace!!.name to originPlace!!.coordinate
            gpsLocation != null -> (currentPlaceName ?: "Current Location") to gpsLocation!!
            currentLocation != null -> (currentPlaceName ?: "Current Location") to currentLocation
            else -> null
        }
    }

    fun loadRoute() {
        val o = effectiveOrigin ?: return
        val d = destPlace ?: return
        val id = SavedTravelRoute.makeId(o.second.latitude, o.second.longitude, d.coordinate.latitude, d.coordinate.longitude)
        val cached = if (viaPlace == null && selectedOffsetHours == 0 && customDepartEpoch == null) {
            loadCachedTravelReport(id)
        } else null
        if (cached != null) {
            report = cached
        }
        scope.launch {
            loading = cached == null
            refreshing = cached != null
            errorMessage = null
            val departEpoch = when {
                customDepartEpoch != null -> customDepartEpoch
                selectedOffsetHours > 0 -> System.currentTimeMillis() / 1000.0 + selectedOffsetHours * 3600.0
                else -> null
            }
            val res = WeatherLoader.fetchTravel(
                originLat = o.second.latitude,
                originLon = o.second.longitude,
                destLat = d.coordinate.latitude,
                destLon = d.coordinate.longitude,
                viaLat = viaPlace?.coordinate?.latitude,
                viaLon = viaPlace?.coordinate?.longitude,
                departEpoch = departEpoch,
                compare = true,
            )
            loading = false
            refreshing = false
            if (res == null) {
                if (report == null) {
                    errorMessage = "Could not fetch route weather. Check your connection or relay."
                }
            } else {
                report = res
                selectedAltIndex = 0
                scrubFraction = 0f
                if (viaPlace == null && selectedOffsetHours == 0 && customDepartEpoch == null) {
                    saveCachedTravelReport(res, id)
                }
                val isPinned = savedRoutes.firstOrNull { it.id == id }?.pinned == true
                if (isPinned) {
                    Notifier.notifyIfCommuteHazard(context, id, o.first, d.name, res)
                }
                returnReport = if (roundTrip) {
                    val retDepart = (departEpoch ?: (System.currentTimeMillis() / 1000.0)) + returnDelayHours * 3600.0
                    WeatherLoader.fetchTravel(
                        originLat = d.coordinate.latitude,
                        originLon = d.coordinate.longitude,
                        destLat = o.second.latitude,
                        destLon = o.second.longitude,
                        departEpoch = retDepart,
                        compare = false,
                    )
                } else null
                val id = SavedTravelRoute.makeId(o.second.latitude, o.second.longitude, d.coordinate.latitude, d.coordinate.longitude)
                val wasPinned = savedRoutes.firstOrNull { it.id == id }?.pinned == true
                val entry = SavedTravelRoute(
                    id = id,
                    originName = o.first,
                    originLat = o.second.latitude,
                    originLon = o.second.longitude,
                    destName = d.name,
                    destLat = d.coordinate.latitude,
                    destLon = d.coordinate.longitude,
                    pinned = wasPinned,
                )
                val next = (listOf(entry) + savedRoutes.filter { it.id != id })
                    .sortedByDescending { it.pinned }
                    .take(6)
                savedRoutes = next
                persistSavedRoutes(next)
            }
        }
    }

    LaunchedEffect(pendingRoute) {
        val pr = pendingRoute ?: return@LaunchedEffect
        originPlace = SavedPlace(name = pr.originName, detail = null, coordinate = Coordinate(pr.originLat, pr.originLon))
        destPlace = SavedPlace(name = pr.destName, detail = null, coordinate = Coordinate(pr.destLat, pr.destLon))
        onConsumedPendingRoute()
        loadRoute()
    }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        item {
            Card(
                colors = CardDefaults.cardColors(containerColor = Color.White.copy(alpha = 0.13f)),
                shape = RoundedCornerShape(16.dp),
            ) {
                Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Row(
                                Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(Color.White.copy(alpha = 0.12f))
                                    .clickable { pickingFor = "origin" }
                                    .padding(horizontal = 12.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Box(Modifier.size(8.dp).clip(CircleShape).background(Color(0xFF4CAF50)))
                                Text(
                                    effectiveOrigin?.first ?: "Select origin",
                                    style = style(14.sp, color = if (effectiveOrigin == null) White82 else Color.White),
                                    maxLines = 1,
                                )
                            }
                            viaPlace?.let { v ->
                                Row(
                                    Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(10.dp))
                                        .background(Color.White.copy(alpha = 0.12f))
                                        .clickable { pickingFor = "via" }
                                        .padding(horizontal = 12.dp, vertical = 9.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Box(Modifier.size(8.dp).clip(CircleShape).background(Color(0xFFFFD54F)))
                                    Text("Via: ${v.name}", style = style(14.sp), maxLines = 1, modifier = Modifier.weight(1f))
                                    Icon(
                                        Icons.Filled.Close,
                                        "Remove stop",
                                        tint = White82,
                                        modifier = Modifier.size(16.dp).clickable {
                                            viaPlace = null
                                            loadRoute()
                                        },
                                    )
                                }
                            }
                            Row(
                                Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(Color.White.copy(alpha = 0.12f))
                                    .clickable { pickingFor = "dest" }
                                    .padding(horizontal = 12.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Icon(Icons.Filled.LocationOn, null, tint = Color(0xFFEF5350), modifier = Modifier.size(14.dp))
                                Text(
                                    destPlace?.name ?: "Where are you driving?",
                                    style = style(14.sp, color = if (destPlace == null) White82 else Color.White),
                                    maxLines = 1,
                                )
                            }
                        }

                        IconButton(
                            onClick = {
                                val prev = originPlace ?: effectiveOrigin?.let {
                                    SavedPlace(name = it.first, detail = null, coordinate = it.second)
                                }
                                originPlace = destPlace
                                destPlace = prev
                                loadRoute()
                            },
                            enabled = destPlace != null,
                            modifier = Modifier.clip(CircleShape).background(Color.White.copy(alpha = 0.14f)),
                        ) {
                            Icon(Icons.Filled.SwapVert, "Swap", tint = Color.White)
                        }
                    }

                    Row(
                        Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        listOf(0, 1, 2, 3).forEach { offset ->
                            val active = customDepartEpoch == null && selectedOffsetHours == offset
                            Box(
                                Modifier
                                    .clip(RoundedCornerShape(999.dp))
                                    .background(if (active) Color.White else Color.White.copy(alpha = 0.14f))
                                    .clickable {
                                        customDepartEpoch = null
                                        selectedOffsetHours = offset
                                        loadRoute()
                                    }
                                    .padding(horizontal = 12.dp, vertical = 6.dp),
                            ) {
                                Text(
                                    if (offset == 0) "Leave Now" else "+${offset}h",
                                    style = style(12.sp, FontWeight.SemiBold, if (active) Color.Black else Color.White),
                                )
                            }
                        }
                        Box(
                            Modifier
                                .clip(RoundedCornerShape(999.dp))
                                .background(if (customDepartEpoch != null) Color.White else Color.White.copy(alpha = 0.14f))
                                .clickable { showingDepartPicker = true }
                                .padding(horizontal = 12.dp, vertical = 6.dp),
                        ) {
                            Text(
                                customDepartEpoch?.let { formatDepartShort(it) } ?: "Pick Time",
                                style = style(12.sp, FontWeight.SemiBold, if (customDepartEpoch != null) Color.Black else Color.White),
                            )
                        }
                        if (viaPlace == null) {
                            Box(
                                Modifier
                                    .clip(RoundedCornerShape(999.dp))
                                    .background(Color.White.copy(alpha = 0.14f))
                                    .clickable { pickingFor = "via" }
                                    .padding(horizontal = 11.dp, vertical = 6.dp),
                            ) {
                                Text("+ Stop", style = style(12.sp, FontWeight.SemiBold))
                            }
                        }
                        Box(
                            Modifier
                                .clip(RoundedCornerShape(999.dp))
                                .background(if (roundTrip) Color.White else Color.White.copy(alpha = 0.14f))
                                .clickable {
                                    roundTrip = !roundTrip
                                    loadRoute()
                                }
                                .padding(horizontal = 11.dp, vertical = 6.dp),
                        ) {
                            Text(
                                "Round Trip",
                                style = style(12.sp, FontWeight.SemiBold, if (roundTrip) Color.Black else Color.White),
                            )
                        }
                        if (effectiveOrigin != null && destPlace != null) {
                            IconButton(onClick = { loadRoute() }, modifier = Modifier.size(32.dp)) {
                                Icon(Icons.Filled.Refresh, "Refresh", tint = Color.White, modifier = Modifier.size(18.dp))
                            }
                        }
                    }
                }
            }
        }

        if (savedRoutes.isNotEmpty()) {
            item {
                Row(
                    Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    savedRoutes.forEach { rt ->
                        Row(
                            Modifier
                                .clip(RoundedCornerShape(999.dp))
                                .background(Color.Black.copy(alpha = 0.24f))
                                .border(1.dp, Color.White.copy(alpha = 0.15f), RoundedCornerShape(999.dp))
                                .clickable {
                                    originPlace = SavedPlace(name = rt.originName, detail = null, coordinate = Coordinate(rt.originLat, rt.originLon))
                                    destPlace = SavedPlace(name = rt.destName, detail = null, coordinate = Coordinate(rt.destLat, rt.destLon))
                                    loadRoute()
                                }
                                .padding(horizontal = 10.dp, vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                        ) {
                            Icon(
                                if (rt.pinned) Icons.Filled.Star else Icons.Filled.History,
                                null,
                                tint = if (rt.pinned) Color(0xFFFFD54F) else White82,
                                modifier = Modifier.size(13.dp),
                            )
                            Text("${rt.originName} → ${rt.destName}", style = style(12.sp), maxLines = 1)
                        }
                    }
                }
            }
        }

        if (loading) {
            item {
                Column(
                    Modifier.fillMaxWidth().padding(vertical = 36.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    CircularProgressIndicator(color = Color.White)
                    Text("Checking traffic & route weather…", style = style(14.sp, color = White82))
                }
            }
        } else if (errorMessage != null) {
            item {
                Card(
                    colors = CardDefaults.cardColors(containerColor = Color.White.copy(alpha = 0.13f)),
                    shape = RoundedCornerShape(16.dp),
                ) {
                    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(errorMessage!!, style = style(14.sp))
                        OutlinedButton(onClick = { loadRoute() }) { Text("Try again", color = Color.White) }
                    }
                }
            }
        } else if (report != null) {
            val r = report!!
            val s = r.summary
            val activeAlt = r.alternatives.getOrNull(selectedAltIndex)
            val activeDur = activeAlt?.duration_s ?: s.duration_s
            val activeDelay = activeAlt?.traffic_delay_s ?: s.traffic_delay_s
            val activeDist = activeAlt?.distance_km ?: s.distance_km
            val activeHazard = activeAlt?.worst_hazard_level ?: s.worst_hazard_level
            val activeHeadline = activeAlt?.headline ?: s.headline
            val activePoly = activeAlt?.polyline?.takeIf { it.size >= 2 } ?: r.polyline
            val activeWps = activeAlt?.waypoints?.takeIf { it.isNotEmpty() } ?: r.waypoints
            val hazardSummary = r.routeHazardSummary()
            item {
                Card(
                    colors = CardDefaults.cardColors(containerColor = Color.White.copy(alpha = 0.13f)),
                    shape = RoundedCornerShape(16.dp),
                ) {
                    Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    Text(TravelFormatting.durationText(activeDur), style = style(26.sp, FontWeight.Bold))
                                    Text(formatDist(activeDist), style = style(14.sp, FontWeight.Medium, White82))
                                }
                                TravelFormatting.delayText(activeDelay)?.let { delay ->
                                    Box(
                                        Modifier
                                            .clip(RoundedCornerShape(999.dp))
                                            .background(Color(0xFFFF9800))
                                            .padding(horizontal = 8.dp, vertical = 3.dp),
                                    ) {
                                        Text(delay, style = style(11.sp, FontWeight.SemiBold, Color.Black))
                                    }
                                }
                            }
                            Spacer(Modifier.weight(1f))
                            if (refreshing) {
                                CircularProgressIndicator(
                                    modifier = Modifier.size(14.dp),
                                    strokeWidth = 2.dp,
                                    color = White82,
                                )
                            }
                            val activeId = effectiveOrigin?.let { o ->
                                destPlace?.let { d -> SavedTravelRoute.makeId(o.second.latitude, o.second.longitude, d.coordinate.latitude, d.coordinate.longitude) }
                            }
                            if (activeId != null) {
                                val pinned = savedRoutes.firstOrNull { it.id == activeId }?.pinned == true
                                IconButton(
                                    onClick = {
                                        val next = savedRoutes.map { if (it.id == activeId) it.copy(pinned = !it.pinned) else it }
                                            .sortedByDescending { it.pinned }
                                        savedRoutes = next
                                        persistSavedRoutes(next)
                                    },
                                    modifier = Modifier.size(32.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.12f)),
                                ) {
                                    Icon(
                                        if (pinned) Icons.Filled.Star else Icons.Filled.StarBorder,
                                        "Pin route",
                                        tint = if (pinned) Color(0xFFFFD54F) else White82,
                                        modifier = Modifier.size(17.dp),
                                    )
                                }
                            }
                            effectiveOrigin?.let { o ->
                                destPlace?.let { d ->
                                    IconButton(
                                        onClick = {
                                            val delayStr = TravelFormatting.delayText(s.traffic_delay_s)?.let { " ($it)" } ?: ""
                                            val txt = "${o.first} → ${d.name}: ${TravelFormatting.durationText(s.duration_s)}$delayStr, ${formatDist(s.distance_km)} — ${s.headline}"
                                            val sendIntent = Intent(Intent.ACTION_SEND).apply {
                                                putExtra(Intent.EXTRA_TEXT, txt)
                                                type = "text/plain"
                                            }
                                            runCatching { context.startActivity(Intent.createChooser(sendIntent, "Share Trip Weather")) }
                                        },
                                        modifier = Modifier.size(32.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.12f)),
                                    ) {
                                        Icon(
                                            Icons.Filled.Share,
                                            "Share",
                                            tint = White82,
                                            modifier = Modifier.size(16.dp),
                                        )
                                    }
                                    IconButton(
                                        onClick = {
                                            val uri = Uri.parse(
                                                String.format(
                                                    Locale.US,
                                                    "https://www.google.com/maps/dir/?api=1&origin=%.5f,%.5f&destination=%.5f,%.5f&travelmode=driving",
                                                    o.second.latitude, o.second.longitude,
                                                    d.coordinate.latitude, d.coordinate.longitude,
                                                )
                                            )
                                            runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, uri)) }
                                        },
                                        modifier = Modifier.size(32.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.18f)),
                                    ) {
                                        Icon(
                                            Icons.Filled.Navigation,
                                            "Navigate",
                                            tint = Color.White,
                                            modifier = Modifier.size(17.dp),
                                        )
                                    }
                                }
                            }
                        }
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(
                                Modifier
                                    .clip(RoundedCornerShape(999.dp))
                                    .background(hazardColor(activeHazard))
                                    .padding(horizontal = 8.dp, vertical = 3.dp),
                            ) {
                                Text(activeHazard.replaceFirstChar { it.uppercase() }, style = style(11.sp, FontWeight.Bold, Color.Black))
                            }
                            Text(activeHeadline, style = style(14.sp, FontWeight.Medium), modifier = Modifier.weight(1f))
                        }
                        if (hazardSummary != null) {
                            Row(
                                Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(hazardColor(activeHazard).copy(alpha = 0.16f))
                                    .border(1.dp, hazardColor(activeHazard).copy(alpha = 0.35f), RoundedCornerShape(10.dp))
                                    .padding(horizontal = 10.dp, vertical = 7.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Text(hazardSummary, style = style(12.sp, FontWeight.Medium))
                            }
                        }
                        r.provider?.let {
                            Text("Routing: $it · Incidents: ${r.incidents_source ?: "HERE"} · Towns: GeoNames", style = style(11.sp, color = White82))
                        }
                    }
                }
            }

            if (r.alternatives.size > 1) {
                item {
                    Row(
                        Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        r.alternatives.forEach { alt ->
                            val sel = alt.index == selectedAltIndex
                            Column(
                                Modifier
                                    .clip(RoundedCornerShape(12.dp))
                                    .background(Color.Black.copy(alpha = if (sel) 0.36f else 0.22f))
                                    .border(1.dp, Color.White.copy(alpha = if (sel) 0.75f else 0.14f), RoundedCornerShape(12.dp))
                                    .clickable {
                                        selectedAltIndex = alt.index
                                        scrubFraction = 0f
                                    }
                                    .padding(horizontal = 12.dp, vertical = 8.dp),
                                verticalArrangement = Arrangement.spacedBy(3.dp),
                            ) {
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                                    Box(Modifier.size(8.dp).clip(CircleShape).background(hazardColor(alt.worst_hazard_level)))
                                    Text(alt.label, style = style(12.sp, FontWeight.Bold), maxLines = 1)
                                }
                                Text("${TravelFormatting.durationText(alt.duration_s)} · ${formatDist(alt.distance_km)}", style = style(11.sp, color = White82))
                            }
                        }
                    }
                }
            }

            if (r.depart_options.isNotEmpty()) {
                item {
                    val comparisons = r.departureComparisons().associateBy { it.offsetHours }
                    val nowOpt = r.depart_options.firstOrNull { it.offset_hours == 0 }
                    val bestOpt = r.depart_options.minWithOrNull(
                        compareBy<TravelWeatherReport.DepartOption>(
                            { TravelFormatting.hazardRank(it.hazard_level) },
                            { it.duration_s },
                            { it.offset_hours },
                        )
                    )
                    val showBest = bestOpt != null && nowOpt != null && bestOpt.offset_hours > 0 &&
                        TravelFormatting.hazardRank(bestOpt.hazard_level) < TravelFormatting.hazardRank(nowOpt.hazard_level)
                    val bestSummary = if (showBest && bestOpt != null) {
                        comparisons[bestOpt.offset_hours]?.summary
                    } else {
                        r.departureComparisons().firstOrNull { it.arrivalDeltaMinutes <= -3 }?.summary
                    }

                    Card(
                        colors = CardDefaults.cardColors(containerColor = Color.White.copy(alpha = 0.13f)),
                        shape = RoundedCornerShape(16.dp),
                    ) {
                        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                                Text("Departure Timing", style = style(14.sp, FontWeight.SemiBold))
                                Spacer(Modifier.weight(1f))
                                Text("Compare leaving later", style = style(11.sp, color = White82))
                            }
                            Row(
                                Modifier.horizontalScroll(rememberScrollState()),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                r.depart_options.forEach { opt ->
                                    val selected = customDepartEpoch == null && opt.offset_hours == selectedOffsetHours
                                    val isBest = showBest && opt.offset_hours == bestOpt?.offset_hours
                                    val deltaMin = comparisons[opt.offset_hours]?.arrivalDeltaMinutes
                                    Column(
                                        Modifier
                                            .clip(RoundedCornerShape(12.dp))
                                            .background(Color.White.copy(alpha = if (selected) 0.22f else 0.08f))
                                            .border(
                                                1.dp,
                                                Color.White.copy(alpha = if (selected) 0.72f else 0.12f),
                                                RoundedCornerShape(12.dp),
                                            )
                                            .clickable {
                                                customDepartEpoch = null
                                                selectedOffsetHours = opt.offset_hours
                                                loadRoute()
                                            }
                                            .padding(horizontal = 12.dp, vertical = 8.dp),
                                        verticalArrangement = Arrangement.spacedBy(3.dp),
                                    ) {
                                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                                            Box(Modifier.size(8.dp).clip(CircleShape).background(hazardColor(opt.hazard_level)))
                                            Text(if (opt.offset_hours == 0) "Now" else "+${opt.offset_hours}h", style = style(12.sp, FontWeight.Bold))
                                            if (isBest) {
                                                Box(
                                                    Modifier
                                                        .clip(RoundedCornerShape(999.dp))
                                                        .background(Color(0xFF4CAF50))
                                                        .padding(horizontal = 5.dp, vertical = 1.dp),
                                                ) {
                                                    Text("Best", style = style(9.sp, FontWeight.Bold, Color.Black))
                                                }
                                            }
                                        }
                                        Text(TravelFormatting.durationText(opt.duration_s), style = style(14.sp, FontWeight.SemiBold))
                                        if (deltaMin != null && opt.offset_hours != 0) {
                                            val deltaText = when {
                                                deltaMin <= -2 -> "${-deltaMin}m faster"
                                                deltaMin >= 2 -> "+${deltaMin}m slower"
                                                else -> "Same time"
                                            }
                                            val deltaColor = when {
                                                deltaMin <= -2 -> Color(0xFF81C784)
                                                deltaMin >= 2 -> Color(0xFFFFB74D)
                                                else -> White82
                                            }
                                            Text(deltaText, style = style(11.sp, FontWeight.Medium, deltaColor))
                                        } else {
                                            Text(opt.hazard_tags.firstOrNull() ?: "Clear", style = style(11.sp, color = White82))
                                        }
                                    }
                                }
                            }
                            if (bestSummary != null) {
                                Text(bestSummary, style = style(12.sp, color = White82))
                            }
                        }
                    }
                }
            }

            if (activePoly.size >= 2) {
                item {
                    RoutePolylineCard(
                        report = r.copy(polyline = activePoly, waypoints = activeWps),
                        colorByTraffic = mapColorByTraffic,
                        followLive = followLive,
                        liveLocation = gpsLocation,
                        scrubFraction = scrubFraction,
                        onToggleFollow = { followLive = !followLive },
                        onToggleMode = { mapColorByTraffic = !mapColorByTraffic },
                    )
                }
                item {
                    Card(
                        colors = CardDefaults.cardColors(containerColor = Color.Black.copy(alpha = 0.25f)),
                        shape = RoundedCornerShape(16.dp),
                    ) {
                        Column(Modifier.padding(horizontal = 14.dp, vertical = 10.dp)) {
                            val distKm = activeDist * scrubFraction
                            val startEpoch = activeWps.firstOrNull()?.eta_epoch ?: (System.currentTimeMillis() / 1000.0)
                            val eta = startEpoch + activeDur * scrubFraction
                            val wp = activeWps.minByOrNull { kotlin.math.abs(it.distance_km - distKm) }
                            val tempStr = wp?.weather?.temperature_c?.let { " · ${formatTemp(it)}" } ?: ""
                            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                                Text("Preview Drive", style = style(12.sp, FontWeight.SemiBold, White82))
                                Text("${wp?.name ?: "En route"} · ${formatEta(eta)}$tempStr", style = style(12.sp, FontWeight.SemiBold))
                            }
                            Slider(
                                value = scrubFraction,
                                onValueChange = { scrubFraction = it },
                                valueRange = 0f..1f,
                            )
                        }
                    }
                }
            }

            if (roundTrip && returnReport != null) {
                val ret = returnReport!!
                item {
                    Card(
                        colors = CardDefaults.cardColors(containerColor = Color.Black.copy(alpha = 0.25f)),
                        shape = RoundedCornerShape(16.dp),
                    ) {
                        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                                Text("Return Drive (+${returnDelayHours}h)", style = style(14.sp, FontWeight.SemiBold))
                                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                    listOf(2, 4, 6, 8).forEach { h ->
                                        val act = returnDelayHours == h
                                        Box(
                                            Modifier
                                                .clip(RoundedCornerShape(999.dp))
                                                .background(if (act) Color.White else Color.White.copy(alpha = 0.14f))
                                                .clickable {
                                                    returnDelayHours = h
                                                    loadRoute()
                                                }
                                                .padding(horizontal = 7.dp, vertical = 3.dp),
                                        ) {
                                            Text("+${h}h", style = style(11.sp, FontWeight.SemiBold, if (act) Color.Black else Color.White))
                                        }
                                    }
                                }
                            }
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                Box(Modifier.size(9.dp).clip(CircleShape).background(hazardColor(ret.summary.worst_hazard_level)))
                                Text("${TravelFormatting.durationText(ret.summary.duration_s)} · ${ret.summary.headline}", style = style(12.sp))
                            }
                        }
                    }
                }
            }

            if (r.weather_alerts.isNotEmpty()) {
                item {
                    Card(
                        colors = CardDefaults.cardColors(containerColor = Color.White.copy(alpha = 0.13f)),
                        shape = RoundedCornerShape(16.dp),
                    ) {
                        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text("Weather Alerts (${r.weather_alerts.size})", style = style(14.sp, FontWeight.SemiBold, Color(0xFFEF5350)))
                            r.weather_alerts.take(4).forEach { a ->
                                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                    Text(a.event, style = style(12.sp, FontWeight.SemiBold))
                                    if (a.headline != a.event) {
                                        Text(a.headline, style = style(11.sp, color = White82))
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if (r.incidents.isNotEmpty()) {
                item {
                    Card(
                        colors = CardDefaults.cardColors(containerColor = Color.White.copy(alpha = 0.13f)),
                        shape = RoundedCornerShape(16.dp),
                    ) {
                        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text("Traffic Incidents (${r.incidents.size})", style = style(14.sp, FontWeight.SemiBold, Color(0xFFFFB74D)))
                            r.incidents.take(5).forEach { inc ->
                                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                    Text(inc.description, style = style(12.sp))
                                    Text(
                                        if (inc.road_closed) "Road closed" else inc.criticality.replaceFirstChar { it.uppercase() },
                                        style = style(11.sp, color = White82),
                                    )
                                }
                            }
                        }
                    }
                }
            }

            item {
                Card(
                    colors = CardDefaults.cardColors(containerColor = Color.White.copy(alpha = 0.13f)),
                    shape = RoundedCornerShape(16.dp),
                ) {
                    Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Text("Route Forecast", style = style(15.sp, FontWeight.SemiBold))
                        activeWps.forEach { wp ->
                            Row(
                                Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.Top,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                Box(
                                    Modifier
                                        .padding(top = 5.dp)
                                        .size(10.dp)
                                        .clip(CircleShape)
                                        .background(hazardColor(wp.hazard_level)),
                                )
                                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                                        Text(wp.name, style = style(14.sp, FontWeight.SemiBold))
                                        Text(formatEta(wp.eta_epoch), style = style(12.sp, FontWeight.SemiBold, White82))
                                    }
                                    val details = buildList {
                                        add(formatDist(wp.distance_km))
                                        wp.weather?.temperature_c?.let { add(formatTemp(it)) }
                                        wp.weather?.wind_gusts_kmh?.takeIf { it >= 25 }?.let { add("Gusts ${formatWind(it)}") }
                                        wp.weather?.precip_mm?.takeIf { it >= 0.2 }?.let { add(String.format(Locale.US, "%.1f mm", it)) }
                                        wp.elevation_m?.takeIf { it >= 500 }?.let { add("$it m") }
                                    }.joinToString(" · ")
                                    Text(details, style = style(12.sp, color = White82))
                                    wp.station_obs?.let { obs ->
                                        Text("Station ${obs.station}: ${formatTemp(obs.temperature_c)} (${obs.source})", style = style(11.sp, color = White82))
                                    }
                                    if (wp.hazard_tags.isNotEmpty()) {
                                        Text(
                                            wp.hazard_tags.joinToString(" · "),
                                            style = style(11.sp, FontWeight.SemiBold, hazardColor(wp.hazard_level)),
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        } else {
            item {
                Card(
                    colors = CardDefaults.cardColors(containerColor = Color.White.copy(alpha = 0.13f)),
                    shape = RoundedCornerShape(16.dp),
                ) {
                    Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            Box(
                                Modifier.size(42.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.14f)),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(Icons.Filled.DirectionsCar, null, tint = Color.White, modifier = Modifier.size(22.dp))
                            }
                            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text("Plan your drive", style = style(16.sp, FontWeight.Bold))
                                Text("Pick a destination above to check the route.", style = style(12.sp, color = White82))
                            }
                        }
                        HorizontalDivider(color = Color.White.copy(alpha = 0.14f))
                        Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
                            Text("• Live traffic delays & road incidents", style = style(12.sp, FontWeight.Medium))
                            Text("• Weather hazards along every town", style = style(12.sp, FontWeight.Medium))
                            Text("• Best departure time comparisons", style = style(12.sp, FontWeight.Medium))
                        }
                    }
                }
            }
        }
    }

    if (showingDepartPicker) {
        DepartTimePickerDialog(
            initialEpoch = customDepartEpoch ?: (System.currentTimeMillis() / 1000.0 + 3600.0),
            onDismiss = { showingDepartPicker = false },
            onApply = { picked ->
                customDepartEpoch = picked
                showingDepartPicker = false
                loadRoute()
            },
        )
    }

    if (pickingFor != null) {
        TravelPlacePickerDialog(
            title = when (pickingFor) {
                "origin" -> "Choose Origin"
                "via" -> "Choose Stopover"
                else -> "Choose Destination"
            },
            allowCurrentLocation = pickingFor == "origin" && (gpsLocation ?: currentLocation) != null,
            onDismiss = { pickingFor = null },
            onSelect = { chosen ->
                when (pickingFor) {
                    "origin" -> originPlace = chosen
                    "via" -> viaPlace = chosen
                    else -> destPlace = chosen
                }
                pickingFor = null
                loadRoute()
            },
        )
    }
}

@Composable
private fun RoutePolylineCard(
    report: TravelWeatherReport,
    colorByTraffic: Boolean,
    followLive: Boolean,
    liveLocation: Coordinate?,
    scrubFraction: Float,
    onToggleFollow: () -> Unit,
    onToggleMode: () -> Unit,
) {
    val lineColor = if (colorByTraffic) {
        when {
            report.summary.traffic_delay_s >= 600 -> Color(0xFFEF5350)
            report.summary.traffic_delay_s >= 180 -> Color(0xFFFF9800)
            else -> Color(0xFF4CAF50)
        }
    } else {
        hazardColor(report.summary.worst_hazard_level)
    }
    Card(
        colors = CardDefaults.cardColors(containerColor = Color.Black.copy(alpha = 0.25f)),
        shape = RoundedCornerShape(16.dp),
    ) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                Text("Corridor Overview", style = style(12.sp, FontWeight.SemiBold, White82))
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(
                        if (followLive) "Following" else "Follow",
                        style = style(11.sp, FontWeight.SemiBold, if (followLive) Color.Black else Color.White),
                        modifier = Modifier
                            .clip(RoundedCornerShape(999.dp))
                            .background(if (followLive) Color.White else Color.White.copy(alpha = 0.16f))
                            .clickable { onToggleFollow() }
                            .padding(horizontal = 10.dp, vertical = 4.dp),
                    )
                    Text(
                        if (colorByTraffic) "Traffic" else "Weather",
                        style = style(11.sp, FontWeight.SemiBold),
                        modifier = Modifier
                            .clip(RoundedCornerShape(999.dp))
                            .background(Color.White.copy(alpha = 0.16f))
                            .clickable { onToggleMode() }
                            .padding(horizontal = 10.dp, vertical = 4.dp),
                    )
                }
            }
            Canvas(Modifier.fillMaxWidth().height(if (followLive) 210.dp else 150.dp)) {
                val lats = report.polyline.mapNotNull { it.getOrNull(0) }
                val lons = report.polyline.mapNotNull { it.getOrNull(1) }
                if (lats.isEmpty() || lons.isEmpty()) return@Canvas
                val minLat: Double
                val maxLat: Double
                val minLon: Double
                val maxLon: Double
                if (followLive && liveLocation != null) {
                    val delta = 0.045
                    minLat = liveLocation.latitude - delta
                    maxLat = liveLocation.latitude + delta
                    minLon = liveLocation.longitude - delta * 1.3
                    maxLon = liveLocation.longitude + delta * 1.3
                } else {
                    minLat = lats.min(); maxLat = lats.max()
                    minLon = lons.min(); maxLon = lons.max()
                }
                val spanLat = maxOf(0.01, maxLat - minLat)
                val spanLon = maxOf(0.01, maxLon - minLon)
                val pad = 16.dp.toPx()
                val w = size.width - pad * 2
                val h = size.height - pad * 2

                fun mapPt(lat: Double, lon: Double): Offset {
                    val x = pad + ((lon - minLon) / spanLon).toFloat() * w
                    val y = pad + (1f - ((lat - minLat) / spanLat).toFloat()) * h
                    return Offset(x, y)
                }

                val path = Path()
                report.polyline.forEachIndexed { i, p ->
                    if (p.size >= 2) {
                        val pt = mapPt(p[0], p[1])
                        if (i == 0) path.moveTo(pt.x, pt.y) else path.lineTo(pt.x, pt.y)
                    }
                }
                drawPath(
                    path = path,
                    color = lineColor,
                    style = Stroke(width = 5.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round),
                )
                report.waypoints.forEach { wp ->
                    val pt = mapPt(wp.lat, wp.lon)
                    drawCircle(Color.White, radius = 6.dp.toPx(), center = pt)
                    drawCircle(hazardColor(wp.hazard_level), radius = 4.dp.toPx(), center = pt)
                }
                if (colorByTraffic) {
                    report.incidents.take(6).forEach { inc ->
                        val pt = mapPt(inc.lat, inc.lon)
                        drawCircle(if (inc.road_closed) Color(0xFFEF5350) else Color(0xFFFF9800), radius = 4.dp.toPx(), center = pt)
                    }
                }
                liveLocation?.let { loc ->
                    val pt = mapPt(loc.latitude, loc.longitude)
                    drawCircle(Color(0xFF2196F3).copy(alpha = 0.28f), radius = 12.dp.toPx(), center = pt)
                    drawCircle(Color.White, radius = 7.dp.toPx(), center = pt)
                    drawCircle(Color(0xFF2196F3), radius = 5.dp.toPx(), center = pt)
                }
                if (scrubFraction > 0f && report.polyline.size >= 2) {
                    val idx = (scrubFraction * (report.polyline.size - 1)).toInt().coerceIn(0, report.polyline.size - 1)
                    val p = report.polyline[idx]
                    if (p.size >= 2) {
                        val pt = mapPt(p[0], p[1])
                        drawCircle(Color.White, radius = 8.dp.toPx(), center = pt)
                        drawCircle(Color(0xFF1E88E5), radius = 6.dp.toPx(), center = pt)
                    }
                }
            }
            if (followLive && liveLocation != null && report.polyline.size >= 2) {
                var bestIdx = 0
                var bestD2 = Double.MAX_VALUE
                report.polyline.forEachIndexed { idx, p ->
                    if (p.size >= 2) {
                        val dLat = p[0] - liveLocation.latitude
                        val dLon = p[1] - liveLocation.longitude
                        val d2 = dLat * dLat + dLon * dLon
                        if (d2 < bestD2) {
                            bestD2 = d2
                            bestIdx = idx
                        }
                    }
                }
                val fracDone = bestIdx.toDouble() / maxOf(1, report.polyline.size - 1)
                val remFrac = maxOf(0.0, 1.0 - fracDone)
                val remKm = report.summary.distance_km * remFrac
                val remSec = (report.summary.duration_s * remFrac).toInt()
                val doneKm = report.summary.distance_km * fracDone
                val nextWp = report.waypoints.firstOrNull { it.distance_km > doneKm + 1.0 }?.name
                Text(
                    "${formatDist(remKm)} left · ${TravelFormatting.durationText(remSec)}" + (nextWp?.let { " → $it" } ?: ""),
                    style = style(11.sp, FontWeight.SemiBold),
                )
            }
        }
    }
}

@Composable
private fun TravelPlacePickerDialog(
    title: String,
    allowCurrentLocation: Boolean,
    onDismiss: () -> Unit,
    onSelect: (SavedPlace?) -> Unit,
) {
    var query by remember { mutableStateOf("") }
    var results by remember { mutableStateOf<List<SavedPlace>>(emptyList()) }

    LaunchedEffect(query) {
        val q = query.trim()
        if (q.length < 2) {
            results = emptyList()
            return@LaunchedEffect
        }
        delay(350)
        results = runCatching { PlaceSearch().search(q) }.getOrDefault(emptyList())
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(
                    value = query,
                    onValueChange = { query = it },
                    placeholder = { Text("City or town") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                if (allowCurrentLocation) {
                    TextButton(onClick = { onSelect(null) }) {
                        Text("Use Current Location")
                    }
                }
                LazyColumn(Modifier.heightIn(max = 260.dp)) {
                    val itemsToShow = if (results.isNotEmpty()) results else Prefs.places
                    items(itemsToShow) { p ->
                        Column(
                            Modifier
                                .fillMaxWidth()
                                .clickable { onSelect(p) }
                                .padding(vertical = 8.dp),
                        ) {
                            Text(p.name, fontWeight = FontWeight.Medium)
                            p.detail?.let { Text(it, fontSize = 12.sp, color = Color.Gray) }
                        }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) { Text("Cancel") }
        },
    )
}

@Composable
private fun DepartTimePickerDialog(
    initialEpoch: Double,
    onDismiss: () -> Unit,
    onApply: (Double) -> Unit,
) {
    val now = remember { System.currentTimeMillis() / 1000.0 }
    val maxEpoch = now + 7 * 86400.0
    var chosen by remember { mutableDoubleStateOf(initialEpoch.coerceIn(now, maxEpoch)) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Departure Time") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(formatDepartFull(chosen), fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(onClick = { chosen = (chosen - 3600).coerceIn(now, maxEpoch) }) { Text("-1h") }
                    OutlinedButton(onClick = { chosen = (chosen + 3600).coerceIn(now, maxEpoch) }) { Text("+1h") }
                    OutlinedButton(onClick = { chosen = (chosen + 86400).coerceIn(now, maxEpoch) }) { Text("+1d") }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TextButton(onClick = { chosen = (now + 6 * 3600).coerceIn(now, maxEpoch) }) { Text("+6h") }
                    TextButton(onClick = { chosen = (now + 12 * 3600).coerceIn(now, maxEpoch) }) { Text("+12h") }
                    TextButton(onClick = { chosen = (now + 24 * 3600).coerceIn(now, maxEpoch) }) { Text("+24h") }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { onApply(chosen) }) { Text("Apply") }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Cancel") }
        },
    )
}

private fun formatDepartShort(epoch: Double): String {
    val fmt = SimpleDateFormat("EEE h:mm a", Locale.getDefault())
    return fmt.format(Date((epoch * 1000).toLong()))
}

private fun formatDepartFull(epoch: Double): String {
    val fmt = SimpleDateFormat("EEE, MMM d · h:mm a", Locale.getDefault())
    return fmt.format(Date((epoch * 1000).toLong()))
}

private fun hazardColor(level: String): Color = when (level.lowercase()) {
    "severe" -> Color(0xFFEF5350)
    "moderate" -> Color(0xFFFF9800)
    "caution" -> Color(0xFFFFEB3B)
    else -> Color(0xFF4CAF50)
}

private fun formatEta(epoch: Double): String {
    val fmt = SimpleDateFormat("h:mm a", Locale.getDefault())
    return fmt.format(Date((epoch * 1000).toLong()))
}

private fun formatTemp(c: Double): String =
    if (Prefs.units.temperature == TemperatureUnit.fahrenheit) "${Math.round(c * 9 / 5 + 32)}°F"
    else "${Math.round(c)}°C"

private fun formatWind(kmh: Double): String =
    if (Prefs.units.wind == WindUnit.mph) "${Math.round(kmh * 0.621371)} mph"
    else "${Math.round(kmh)} km/h"

private fun formatDist(km: Double): String =
    if (Prefs.units.distance == DistanceUnit.mi) "${Math.round(km / 1.609344)} mi"
    else "${Math.round(km)} km"

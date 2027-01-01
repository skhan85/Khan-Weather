package com.khanweather.app

import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Bolt
import androidx.compose.material.icons.filled.DirectionsCar
import androidx.compose.material.icons.filled.Hiking
import androidx.compose.material.icons.filled.Grain
import androidx.compose.material.icons.automirrored.filled.*
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.khanweather.core.*
import kotlin.math.PI
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/** Everything the main screen shows, in the iPhone app's order. */
@Composable
fun ForecastList(
    forecast: Forecast,
    alerts: List<WeatherAlert>,
    airQuality: AirQuality?,
    normals: ClimateNormals?,
    placeName: String?,
    isSavedPlace: Boolean,
    usingFallbackLocation: Boolean,
    nav: (Screen) -> Unit,
    /** This phone's report the Now card is showing. */
    ownReport: ConditionReport? = null,
    /** null hides "What's it doing outside?" (saved places, or no real location). */
    onReport: ((ReportKind) -> Unit)? = null,
    onUndoReport: () -> Unit = {},
    /** A refresh is running: an old copy on screen says "Updating" rather than "Couldn't refresh". */
    refreshing: Boolean = false,
    compareSummary: CommuteCompare.Summary? = null,
) {
    val zone = forecast.timeZoneIdentifier
    val days = forecast.displayDaily()
    val today = forecast.displayDay()
    val weekLow = days.minOfOrNull { it.low } ?: 0.0
    val weekHigh = days.maxOfOrNull { it.high } ?: 0.0
    val localNormals = normals?.takeIf { it.covers(forecast.location) }
    fun normalHigh(d: DailyForecast) = localNormals?.normal(d.date, zone)?.first
    val vsNormal = today?.let { t -> normalHigh(t)?.let { n -> NormalComparison.shortText(t.high, n) to NormalComparison.trend(t.high, n) } }
    val vsYesterday = forecast.changeSinceYesterday()?.let { YesterdayComparison.shortText(it) to YesterdayComparison.trend(it) }
    val hourText: (Epoch) -> String = { TimeText.hour(it, zone) }
    val twoColumns = LocalConfiguration.current.screenWidthDp >= 700

    var orderText by remember { mutableStateOf(Prefs.homeCardOrder) }
    var hiddenText by remember { mutableStateOf(Prefs.homeCardsHidden) }
    var showDetails by remember { mutableStateOf(Prefs.showDetails) }
    var showAir by remember { mutableStateOf(Prefs.showAirQuality) }
    var customizing by remember { mutableStateOf(Prefs.prefs.getBoolean("customizeScreen", false)) }
    var selectedActivity by remember { mutableStateOf<ActivityWindow?>(null) }
    selectedActivity?.let { sel ->
        ActivityWindowsDetailDialog(
            initialKind = sel.kind,
            windows = ActivityWindows.best(forecast, airQuality),
            forecast = forecast,
            airQuality = airQuality,
            onDismiss = { selectedActivity = null },
        )
    }
    fun isShown(card: HomeCard) = when (card) {
        HomeCard.details -> showDetails
        HomeCard.airQuality -> showAir
        else -> card !in HomeCard.hidden(hiddenText)
    }
    val shownCards = HomeCard.order(orderText).filter { isShown(it) }

    @Composable
    fun NowTopBlock() {
        if (usingFallbackLocation) {
            Section(null, null) {
                NoteRow(Icons.Filled.LocationOff, "Location is off, so this shows Toronto. Allow location for Khan Weather for weather where you are.")
            }
        }
        if (nowEpoch() - forecast.fetchedAt > 45 * 60) {
            Section(null, null) {
                val from = TimeText.dayAndTime(forecast.fetchedAt, zone)
                NoteRow(Icons.Filled.History, if (refreshing) "Updating. This is the forecast from $from."
                    else "Couldn't refresh. This is the forecast from $from; pull down to try again.")
            }
        }
        var hazards by remember(forecast.fetchedAt) { mutableStateOf<WeatherLoader.RelayHazards?>(null) }
        LaunchedEffect(forecast.fetchedAt) {
            val storms = forecast.radar?.isPrecipitating == true || forecast.nowcast() != null
            val cold = forecast.current.temperature <= 3.0
            hazards = WeatherLoader.relayHazards(forecast.location, storms = storms, cold = cold)
        }
        for (b in hazards?.banners().orEmpty()) {
            val bIcon = when (b.kind) {
                "lightning" -> Icons.Filled.Bolt
                "hail" -> Icons.Filled.Grain
                else -> Icons.Filled.DirectionsCar
            }
            Section(null, null) { LabelLine(bIcon, b.text) }
        }
        NowCard(forecast, placeName, isSavedPlace, today,
            Outlook.headline(forecast, hourText = hourText),
            WhatToWear.tip(forecast.current, forecast.hoursStartingNow(count = 13).drop(1), hourText = hourText),
            vsNormal, vsYesterday, ownReport, onReport, onUndoReport, alerts,
            trend = listOfNotNull(Outlook.text(forecast, hourText = hourText).takeIf { it != Outlook.headline(forecast, hourText = hourText) },
                Outlook.dryWindow(forecast, hourText = hourText)).joinToString("\n").ifEmpty { null })
        if (compareSummary != null) {
            Spacer(Modifier.height(10.dp))
            Section("Quick compare", Icons.Filled.SwapHoriz, PaddingValues(horizontal = 16.dp, vertical = 10.dp)) {
                Text(compareSummary.headline, style = style(12.sp, FontWeight.SemiBold, Gold))
                Spacer(Modifier.height(8.dp))
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    CompareColumn(Modifier.weight(1f), compareSummary.primaryName, compareSummary.primaryTemp,
                        compareSummary.primaryCondition, compareSummary.primaryIsDay, compareSummary.primaryPrecipChance)
                    Box(Modifier.width(1.dp).height(40.dp).background(Color.White.copy(alpha = 0.2f)))
                    CompareColumn(Modifier.weight(1f), compareSummary.compareName, compareSummary.compareTemp,
                        compareSummary.compareCondition, compareSummary.compareIsDay, compareSummary.comparePrecipChance)
                }
            }
        }
        Spacer(Modifier.height(14.dp))
    }

    @Composable
    fun RenderCard(card: HomeCard) {
        when (card) {
                HomeCard.nextTwoHours -> {
                    val n = forecast.nowcast()
                    val dry = if (n == null) forecast.dryHeadline() else null
                    if (n != null || dry != null) {
                        Section("Next 2 hours", Icons.Filled.Umbrella) {
                            NextTwoHours(n, forecast.nowcastSlots(), dry, forecast.nowcastChips(), zone,
                                modelList = forecast.nowcastModelList { TimeText.time(it, zone) },
                                stationList = forecast.nowcastStationList { TimeText.time(it, zone) })
                        }
                    }
                }
                HomeCard.todayTonight -> {
                val parts = forecast.dayParts()
                if (parts.size == 4) Section("Today and tonight", Icons.Filled.WbTwilight, PaddingValues(10.dp)) { DayPartsRow(parts) }
                }
                HomeCard.hourly -> {
                val count = Prefs.hourlyCount
                Section("Next $count hours", Icons.Filled.Schedule, PaddingValues(vertical = 8.dp)) {
                    HourlyCurve(forecast.hoursStartingNow(count = count), zone, firstIsNow = true) { nav(Screen.Hour(it, zone)) }
                }
                }
                HomeCard.radar -> {
                // Live radar loop. Environment Canada in Canada and the US, RainViewer elsewhere.
                Section("Radar", Icons.Filled.Radar, PaddingValues(horizontal = 12.dp, vertical = 12.dp)) {
                    RadarCard(forecast.location) { nav(Screen.Radar) }
                }
                }
                HomeCard.weekend -> {
                Box(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp))
                        .background(Color.White.copy(alpha = 0.10f))
                        .clickable { nav(Screen.Weekend) }
                        .padding(horizontal = 14.dp, vertical = 12.dp)
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Icon(Icons.Filled.WbSunny, null, tint = rgb(1.0, 0.82, 0.28), modifier = Modifier.size(20.dp))
                        Column(Modifier.weight(1f)) {
                            Text("Weekend forecast", style = style(14.sp, FontWeight.SemiBold, Color.White))
                            Text("Fri–Sun · Morn / Aft / Eve / Night", style = style(12.sp, color = Color.White.copy(alpha = 0.68f)))
                        }
                        Icon(Icons.Filled.ChevronRight, null, tint = Color.White.copy(alpha = 0.55f))
                    }
                }
                }
                HomeCard.daily -> {
                var showExtendedDays by remember { mutableStateOf(false) }
                val haptic = LocalHapticFeedback.current
                Section("${forecast.daily.size}-day forecast", Icons.Filled.CalendarMonth, PaddingValues(horizontal = 16.dp, vertical = 2.dp)) {
                    WeekOutlook.text(days, zone)?.let {
                        Text(it, style = style(14.sp, FontWeight.SemiBold), modifier = Modifier.padding(vertical = 10.dp))
                        RowDivider()
                    }
                    days.forEachIndexed { i, day ->
                        if (i == OpenMeteoProvider.LESS_CERTAIN_FROM) {
                            Row(
                                Modifier.fillMaxWidth()
                                    .clickable(onClickLabel = if (showExtendedDays) "Hide extended days" else "Show extended days") {
                                        showExtendedDays = !showExtendedDays
                                        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                    }
                                    .padding(top = 10.dp, bottom = 6.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(Icons.Filled.Visibility, null, tint = Color.White.copy(alpha = 0.75f), modifier = Modifier.size(14.dp))
                                Spacer(Modifier.width(6.dp))
                                Text("Days ${OpenMeteoProvider.LESS_CERTAIN_FROM + 1}–${days.size} · Further out, so less certain",
                                    style = style(12.sp, FontWeight.SemiBold, Color.White.copy(alpha = 0.75f)),
                                    modifier = Modifier.weight(1f))
                                Icon(if (showExtendedDays) Icons.Filled.KeyboardArrowUp else Icons.Filled.KeyboardArrowDown, null,
                                    tint = Color.White.copy(alpha = 0.6f), modifier = Modifier.size(18.dp))
                            }
                        }
                        if (i < OpenMeteoProvider.LESS_CERTAIN_FROM || showExtendedDays) {
                            LinkRow({ nav(Screen.Day(day, i)) }) {
                                Box(Modifier.weight(1f).alpha(if (i >= OpenMeteoProvider.LESS_CERTAIN_FROM) 0.75f else 1f)) {
                                    DailyRow(day, i == 0, zone, weekLow, weekHigh, if (i == 0) forecast.current.temperature else null,
                                        normalHigh(day)?.let { NormalComparison.trend(day.high, it) }, forecast.likelySnow(day))
                                }
                            }
                            if (i < days.lastIndex && (i + 1 < OpenMeteoProvider.LESS_CERTAIN_FROM || showExtendedDays)) RowDivider()
                        }
                    }
                    RowDivider()
                    LinkRow({ nav(Screen.Month) }) {
                        Icon(Icons.Filled.CalendarMonth, null, tint = Gold, modifier = Modifier.size(20.dp))
                        Spacer(Modifier.width(12.dp))
                        Text("Month at a glance", style = style(15.sp, FontWeight.SemiBold))
                    }
                    // Yesterday's forecast against what was recorded, for where the user is (AccuracyTracker).
                    if (!isSavedPlace && !usingFallbackLocation) {
                        AccuracyTracker.howWeDidLine(forecast.cal.zone)?.let { line ->
                            RowDivider()
                            LinkRow({ nav(Screen.Accuracy) }) {
                                Icon(Icons.Filled.TrackChanges, null, tint = Gold, modifier = Modifier.size(20.dp))
                                Spacer(Modifier.width(12.dp))
                                Text(line, style = style(15.sp, FontWeight.SemiBold))
                            }
                        }
                    }
                }
                }
                HomeCard.details -> Section("Today", Icons.Filled.WbSunny, PaddingValues(10.dp)) { TodayDetails(forecast) }
                HomeCard.airQuality -> {
                    val rest = forecast.restOfTodayHours()
                    val uvNow = forecast.hour()?.uvIndex
                    val uvPeak = rest.mapNotNull { it.uvIndex }.maxOrNull()
                    val hasAir = airQuality != null && (airQuality.usAQI != null || airQuality.aqhi != null)
                    val activityWindows = ActivityWindows.best(forecast, airQuality)
                    if (hasAir || uvNow != null || uvPeak != null || activityWindows.isNotEmpty()) {
                        Section("Outdoor wellbeing", Icons.Filled.Hiking) {
                            if (hasAir || uvNow != null || uvPeak != null) {
                                OutdoorWellbeingCard(airQuality, uvNow, uvPeak, DetailNotes.uv(rest) { t -> TimeText.hour(t, zone) })
                            }
                            if (activityWindows.isNotEmpty()) {
                                if (hasAir || uvNow != null || uvPeak != null) Spacer(Modifier.height(10.dp))
                                ActivityWindowsRow(activityWindows, zone) { selectedActivity = it }
                            }
                        }
                    }
                }
            }
    }

    @Composable
    fun FooterBlock() {
        Section(null, null, PaddingValues(horizontal = 16.dp, vertical = 4.dp)) {
            Row(Modifier.fillMaxWidth().clickable { customizing = true }.padding(vertical = 10.dp),
                horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Filled.Tune, null, tint = Gold, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(8.dp))
                Text("Customize weather screen", style = style(14.sp, FontWeight.SemiBold))
            }
        }
        Section(null, null, PaddingValues(horizontal = 16.dp, vertical = 4.dp)) {
            LinkRow({ nav(Screen.Sources) }) {
                Column {
                    Text("Sources: " + Credits.shortNames(forecast, alerts).joinToString(", "), style = style(13.sp))
                    Text("Updated ${TimeText.time(forecast.fetchedAt, java.time.ZoneId.systemDefault().id)}", style = style(13.sp, color = White82))
                }
            }
        }
    }

    if (twoColumns) {
        Row(Modifier.fillMaxSize()) {
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(top = 4.dp, bottom = 24.dp)) {
                NowTopBlock()
                for (card in shownCards.filter { it.leftColumn }) RenderCard(card)
            }
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(top = 4.dp, bottom = 24.dp)) {
                for (card in shownCards.filter { !it.leftColumn }) RenderCard(card)
                FooterBlock()
            }
        }
    } else {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(top = 4.dp, bottom = 24.dp)) {
            NowTopBlock()
            for (card in shownCards) RenderCard(card)
            FooterBlock()
        }
    }

    if (customizing) {
        CustomizeHomeDialog(
            order = HomeCard.order(orderText), isShown = { isShown(it) },
            onOrder = { cards -> orderText = cards.joinToString(",") { it.name }; Prefs.homeCardOrder = orderText },
            onShown = { card, on ->
                when (card) {
                    HomeCard.details -> { showDetails = on; Prefs.showDetails = on }
                    HomeCard.airQuality -> { showAir = on; Prefs.showAirQuality = on }
                    else -> {
                        val hidden = HomeCard.hidden(hiddenText).toMutableSet()
                        if (on) hidden.remove(card) else hidden.add(card)
                        hiddenText = hidden.map { it.name }.sorted().joinToString(",")
                        Prefs.homeCardsHidden = hiddenText
                    }
                }
            },
            onReset = {
                orderText = ""; hiddenText = ""; showDetails = true; showAir = true
                Prefs.homeCardOrder = ""; Prefs.homeCardsHidden = ""; Prefs.showDetails = true; Prefs.showAirQuality = true
            },
            onDismiss = { customizing = false; Prefs.prefs.edit().putBoolean("customizeScreen", false).apply() },
        )
    }
}

/** Environment Canada's North American mosaic covers Canada and the continental US/Alaska. */
fun radarCovers(c: Coordinate) = c.latitude in 24.0..70.0 && c.longitude in -168.0..-50.0

@Composable
fun NoteRow(icon: androidx.compose.ui.graphics.vector.ImageVector, text: String) {
    Row(verticalAlignment = Alignment.Top) {
        Icon(icon, null, tint = Color.White, modifier = Modifier.size(18.dp))
        Spacer(Modifier.width(10.dp))
        Text(text, style = style(13.sp))
    }
}

/**
 * The Now card, compact: an alert strip on top (when there is one), then one row with the icon,
 * the big temperature and condition / feels / today's high and low, then one sentence in a pill.
 * Tapping the pill opens the rest (what to wear, against normal and yesterday, humidity and wind,
 * where the reading came from). Saad liked The Weather Network's layout, 2026-12-07.
 */
@Composable
fun NowCard(
    forecast: Forecast, placeName: String?, isSavedPlace: Boolean, today: DailyForecast?,
    outlook: String?, wear: String?, vsNormal: Pair<String, Int>?, vsYesterday: Pair<String, Int>?,
    ownReport: ConditionReport? = null, onReport: ((ReportKind) -> Unit)? = null, onUndoReport: () -> Unit = {},
    alerts: List<WeatherAlert> = emptyList(),
    /** The temperature outlook (and driest window), under the pill when the pill says something else. */
    trend: String? = null,
) {
    // CI screenshots: `--ez showReportSheet true` opens the picker.
    var picking by remember { mutableStateOf(onReport != null && Prefs.prefs.getBoolean("showReportSheet", false)) }
    if (picking && onReport != null) {
        ReportPicker(forecast.current.isDay, ownReport?.kind, onDismiss = { picking = false }) {
            onReport(it); picking = false
        }
    }
    var showingAlerts by remember { mutableStateOf(false) }
    if (showingAlerts && alerts.isNotEmpty()) {
        androidx.compose.ui.window.Dialog(onDismissRequest = { showingAlerts = false }) {
            Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                for (a in alerts) AlertCard(a, forecast.timeZoneIdentifier, startExpanded = true)
            }
        }
    }
    // Remembered, so someone who likes the details open keeps them open.
    var expanded by remember { mutableStateOf(Prefs.prefs.getBoolean("nowCardExpanded", false)) }
    val current = forecast.current
    val observation = forecast.observation
    val feelsFirst = Prefs.feelsLikeFirst
    val feelsLabel = WeatherFormat.feelsLikeLabel(current.feelsLikeKind)
    val feelsText = when {
        feelsFirst -> "Actual ${WeatherFormat.temperature(current.temperature)}"
        feelsLabel == "Feels like" -> "Feels ${WeatherFormat.temperature(current.feelsLike)}"
        else -> "$feelsLabel ${WeatherFormat.temperature(current.feelsLike)}"
    }
    val pillText = outlook ?: wear
    val shape = RoundedCornerShape(28.dp)
    Column(
        Modifier.padding(horizontal = 16.dp).fillMaxWidth().clip(shape)
            .background(Brush.linearGradient(listOf(Color.White.copy(alpha = 0.22f), Color.White.copy(alpha = 0.06f))))
            .border(1.dp, Color.White.copy(alpha = 0.3f), shape)
            .animateContentSize(),
    ) {
        alerts.firstOrNull()?.let { first ->
            val fill = if (first.risk == WeatherAlert.Risk.unknown && first.kind != WeatherAlert.Kind.warning) Color(0.74f, 0.74f, 0.74f) else alertColour(first)
            val ink = Color.Black.copy(alpha = 0.85f)
            Row(
                Modifier.fillMaxWidth().background(fill).clickable { showingAlerts = true }.padding(horizontal = 18.dp, vertical = 11.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(when (first.kind) {
                    WeatherAlert.Kind.warning -> Icons.Filled.Warning
                    WeatherAlert.Kind.watch -> Icons.Filled.Visibility
                    WeatherAlert.Kind.advisory -> Icons.Filled.Error
                    else -> Icons.Filled.Info
                }, null, tint = ink, modifier = Modifier.size(20.dp))
                Spacer(Modifier.width(10.dp))
                Text(first.headline, style = style(15.sp, FontWeight.Bold, ink), maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f))
                if (alerts.size > 1) {
                    Spacer(Modifier.width(8.dp))
                    Text("+${alerts.size - 1} more", style = style(12.sp, FontWeight.Bold, ink),
                        modifier = Modifier.clip(RoundedCornerShape(50)).background(Color.Black.copy(alpha = 0.15f)).padding(horizontal = 7.dp, vertical = 2.dp))
                }
                Spacer(Modifier.width(6.dp))
                Icon(Icons.Filled.ChevronRight, null, tint = ink, modifier = Modifier.size(20.dp))
            }
        }
        Column(Modifier.padding(start = 18.dp, end = 18.dp, top = 14.dp, bottom = 16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (placeName != null) {
                    Icon(if (isSavedPlace) Icons.Filled.Place else Icons.Filled.NearMe, null, tint = Color.White, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(placeName, style = style(17.sp, FontWeight.Bold, shadow = true), maxLines = 1, overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f))
                } else Spacer(Modifier.weight(1f))
                val context = LocalContext.current
                val condText = observation?.conditionText ?: current.condition.description
                val shareSummary = buildString {
                    append("${placeName ?: "Current location"}: ${WeatherFormat.temperature(current.temperature)}, $condText")
                    if (today != null) append(" · H ${WeatherFormat.temperature(today.high)} / L ${WeatherFormat.temperature(today.low)}")
                    if (pill != null) append(" · $pill")
                }
                Box(
                    Modifier.clip(RoundedCornerShape(50)).background(Color.Black.copy(alpha = 0.22f))
                        .border(1.dp, Color.White.copy(alpha = 0.25f), RoundedCornerShape(50))
                        .clickable {
                            val send = android.content.Intent(android.content.Intent.ACTION_SEND).apply {
                                type = "text/plain"
                                putExtra(android.content.Intent.EXTRA_TEXT, shareSummary)
                            }
                            context.startActivity(android.content.Intent.createChooser(send, "Share forecast"))
                        }
                        .padding(horizontal = 8.dp, vertical = 4.dp),
                ) { Icon(Icons.Filled.Share, "Share current forecast", tint = Color.White, modifier = Modifier.size(15.dp)) }
                Spacer(Modifier.width(8.dp))
                if (onReport != null) {
                    Box(
                        Modifier.clip(RoundedCornerShape(50)).background(Color.Black.copy(alpha = 0.22f))
                            .border(1.dp, Gold.copy(alpha = 0.7f), RoundedCornerShape(50))
                            .clickable { picking = true }.padding(horizontal = 8.dp, vertical = 4.dp),
                    ) { Icon(Icons.Filled.PanTool, "Wrong weather condition? Report what it's doing", tint = Color.White, modifier = Modifier.size(15.dp)) }
                    Spacer(Modifier.width(10.dp))
                }
                GoldPill("NOW")
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                IconBadge(current.condition, current.isDay, 68.dp)
                Spacer(Modifier.width(12.dp))
                Text(WeatherFormat.temperature(if (feelsFirst) current.feelsLike else current.temperature),
                    style = style(62.sp, FontWeight.Bold, shadow = true).copy(lineHeight = 66.sp), maxLines = 1, softWrap = false)
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f)) {
                    Text(observation?.conditionText ?: current.condition.description, style = style(19.sp, FontWeight.SemiBold, shadow = true), maxLines = 2)
                    Text(feelsText, style = style(15.sp, FontWeight.SemiBold, Color.White.copy(alpha = 0.85f), shadow = true), maxLines = 1)
                    if (today != null) {
                        Text("H: ${WeatherFormat.temperature(today.high)}  L: ${WeatherFormat.temperature(today.low)}",
                            style = style(15.sp, FontWeight.SemiBold, Color.White.copy(alpha = 0.85f), shadow = true), maxLines = 1)
                    }
                }
            }
            Row(
                Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(Color.Black.copy(alpha = 0.2f))
                    .clickable {
                        expanded = !expanded
                        Prefs.prefs.edit().putBoolean("nowCardExpanded", expanded).apply()
                    }
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(pillIcon(pillText), null, tint = Gold, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(10.dp))
                Text(pillText ?: "More about now", style = style(15.sp, FontWeight.SemiBold, shadow = true), modifier = Modifier.weight(1f))
                Spacer(Modifier.width(6.dp))
                Icon(if (expanded) Icons.Filled.KeyboardArrowUp else Icons.Filled.KeyboardArrowDown, if (expanded) "Show less" else "Show more",
                    tint = Color.White.copy(alpha = 0.75f), modifier = Modifier.size(20.dp))
            }
            if (expanded) {
                if (trend != null) LabelLine(Icons.Filled.Thermostat, trend)
                if (wear != null && outlook != null) LabelLine(Icons.Filled.Checkroom, wear)
                val comparisons = listOfNotNull(vsNormal, vsYesterday)
                comparisons.firstOrNull()?.let { first ->
                    LabelLine(if (first.second > 0) Icons.Filled.WbSunny else if (first.second < 0) Icons.Filled.AcUnit else Icons.Filled.Thermostat,
                        comparisons.joinToString(" · ") { it.first })
                }
                Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    current.humidity?.let { FactChip(WeatherFormat.percent(it), Icons.Filled.WaterDrop) }
                    current.windSpeed?.let { FactChip(WeatherFormat.wind(it), Icons.Filled.Air) }
                }
                val zone = forecast.timeZoneIdentifier
                val caption = when {
                    observation != null && observation.isLocal ->
                        "Temperature from ${WeatherFormat.readingSource(observation)}, ${TimeText.time(observation.observedAt, zone)}." +
                            (WeatherFormat.tieBreakNote(observation)?.let { " $it" } ?: "") +
                            " Sky from ${forecast.skySource ?: "the forecast"}."
                    observation != null || forecast.skySource != null -> "Sky from ${forecast.skySource ?: "the forecast"}. Temperature is the forecast for your spot."
                    else -> "Model estimate (no nearby station)"
                }
                Text(caption, style = style(13.sp, color = Color.White.copy(alpha = 0.88f), shadow = true))
                // What the relay found when it looked again at this phone's "that's wrong" report.
                val reportCheck = forecast.nowcastEvidence?.reportCheck
                if (reportCheck != null && ownReport != null) {
                    Row(verticalAlignment = Alignment.Top) {
                        Icon(Icons.Filled.Verified, null, tint = Color.White.copy(alpha = 0.88f),
                            modifier = Modifier.size(15.dp).padding(top = 1.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(reportCheck, style = style(13.sp, color = Color.White.copy(alpha = 0.88f), shadow = true))
                    }
                }
                if (onReport != null && ownReport != null) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                        Row(
                            Modifier.clip(RoundedCornerShape(50)).background(Color.Black.copy(alpha = 0.22f))
                                .border(1.dp, Gold.copy(alpha = 0.7f), RoundedCornerShape(50))
                                .clickable { picking = true }.padding(horizontal = 12.dp, vertical = 7.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(Icons.Filled.PanTool, null, tint = Color.White, modifier = Modifier.size(16.dp))
                            Spacer(Modifier.width(6.dp))
                            Text("Changed? Report again", style = style(14.sp, FontWeight.SemiBold, shadow = true))
                        }
                        Text("Undo", style = style(14.sp, FontWeight.SemiBold, Gold), modifier = Modifier.clickable { onUndoReport() })
                    }
                }
            }
        }
    }
}

/** An icon that matches the pill's sentence. */
private fun pillIcon(text: String?): androidx.compose.ui.graphics.vector.ImageVector {
    val t = text.orEmpty().lowercase()
    return when {
        "thunder" in t -> Icons.Filled.Thunderstorm
        "snow" in t || "flurr" in t -> Icons.Filled.AcUnit
        listOf("rain", "drizzle", "shower", "umbrella").any { it in t } -> Icons.Filled.Umbrella
        "wind" in t || "gust" in t -> Icons.Filled.Air
        listOf("cool", "low of", "drop", "colder").any { it in t } -> Icons.AutoMirrored.Filled.TrendingDown
        listOf("warm", "high of", "rising").any { it in t } -> Icons.AutoMirrored.Filled.TrendingUp
        else -> Icons.Filled.ChatBubble
    }
}

/** "What's it doing now?": one tap corrects the Now card here, on family phones nearby and in the widgets. */
@Composable
fun ReportPicker(isDay: Boolean, current: ReportKind?, onDismiss: () -> Unit, onPick: (ReportKind) -> Unit) {
    androidx.compose.ui.window.Dialog(onDismissRequest = onDismiss) {
        Column(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp)).background(Color(0xFF1C2B44)).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text("Report Weather Condition", style = style(20.sp, FontWeight.Bold))
            Text("Tap what you see. The Now card uses it for the next 45 minutes, and family nearby see it too.",
                style = style(13.sp, color = Color.White.copy(alpha = 0.8f)))
            val kinds = listOf(ReportKind.clear, ReportKind.partlyCloudy, ReportKind.cloudy, ReportKind.fog,
                ReportKind.drizzle, ReportKind.rain, ReportKind.heavyRain, ReportKind.thunderstorm,
                ReportKind.flurries, ReportKind.snow, ReportKind.rainAndSnow, ReportKind.freezingRain)
            for (row in kinds.chunked(3)) {
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    for (k in row) {
                        Column(
                            Modifier.weight(1f).clip(RoundedCornerShape(14.dp))
                                .background(if (k == current) Gold.copy(alpha = 0.28f) else Color.White.copy(alpha = 0.10f))
                                .border(2.dp, if (k == current) Gold else Color.Transparent, RoundedCornerShape(14.dp))
                                .clickable { onPick(k) }.padding(vertical = 10.dp, horizontal = 4.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                        ) {
                            IconBadge(k.condition, isDay, 40.dp, heavy = k == ReportKind.heavyRain, mixed = k == ReportKind.rainAndSnow)
                            Spacer(Modifier.height(4.dp))
                            Text(k.label(isDay), style = style(13.sp, FontWeight.SemiBold), maxLines = 2,
                                textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                        }
                    }
                    repeat(3 - row.size) { Spacer(Modifier.weight(1f)) }
                }
            }
        }
    }
}

@Composable
fun LabelLine(icon: androidx.compose.ui.graphics.vector.ImageVector, text: String) {
    Row(verticalAlignment = Alignment.Top) {
        Icon(icon, null, tint = Gold, modifier = Modifier.size(18.dp).padding(top = 1.dp))
        Spacer(Modifier.width(8.dp))
        Text(text, style = style(15.sp, FontWeight.SemiBold, shadow = true))
    }
}

/** One day in the list: weekday, icon, chance of rain or snow, and the high-to-low bar. */
@Composable
fun DailyRow(day: DailyForecast, isToday: Boolean, zone: String, weekLow: Double, weekHigh: Double, current: Double?, normalTrend: Int?,
             snowRange: Pair<Double, Double>? = null) {
    Row(Modifier.padding(vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.width(60.dp)) {
            Text(if (isToday) "Today" else TimeText.weekdayShort(day.date, zone),
                style = style(17.sp, FontWeight.Bold, if (isToday) Gold else Color.White))
            Text(TimeText.monthDay(day.date, zone),
                style = style(11.sp, FontWeight.Medium, Color.White.copy(alpha = 0.6f)))
            day.confidence?.let { Spacer(Modifier.height(2.dp)); ConfidenceMark(it) }
        }
        Spacer(Modifier.width(6.dp))
        // The chance with the day's amount under it ("58%" over "1 mm"), so a likely but light day
        // reads as light at a glance. Same as iOS DailyRow.
        Column(Modifier.width(46.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            IconBadge(day.condition, true, 34.dp, heavy = (day.rainSum ?: 0.0) >= 12.0, mixed = day.isMixedPrecipitation)
            PrecipChance(day.precipitationProbability, day.precipitationKind, 11.sp, showsIcon = false)
            WeatherFormat.precipitationTotals(day.rainSum, day.snowfallSum, snowRange)?.let {
                Text(it.replace(", ", "\n"), style = style(10.sp, color = White82).copy(textAlign = androidx.compose.ui.text.style.TextAlign.Center),
                    maxLines = 2)
            }
        }
        Spacer(Modifier.width(6.dp))
        Row(Modifier.width(46.dp), horizontalArrangement = Arrangement.End, verticalAlignment = Alignment.CenterVertically) {
            if (normalTrend != null && normalTrend != 0) {
                Icon(if (normalTrend > 0) Icons.Filled.ArrowUpward else Icons.Filled.ArrowDownward, null,
                    tint = if (normalTrend > 0) Gold else ColdBlue, modifier = Modifier.size(12.dp))
            }
            Text(WeatherFormat.temperature(day.high), style = style(17.sp, FontWeight.SemiBold))
        }
        Spacer(Modifier.width(8.dp))
        TemperatureRangeBar(day.low, day.high, weekLow, weekHigh, current, Modifier.weight(1f))
        Spacer(Modifier.width(8.dp))
        Text(WeatherFormat.temperature(day.low), style = style(17.sp, FontWeight.Medium, White82), modifier = Modifier.width(36.dp))
    }
}

/** Morning, afternoon, evening and overnight. */
@Composable
private fun ActivityWindowsRow(windows: List<ActivityWindow>, zone: String, onSelect: (ActivityWindow) -> Unit) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        for (w in windows) {
            val ratingColor = when (w.rating) {
                ActivityRating.great -> rgb(0.30, 0.85, 0.45)
                ActivityRating.fair -> Gold
                ActivityRating.poor -> rgb(1.0, 0.62, 0.25)
            }
            Column(
                Modifier.weight(1f)
                    .clip(RoundedCornerShape(10.dp))
                    .background(Color.White.copy(alpha = 0.08f))
                    .clickable { onSelect(w) }
                    .padding(horizontal = 8.dp, vertical = 6.dp)
            ) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                    Text(w.kind.label, style = style(11.sp, FontWeight.SemiBold, Color.White), maxLines = 1)
                    Text(w.rating.label, style = style(10.sp, FontWeight.Bold, ratingColor), maxLines = 1)
                }
                Spacer(Modifier.height(2.dp))
                Text("${TimeText.hour(w.start, zone)}–${TimeText.hour(w.end, zone)}", style = style(13.sp, FontWeight.SemiBold, Color.White), maxLines = 1)
                Text(w.note, style = style(10.sp, color = Color.White.copy(alpha = 0.75f)), maxLines = 1)
            }
        }
    }
}

@Composable
private fun ActivityWindowsDetailDialog(
    initialKind: ActivityKind,
    windows: List<ActivityWindow>,
    forecast: Forecast,
    airQuality: AirQuality?,
    onDismiss: () -> Unit,
) {
    var selectedKind by remember { mutableStateOf(initialKind) }
    val active = windows.firstOrNull { it.kind == selectedKind } ?: windows.firstOrNull()
    val zone = forecast.timeZoneIdentifier
    androidx.compose.material3.AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = Color(0xFF1E293B),
        titleContentColor = Color.White,
        textContentColor = Color.White,
        title = { Text("Best windows", style = style(18.sp, FontWeight.Bold)) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    for (k in ActivityKind.entries) {
                        val isSel = k == selectedKind
                        Box(
                            Modifier.weight(1f)
                                .clip(RoundedCornerShape(8.dp))
                                .background(if (isSel) Gold else Color.White.copy(alpha = 0.1f))
                                .clickable { selectedKind = k }
                                .padding(vertical = 6.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(k.label, style = style(11.sp, FontWeight.SemiBold, if (isSel) Color.Black else Color.White), maxLines = 1)
                        }
                    }
                }
                if (active != null) {
                    Text("${TimeText.hour(active.start, zone)}–${TimeText.hour(active.end, zone)} · ${active.rating.label} (${active.score}/100)",
                        style = style(14.sp, FontWeight.Bold, Gold))
                    Text(active.note, style = style(12.sp, color = White82))
                }
                Text("How it's rated: Each daytime hour (6 am–10 pm) starts at 100 and subtracts penalties for rain/snow, wind gusts, feels-like temp, UV, and air quality. Great 75–100 · Fair 45–74 · Poor 0–44.",
                    style = style(11.sp, color = White82))
                for (h in forecast.hoursStartingNow(count = 12)) {
                    val (score, reason) = ActivityWindows.scoreHour(h, selectedKind, airQuality)
                    val r = ActivityWindows.rating(score)
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                        Text("${TimeText.hour(h.time, zone)} · Feels ${WeatherFormat.temperature(h.feelsLike ?: h.temperature)}${reason?.let { " ($it)" } ?: ""}",
                            style = style(11.sp, color = Color.White), modifier = Modifier.weight(1f))
                        Text("${r.label} ($score)", style = style(11.sp, FontWeight.SemiBold, Gold))
                    }
                }
            }
        },
        confirmButton = {
            androidx.compose.material3.TextButton(onClick = onDismiss) { Text("Done", color = Gold) }
        },
    )
}

@Composable
fun DayPartsRow(parts: List<DayPart>) {
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        for (p in parts) {
            Column(Modifier.weight(1f).clip(RoundedCornerShape(12.dp)).background(Color.White.copy(alpha = 0.08f)).padding(vertical = 8.dp),
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(p.kind.label, style = style(12.sp, FontWeight.Bold, Color.White.copy(alpha = 0.88f)), maxLines = 1)
                IconBadge(p.condition, p.isDay, 38.dp)
                Text(WeatherFormat.temperature(p.temperature), style = style(22.sp, FontWeight.Bold))
                p.feelsLike?.let { Text("Feels ${WeatherFormat.temperature(it)}", style = style(12.sp, FontWeight.SemiBold, Color.White.copy(alpha = 0.85f)), maxLines = 1) }
                PrecipChance(p.precipitationProbability, p.precipitationKind, 11.sp, showsIcon = true)
            }
        }
    }
}

/** Next two hours in 15-minute bars. */
@Composable
fun NextTwoHours(nowcast: Nowcast?, slots: List<PrecipitationSlot>, dryText: String? = null,
                 chips: List<NowcastChip> = emptyList(), zone: String = java.time.ZoneId.systemDefault().id,
                 modelList: NowcastSourceList? = null, stationList: NowcastSourceList? = null) {
    var openList by remember { mutableStateOf<NowcastSourceList?>(null) }
    fun listFor(source: String): NowcastSourceList? = when (source) {
        "Models" -> modelList
        "Stations" -> stationList
        else -> null
    }
    openList?.let { list -> NowcastSourceDialog(list) { openList = null } }
    // Dry, and every source agrees: one tappable line instead of the boxes (same as iOS).
    var expanded by remember { mutableStateOf(false) }
    if (nowcast == null && chips.all { it.agrees } && !expanded) {
        val agree = when (chips.size) {
            0 -> null
            1 -> "${chips[0].source} agrees"
            2 -> "${chips[0].source} and ${chips[1].source.lowercase()} agree"
            else -> "All ${chips.size} sources agree"
        }
        Row(
            Modifier.fillMaxWidth()
                .then(if (chips.isNotEmpty()) Modifier.clickable(onClickLabel = "Show what each source says") { expanded = true } else Modifier)
                .padding(vertical = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(Icons.Filled.CheckCircle, null, tint = Gold, modifier = Modifier.size(20.dp))
            Spacer(Modifier.width(10.dp))
            Column(Modifier.weight(1f)) {
                Text(dryText ?: "Dry for at least the next 2 hours", style = style(14.sp, FontWeight.SemiBold), maxLines = 2)
                agree?.let { Text(it, style = style(12.sp, color = Color.White.copy(alpha = 0.7f))) }
            }
            if (chips.isNotEmpty()) Icon(Icons.Filled.KeyboardArrowDown, null,
                tint = Color.White.copy(alpha = 0.55f), modifier = Modifier.size(18.dp))
        }
        return
    }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        val nowcastIcon = when (nowcast?.kind) {
            null -> Icons.Filled.CheckCircle
            Nowcast.Kind.snow -> Icons.Filled.AcUnit
            Nowcast.Kind.mixed -> Icons.Filled.Grain
            Nowcast.Kind.rain -> Icons.Filled.Umbrella
        }
        LabelLine(nowcastIcon, nowcast?.text ?: dryText ?: "Dry for at least the next 2 hours")
        // The clock time of the change: "Dry until about 10:45 am".
        val m = nowcast?.minutesUntilChange
        if (nowcast != null && m != null) {
            val t = TimeText.time(nowEpoch() + m * 60.0, zone)
            val line = when (nowcast.change) {
                is Nowcast.Change.Starting -> "Dry until about $t"
                // A dry break with more to come: "Dry from about 6:15 PM to 7:15 PM".
                is Nowcast.Change.Stopping -> nowcast.resumesInMinutes?.let { back ->
                    "Dry from about $t to ${TimeText.time(nowEpoch() + back * 60.0, zone)}"
                } ?: "${nowcast.kind.noun} ends around $t, then dry"
                is Nowcast.Change.Heavier -> "Heavier rain from about $t"
                Nowcast.Change.Continuing, Nowcast.Change.Now -> null
            }
            if (line != null) Text(line, style = style(13.sp, color = White82), modifier = Modifier.padding(start = 26.dp))
        }
        if (chips.isNotEmpty()) SourceChips(chips, opens = { listFor(it) != null }) { openList = listFor(it) }
        if (nowcast != null) NextTwoHoursBars(slots)
    }
}

/** What radar, the models, stations and reports each say; a gold dot marks those agreeing with the line above. */
@Composable
fun SourceChips(chips: List<NowcastChip>, opens: (String) -> Boolean = { false }, onTap: (String) -> Unit = {}) {
    chips.chunked(2).forEach { row ->
        Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            for (c in row) {
                val tappable = opens(c.source)
                Column(
                    Modifier.weight(1f).fillMaxHeight().clip(RoundedCornerShape(10.dp))
                        .then(if (tappable) Modifier.clickable(onClickLabel = "Show each ${if (c.source == "Models") "model" else "station"}") { onTap(c.source) } else Modifier)
                        .background(Color.White.copy(alpha = if (c.agrees) 0.10f else 0.05f))
                        .border(1.dp, if (c.agrees) Gold.copy(alpha = 0.45f) else Color.White.copy(alpha = 0.12f), RoundedCornerShape(10.dp))
                        .padding(horizontal = 9.dp, vertical = 7.dp),
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Box(Modifier.size(6.dp).clip(RoundedCornerShape(50)).background(if (c.agrees) Gold else Color.White.copy(alpha = 0.35f)))
                        Spacer(Modifier.width(5.dp))
                        Text(c.source, style = style(12.sp, FontWeight.SemiBold, Color.White.copy(alpha = 0.75f)),
                            modifier = Modifier.weight(1f, fill = tappable))
                        if (tappable) Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null,
                            tint = Color.White.copy(alpha = 0.55f), modifier = Modifier.size(14.dp))
                    }
                    Text(c.value, style = style(14.sp, FontWeight.Bold), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    c.detail?.let { Text(it, style = style(11.sp, color = Color.White.copy(alpha = 0.7f)), maxLines = 1, overflow = TextOverflow.Ellipsis) }
                }
            }
            if (row.size == 1) Spacer(Modifier.weight(1f))
        }
    }
}

/**
 * The list behind the Models or Stations box: each model's call for the next 2 hours, or each rain
 * gauge and station report, with the ones that differ or don't count marked. Same as iOS
 * `NowcastSourceSheet`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NowcastSourceDialog(list: NowcastSourceList, onDismiss: () -> Unit) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = Color(0xFF0F1421),
        contentColor = Color.White,
    ) {
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(list.title, style = style(18.sp, FontWeight.Bold), modifier = Modifier.weight(1f))
                Text("Done", style = style(16.sp, FontWeight.SemiBold, Gold), modifier = Modifier.clickable { onDismiss() }.padding(8.dp))
            }
            Text(list.summary, style = style(15.sp, FontWeight.SemiBold))
            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(Color.White.copy(alpha = 0.07f)).padding(horizontal = 12.dp)) {
                list.rows.forEachIndexed { i, row ->
                    if (i > 0) Box(Modifier.fillMaxWidth().height(1.dp).background(Color.White.copy(alpha = 0.12f)))
                    Row(Modifier.fillMaxWidth().padding(vertical = 10.dp).alpha(if (row.counted) 1f else 0.6f)) {
                        Box(Modifier.padding(top = 6.dp).size(7.dp).clip(RoundedCornerShape(50))
                            .background(if (row.agrees) Gold else Color.White.copy(alpha = 0.35f)))
                        Spacer(Modifier.width(10.dp))
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Row(verticalAlignment = Alignment.Top) {
                                Text(row.title, style = style(15.sp, FontWeight.SemiBold), modifier = Modifier.weight(1f))
                                Spacer(Modifier.width(8.dp))
                                Text(row.value, style = style(15.sp, FontWeight.Bold, if (row.wet) rgb(0.55, 0.8, 1.0) else Color.White))
                            }
                            row.detail?.let { Text(it, style = style(13.sp, color = Color.White.copy(alpha = 0.75f))) }
                            row.note?.let {
                                Text(it, style = style(13.sp, FontWeight.Medium,
                                    if (row.counted) Gold.copy(alpha = 0.9f) else Color.White.copy(alpha = 0.6f)))
                            }
                        }
                    }
                }
            }
            list.footnote?.let { Text(it, style = style(13.sp, color = Color.White.copy(alpha = 0.7f))) }
        }
    }
}

@Composable
private fun NextTwoHoursBars(slots: List<PrecipitationSlot>) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        val midEpoch = if (slots.size > 4) slots[slots.size / 2].time else nowEpoch() + 3600.0
        val endEpoch = (slots.lastOrNull()?.time?.plus(900.0)) ?: (nowEpoch() + 7200.0)
        fun tickLabel(epoch: Double): String {
            val zdt = java.time.Instant.ofEpochSecond(epoch.toLong()).atZone(java.time.ZoneId.systemDefault())
            val fmt = if (zdt.minute == 0) "h a" else "h:mm a"
            return java.time.format.DateTimeFormatter.ofPattern(fmt, java.util.Locale.US).format(zdt).lowercase()
        }
        Row(Modifier.fillMaxWidth().height(92.dp), verticalAlignment = Alignment.Bottom) {
            Column(Modifier.width(50.dp).fillMaxHeight().padding(end = 6.dp), horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.SpaceBetween) {
                Text("Heavy", style = style(10.sp, color = Color.White.copy(alpha = 0.62f)))
                Text("Moderate", style = style(10.sp, color = Color.White.copy(alpha = 0.62f)))
                Text("Light", style = style(10.sp, color = Color.White.copy(alpha = 0.62f)))
                Spacer(Modifier.height(10.dp))
            }
            Box(Modifier.weight(1f).fillMaxHeight(), contentAlignment = Alignment.BottomStart) {
                Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.SpaceBetween) {
                    Box(Modifier.fillMaxWidth().height(1.dp).background(Color.White.copy(alpha = 0.14f)))
                    Box(Modifier.fillMaxWidth().height(1.dp).background(Color.White.copy(alpha = 0.14f)))
                    Box(Modifier.fillMaxWidth().height(1.dp).background(Color.White.copy(alpha = 0.14f)))
                    Box(Modifier.fillMaxWidth().height(1.dp).background(Color.White.copy(alpha = 0.24f)))
                }
                Row(Modifier.fillMaxWidth().fillMaxHeight(), horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.Bottom) {
                    for (s in slots) {
                        val h = if (!s.isWet) 3.0 else 14 + 74 * s.intensity
                        val colour = when {
                            !s.isWet -> Color.White.copy(alpha = 0.25f)
                            s.kind == PrecipitationKind.snow -> Color.White
                            s.kind == PrecipitationKind.mixed -> rgb(0.78, 0.72, 1.0)
                            else -> rgb(0.45, 0.75, 1.0)
                        }
                        Box(Modifier.weight(1f).height(h.dp).clip(RoundedCornerShape(topStart = 5.dp, topEnd = 5.dp, bottomStart = 2.dp, bottomEnd = 2.dp)).background(colour))
                    }
                }
            }
        }
        Row(Modifier.fillMaxWidth().padding(start = 50.dp)) {
            Text("Now", style = style(11.sp, FontWeight.SemiBold, White82)); Spacer(Modifier.weight(1f))
            Text(tickLabel(midEpoch), style = style(11.sp, FontWeight.SemiBold, White82)); Spacer(Modifier.weight(1f))
            Text(tickLabel(endEpoch), style = style(11.sp, FontWeight.SemiBold, White82))
        }
        Row(Modifier.padding(start = 50.dp, top = 2.dp), horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
            Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.width(14.dp).height(6.dp).clip(RoundedCornerShape(50)).background(rgb(0.45, 0.75, 1.0)))
                Text("Rain", style = style(11.sp, color = Color.White.copy(alpha = 0.75f)))
            }
            Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.width(14.dp).height(6.dp).clip(RoundedCornerShape(50)).background(Color.White))
                Text("Snow", style = style(11.sp, color = Color.White.copy(alpha = 0.75f)))
            }
            Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.width(14.dp).height(6.dp).clip(RoundedCornerShape(50)).background(rgb(0.78, 0.72, 1.0)))
                Text("Mixed", style = style(11.sp, color = Color.White.copy(alpha = 0.75f)))
            }
        }
    }
}

private data class Tile(val kind: DetailKind, val title: String, val value: String, val icon: androidx.compose.ui.graphics.vector.ImageVector,
                        val note: String = "", val trend: Int? = null,
                        /** A small trend line under the note, and the index of now in it. */
                        val spark: Pair<List<Double>, Int>? = null)

/** Sun arc, moon and a grid of today's extra numbers. */
@Composable
fun TodayDetails(forecast: Forecast) {
    val zone = forecast.timeZoneIdentifier
    val now = forecast.current
    val hour = forecast.hour()
    val day = forecast.day()
    val tiles = mutableListOf<Tile>()
    val restOfToday = forecast.restOfTodayHours()
    // The next 24 hours as the hourly list shows them, starting with the Now card's numbers.
    val shown = forecast.hoursStartingNow(count = 24)
    fun line(v: (HourlyForecast) -> Double?): Pair<List<Double>, Int>? = shown.mapNotNull(v).takeIf { it.size >= 3 }?.let { it to 0 }
    tiles += Tile(DetailKind.feelsLike, "Feels like", WeatherFormat.temperature(now.feelsLike), Icons.Filled.Thermostat,
        feelsLikeNote(shown) { t -> TimeText.hour(t, zone) }, spark = line { it.feelsLike ?: it.temperature })
    (now.windSpeed ?: hour?.windSpeed)?.let { wind ->
        var text = WeatherFormat.wind(wind)
        WeatherFormat.compass(now.windDirection ?: hour?.windDirection)?.let { text = "$it $text" }
        val gusts = now.windGusts ?: hour?.windGusts
        var note = ""
        if (gusts != null) {
            note = "Gusts ${WeatherFormat.wind(gusts)}."
            if (gusts >= 40) note += " " + DetailNotes.gusts(gusts, null).trim()
        }
        tiles += Tile(DetailKind.wind, "Wind", text, Icons.Filled.Air, note, spark = line { it.windGusts ?: it.windSpeed })
    }
    val trend = forecast.pressureTrend()
    val change = forecast.pressureChange()
    WeatherFormat.pressure(now.pressure ?: hour?.pressure)?.let {
        val note = change?.let { c -> PressureTrend.label(c) + ". " + PressureTrend.from(c).advice } ?: trend?.note ?: ""
        tiles += Tile(DetailKind.pressure, "Pressure", it, Icons.Filled.Speed, note, trend?.direction, forecast.series(back = 12, ahead = 12) { h -> h.pressure })
    }
    (now.humidity ?: hour?.humidity)?.let {
        tiles += Tile(DetailKind.humidity, "Humidity", WeatherFormat.percent(it), Icons.Filled.WaterDrop, DetailNotes.humidity(hour?.dewPoint))
    }
    WeatherFormat.uvLevel(hour?.uvIndex)?.let {
        tiles += Tile(DetailKind.uv, "UV index", it, Icons.Filled.WbSunny, DetailNotes.uv(restOfToday) { t -> TimeText.hour(t, zone) })
    }
    hour?.visibility?.let { m ->
        val km = m / 1000
        WeatherFormat.distance(km)?.let { tiles += Tile(DetailKind.visibility, "Visibility", it, Icons.Filled.Visibility, DetailNotes.visibility(km)) }
    }
    val rise = day?.sunrise
    val set = day?.sunset
    if (rise != null && set != null) {
        val mins = ((set - rise) / 60).toInt()
        tiles += Tile(DetailKind.daylight, "Daylight", "${mins / 60} hr ${mins % 60} min", Icons.Filled.WbTwilight, "Sunset ${TimeText.time(set, zone)}.")
    }
    if (day != null && (day.rainSum != null || day.snowfallSum != null)) {
        val t = WeatherFormat.precipitationTotals(day.rainSum, day.snowfallSum) ?: "None"
        val weekTotals = forecast.precipitationTotals(7)
        val week = weekTotals?.let { WeatherFormat.precipitationTotals(it.first, it.second) ?: "none" }
        val r = day.rainSum ?: 0.0
        val s = day.snowfallSum ?: 0.0
        val icon = when {
            r > 0 && s > 0 -> Icons.Filled.Grain
            s > 0 -> Icons.Filled.AcUnit
            r > 0 -> Icons.Filled.WaterDrop
            weekTotals != null && weekTotals.first > 0 && weekTotals.second > 0 -> Icons.Filled.Grain
            weekTotals != null && weekTotals.second > 0 -> Icons.Filled.AcUnit
            weekTotals != null && weekTotals.first > 0 -> Icons.Filled.WaterDrop
            else -> Icons.Filled.Grain
        }
        tiles += Tile(DetailKind.precipitation, "Rain and snow today", t, icon, week?.let { "Next 7 days: $it." } ?: "")
    }

    // The tile whose page is open.
    var open by remember { mutableStateOf<Tile?>(null) }
    open?.let { t -> DetailPageDialog(forecast, t.kind, t.title, t.value, t.icon, t.note) { open = null } }

    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (rise != null && set != null) SunArc(rise, set, zone)
        MoonRow(zone)
        tiles.chunked(2).forEach { row ->
            Row(Modifier.height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                for (t in row) {
                    Column(Modifier.weight(1f).fillMaxHeight().clip(RoundedCornerShape(12.dp)).background(Color.White.copy(alpha = 0.08f))
                        .clickable(onClickLabel = "Show the next 24 hours and what the number means") { open = t }.padding(10.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Icon(t.icon, null, tint = White82, modifier = Modifier.size(14.dp))
                            Spacer(Modifier.width(4.dp))
                            Text(t.title, style = style(13.sp, FontWeight.Medium, White82), modifier = Modifier.weight(1f))
                            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = Color.White.copy(alpha = 0.45f),
                                modifier = Modifier.size(16.dp))
                        }
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(t.value, style = style(17.sp, FontWeight.SemiBold))
                            if (t.trend != null) {
                                Spacer(Modifier.width(4.dp))
                                Icon(when { t.trend > 0 -> Icons.Filled.ArrowUpward; t.trend < 0 -> Icons.Filled.ArrowDownward; else -> Icons.AutoMirrored.Filled.ArrowForward },
                                    null, tint = Gold, modifier = Modifier.size(14.dp))
                            }
                        }
                        if (t.note.isNotEmpty()) Text(t.note, style = style(12.sp, color = Color.White.copy(alpha = 0.8f)))
                        t.spark?.let { (values, nowIndex) ->
                            Spacer(Modifier.weight(1f))
                            Sparkline(values, nowIndex, Modifier.fillMaxWidth().height(26.dp).padding(top = 2.dp))
                        }
                    }
                }
                if (row.size == 1) Spacer(Modifier.weight(1f))
            }
        }
    }
}

/** A small trend line for a detail tile: gold ahead of now, fainter before it, a dot at now. */
@Composable
fun Sparkline(values: List<Double>, nowIndex: Int, modifier: Modifier = Modifier) {
    Canvas(modifier) {
        if (values.size < 2) return@Canvas
        val lo = values.min()
        val span = maxOf(values.max() - lo, 0.0001)
        val inset = 3.dp.toPx()
        fun point(i: Int) = Offset(
            inset + (size.width - 2 * inset) * i / (values.size - 1),
            (inset + (size.height - 2 * inset) * (1 - (values[i] - lo) / span)).toFloat(),
        )
        val fill = androidx.compose.ui.graphics.Path().apply {
            moveTo(point(0).x, point(0).y)
            for (i in 1 until values.size) lineTo(point(i).x, point(i).y)
            lineTo(point(values.size - 1).x, size.height)
            lineTo(point(0).x, size.height)
            close()
        }
        drawPath(fill, Brush.verticalGradient(listOf(Gold.copy(alpha = 0.28f), Gold.copy(alpha = 0f))))
        val split = nowIndex.coerceIn(0, values.size - 1)
        for (i in 1 until values.size) {
            val past = i <= split
            drawLine(if (past) Color.White.copy(alpha = 0.45f) else Gold, point(i - 1), point(i),
                strokeWidth = if (past) 1.5.dp.toPx() else 2.dp.toPx(), cap = StrokeCap.Round)
        }
        drawCircle(Color.White, 3.5.dp.toPx(), point(split))
    }
}

/** The sun's path from sunrise to sunset, with the sun where it is now. */
@Composable
fun SunArc(sunrise: Epoch, sunset: Epoch, zone: String) {
    val now = nowEpoch()
    val span = sunset - sunrise
    val t = if (span > 0) min(max((now - sunrise) / span, 0.0), 1.0) else 0.0
    val up = now >= sunrise && now < sunset
    fun duration(s: Double): String {
        val m = max((s / 60).toInt(), 1)
        return if (m < 60) "$m min" else if (m % 60 == 0) "${m / 60} hr" else "${m / 60} hr ${m % 60} min"
    }
    val caption = when {
        now < sunrise -> "Sunrise in ${duration(sunrise - now)}"
        now < sunset -> "Sunset in ${duration(sunset - now)}"
        else -> "The sun has set"
    }
    Column(Modifier.clip(RoundedCornerShape(12.dp)).background(Color.White.copy(alpha = 0.08f)).padding(10.dp)) {
        Canvas(Modifier.fillMaxWidth().height(86.dp)) {
            val base = size.height - 8.dp.toPx()
            val w = size.width - 24.dp.toPx()
            val h = base - 14.dp.toPx()
            fun point(p: Double) = Offset((12.dp.toPx() + p * w).toFloat(), (base - sin(p * PI) * h).toFloat())
            val arc = androidx.compose.ui.graphics.Path().apply {
                val p0 = point(0.0); moveTo(p0.x, p0.y)
                for (i in 1..60) { val p = point(i / 60.0); lineTo(p.x, p.y) }
            }
            drawPath(arc, Color.White.copy(alpha = 0.45f), style = Stroke(2.dp.toPx(), cap = StrokeCap.Round,
                pathEffect = PathEffect.dashPathEffect(floatArrayOf(3.dp.toPx(), 5.dp.toPx()))))
            if (t > 0) {
                val done = androidx.compose.ui.graphics.Path().apply {
                    val p0 = point(0.0); moveTo(p0.x, p0.y)
                    val steps = max((t * 60).toInt(), 1)
                    for (i in 1..steps) { val p = point(t * i / steps); lineTo(p.x, p.y) }
                }
                drawPath(done, Gold, style = Stroke(3.dp.toPx(), cap = StrokeCap.Round))
            }
            drawLine(Color.White.copy(alpha = 0.5f), Offset(0f, base), Offset(size.width, base), 1.dp.toPx())
            val sun = point(t)
            val r = 9.dp.toPx()
            if (up) {
                drawCircle(Gold.copy(alpha = 0.25f), 2 * r, sun)
                drawCircle(Gold, r, sun)
            } else drawCircle(Color.White.copy(alpha = 0.35f), r, sun)
        }
        Spacer(Modifier.height(6.dp))
        Row(verticalAlignment = Alignment.Bottom) {
            Column {
                Text("Sunrise", style = style(13.sp, FontWeight.Medium, White82))
                Text(TimeText.time(sunrise, zone), style = style(17.sp, FontWeight.SemiBold))
            }
            Text(caption, style = style(13.sp, FontWeight.SemiBold, Gold), modifier = Modifier.weight(1f),
                textAlign = androidx.compose.ui.text.style.TextAlign.Center)
            Column(horizontalAlignment = Alignment.End) {
                Text("Sunset", style = style(13.sp, FontWeight.Medium, White82))
                Text(TimeText.time(sunset, zone), style = style(17.sp, FontWeight.SemiBold))
            }
        }
    }
}

/** Tonight's moon: phase, name, how much is lit and the next full moon. */
@Composable
fun MoonRow(zone: String) {
    val moon = MoonPhase(nowEpoch())
    val full = moon.nextFullMoon(nowEpoch())
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(Color.White.copy(alpha = 0.08f)).padding(10.dp),
        verticalAlignment = Alignment.CenterVertically) {
        MoonGlyph(moon.illumination, moon.age < MoonPhase.synodicMonth / 2)
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text(moon.name, style = style(17.sp, FontWeight.SemiBold))
            Text("${(moon.illumination * 100).rndInt()}% lit", style = style(13.sp, color = White82))
        }
        Column(horizontalAlignment = Alignment.End) {
            Text("Full moon", style = style(13.sp, FontWeight.Medium, White82))
            Text(TimeText.format(full, zone, "EEE, MMM d"), style = style(17.sp, FontWeight.SemiBold))
        }
    }
}

/** The lit part of the moon: waxing lights the right side, waning the left. */
@Composable
fun MoonGlyph(illumination: Double, waxing: Boolean) {
    Canvas(Modifier.size(28.dp)) {
        val r = size.minDimension / 2
        val c = center
        drawCircle(Color.White.copy(alpha = 0.2f), r, c)
        val path = androidx.compose.ui.graphics.Path()
        val k = (1 - 2 * illumination).toFloat() // terminator ellipse x-radius factor
        val steps = 40
        val side = if (waxing) 1f else -1f
        for (i in 0..steps) {
            val a = -PI / 2 + PI * i / steps
            val x = c.x + side * r * kotlin.math.cos(a).toFloat()
            val y = c.y + r * kotlin.math.sin(a).toFloat()
            if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
        }
        for (i in steps downTo 0) {
            val a = -PI / 2 + PI * i / steps
            val x = c.x + side * k * r * kotlin.math.cos(a).toFloat()
            val y = c.y + r * kotlin.math.sin(a).toFloat()
            path.lineTo(x, y)
        }
        path.close()
        drawPath(path, Color.White)
    }
}

@Composable
private fun CompareColumn(
    modifier: Modifier,
    name: String,
    temp: Double,
    condition: WeatherCondition,
    isDay: Boolean,
    pop: Double?,
) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(name, style = style(12.sp, color = White82), maxLines = 1, overflow = TextOverflow.Ellipsis)
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            ConditionIcon(condition, isDay, 22.dp)
            Text(WeatherFormat.temperature(temp), style = style(16.sp, FontWeight.SemiBold))
            if (pop != null && pop >= 10.0) {
                Box(
                    Modifier
                        .clip(RoundedCornerShape(50))
                        .background(Color(0xFF38BDF8).copy(alpha = 0.22f))
                        .padding(horizontal = 6.dp, vertical = 2.dp),
                ) {
                    Text("${kotlin.math.round(pop).toInt()}%", style = style(11.sp, FontWeight.SemiBold, Color(0xFF7DD3FC)))
                }
            }
        }
    }
}

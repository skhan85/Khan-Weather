package com.khanweather.app

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.khanweather.core.*

private val Warm = Color(0.95f, 0.45f, 0.30f, 0.45f)
private val Cold = Color(0.30f, 0.60f, 1.0f, 0.45f)
private val WeekdayLetters = listOf("S", "M", "T", "W", "T", "F", "S")

/**
 * The month at a glance: each forecast day's high and low, tinted warm or cold against the usual
 * high for the date, and the usual high and low for days the forecast doesn't reach yet.
 */
@Composable
fun MonthScreen(forecast: Forecast, normals: ClimateNormals?) {
    var monthOffset by remember { mutableIntStateOf(0) }
    val month = remember(forecast, normals, monthOffset) { forecast.monthCalendar(normals, monthOffset) }
    Column(Modifier.verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.AutoMirrored.Filled.KeyboardArrowLeft, "Previous month",
                tint = Color.White.copy(alpha = if (monthOffset == 0) 0.3f else 1f),
                modifier = Modifier.size(32.dp).clickable(enabled = monthOffset > 0) { monthOffset -= 1 })
            Text(month.title, style = style(20.sp, FontWeight.Bold), modifier = Modifier.weight(1f),
                textAlign = androidx.compose.ui.text.style.TextAlign.Center)
            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, "Next month",
                tint = Color.White.copy(alpha = if (monthOffset == 1) 0.3f else 1f),
                modifier = Modifier.size(32.dp).clickable(enabled = monthOffset < 1) { monthOffset += 1 })
        }
        month.summary?.let { Text(it, style = style(15.sp, FontWeight.SemiBold)) }

        Column(Modifier.clip(RoundedCornerShape(18.dp)).background(Color.Black.copy(alpha = 0.22f)).padding(8.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                for (letter in WeekdayLetters) {
                    Text(letter, style = style(12.sp, FontWeight.Bold, Color.White.copy(alpha = 0.6f)),
                        modifier = Modifier.weight(1f), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                }
            }
            val cells: List<MonthCalendar.Day?> = List(month.leadingBlanks) { null } + month.days
            for (week in cells.chunked(7)) {
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    for (i in 0 until 7) {
                        val day = week.getOrNull(i)
                        Box(Modifier.weight(1f)) { if (day != null) MonthDayCell(day) }
                    }
                }
            }
        }

        Legend(Warm, "Forecast high at least 2° warmer than usual")
        Legend(Cold, "Forecast high at least 2° colder than usual")
        Text("Days past the 14-day forecast show the usual high and low for the date, the 1991–2020 average.",
            style = style(12.sp, color = Color.White.copy(alpha = 0.8f)))
    }
}

@Composable
private fun Legend(color: Color, text: String) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(14.dp).clip(RoundedCornerShape(3.dp)).background(color))
        Spacer(Modifier.width(8.dp))
        Text(text, style = style(12.sp))
    }
}

/** One day: the date, then the forecast icon, high and low, or the usual high and low in grey. */
@Composable
private fun MonthDayCell(day: MonthCalendar.Day) {
    val fill = when (day.trend) {
        1 -> Warm
        -1 -> Cold
        0 -> Color.White.copy(alpha = 0.10f)
        else -> Color.White.copy(alpha = 0.04f)
    }
    val shape = RoundedCornerShape(8.dp)
    var m = Modifier.fillMaxWidth().heightIn(min = 74.dp).clip(shape).background(fill)
    if (day.isToday) m = m.border(1.5.dp, Gold, shape)
    Column(m.padding(vertical = 4.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text("${day.dayOfMonth}", style = style(12.sp, if (day.isToday) FontWeight.ExtraBold else FontWeight.SemiBold,
            if (day.isToday) Gold else Color.White.copy(alpha = if (day.isPast) 0.45f else 0.9f)))
        val f = day.forecast
        val hi = day.normalHigh
        val lo = day.normalLow
        if (f != null) {
            IconBadge(f.condition, true, 20.dp)
            Text(WeatherFormat.temperature(f.high), style = style(12.sp, FontWeight.Bold))
            Text(WeatherFormat.temperature(f.low), style = style(11.sp, color = Color.White.copy(alpha = 0.75f)))
        } else if (hi != null && lo != null) {
            Column(Modifier.alpha(if (day.isPast) 0.35f else 0.55f), horizontalAlignment = Alignment.CenterHorizontally) {
                Spacer(Modifier.height(20.dp))
                Text(WeatherFormat.temperature(hi), style = style(11.sp))
                Text(WeatherFormat.temperature(lo), style = style(11.sp))
            }
        }
    }
}

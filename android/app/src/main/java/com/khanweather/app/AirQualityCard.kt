package com.khanweather.app

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Air
import androidx.compose.material.icons.filled.DirectionsCar
import androidx.compose.material.icons.filled.Eco
import androidx.compose.material.icons.filled.Hiking
import androidx.compose.material.icons.filled.WbSunny
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.khanweather.core.AQICategory
import com.khanweather.core.AirQuality
import com.khanweather.core.OutdoorWellbeing
import com.khanweather.core.WeatherFormat
import com.khanweather.core.Pollen
import com.khanweather.core.rndInt
import kotlin.math.max
import kotlin.math.min

fun aqiColor(c: AQICategory): Color = when (c) {
    AQICategory.good -> rgb(0.36, 0.84, 0.45)
    AQICategory.moderate -> rgb(1.0, 0.86, 0.30)
    AQICategory.sensitive -> rgb(1.0, 0.60, 0.25)
    AQICategory.unhealthy -> rgb(0.96, 0.32, 0.32)
    AQICategory.veryUnhealthy -> rgb(0.66, 0.40, 0.86)
    AQICategory.hazardous -> rgb(0.62, 0.20, 0.30)
}

/**
 * The main screen's outdoor wellbeing card: one line on how it is to be outside, then air quality
 * (Canada's AQHI or the US AQI, pollutants, pollen) and the sun (UV now, today's peak, when to cover up).
 */
@Composable
fun OutdoorWellbeingCard(air: AirQuality?, uvNow: Double?, uvPeak: Double?, uvNote: String) {
    val hasAir = air != null && (air.aqhi != null || air.usAQI != null)
    val hasUv = uvNow != null || uvPeak != null
    Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
        OutdoorWellbeing.headline(air?.aqhi, air?.usAQI, uvPeak)?.let { headline ->
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Icon(Icons.Filled.Hiking, null, tint = Color.White, modifier = Modifier.size(20.dp))
                Text(headline, style = style(17.sp, FontWeight.SemiBold))
            }
        }
        if (air != null && hasAir) AirSection(air)
        if (hasUv) SunSection(uvNow, uvPeak, uvNote)
        val uv = if (hasUv) " UV via Open-Meteo." else ""
        Text(
            when {
                !hasAir -> "UV via Open-Meteo."
                air?.aqhi != null -> "AQHI via Environment Canada. Pollutants via Open-Meteo (Copernicus CAMS), in µg/m³.$uv"
                air?.hasPollenData == true -> "US AQI and pollen via Open-Meteo (Copernicus CAMS), in µg/m³.$uv"
                else -> "US AQI via Open-Meteo (Copernicus CAMS), in µg/m³.$uv Regional pollen data is currently available in Europe."
            },
            style = style(11.sp, color = Color.White.copy(alpha = 0.7f)),
        )
    }
}

/** UV now, today's peak when it's still to come, and when to wear sunscreen. */
@Composable
private fun SunSection(uvNow: Double?, uvPeak: Double?, note: String) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Icon(Icons.Filled.WbSunny, null, tint = White82, modifier = Modifier.size(14.dp))
            Text("Sun", style = style(13.sp, FontWeight.SemiBold, White82))
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            WeatherFormat.uvLevel(uvNow)?.let { FactChip("UV now $it", Icons.Filled.WbSunny) }
            if (uvPeak != null && uvPeak.rndInt() > (uvNow?.rndInt() ?: -1)) {
                WeatherFormat.uvLevel(uvPeak)?.let { FactChip("Peak $it", Icons.Filled.WbSunny) }
            }
        }
        Text(note, style = style(15.sp, color = Color.White.copy(alpha = 0.9f)))
    }
}

/** Air quality: AQI (or Canada's AQHI) in a round badge, a colour scale, advice, pollutants and pollen. */
@Composable
private fun AirSection(air: AirQuality) {
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        val aqhi = air.aqhi
        val aqhiCat = air.aqhiCategory
        val aqi = air.usAQI
        val cat = air.category
        if (aqhi != null && aqhiCat != null) {
            val display = if (aqhi > 10) "10+" else "${aqhi.rndInt()}"
            Row(verticalAlignment = Alignment.CenterVertically) {
                Ring(display, aqiColor(aqhiCat))
                Spacer(Modifier.width(14.dp))
                Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(air.aqhiRiskLabel ?: "", style = style(17.sp, FontWeight.SemiBold))
                    Text("AQHI" + (air.aqhiStation?.let { " · $it" } ?: ""), style = style(13.sp, color = White82))
                    air.aqhiTodayMax?.let { peak ->
                        if (peak.rndInt() > aqhi.rndInt()) Text("Up to ${if (peak > 10) "10+" else "${peak.rndInt()}"} later", style = style(13.sp, color = White82))
                    }
                }
            }
            Canvas(Modifier.fillMaxWidth().height(8.dp)) {
                val bands = listOf(AQICategory.good to 3.5, AQICategory.moderate to 6.5, AQICategory.unhealthy to 10.5, AQICategory.veryUnhealthy to 11.0)
                fun frac(v: Double) = min(max((v - 1) / 10, 0.0), 1.0).toFloat()
                var start = 1.0
                for ((c, end) in bands) {
                    val x0 = frac(start) * size.width
                    val w = max(0f, (frac(end) - frac(start)) * size.width - 2.dp.toPx())
                    drawRoundRect(aqiColor(c), Offset(x0, 0f), Size(w, size.height), CornerRadius(size.height / 2))
                    start = end
                }
                marker(frac(min(aqhi, 11.0)) * size.width)
            }
            Text(aqhiCat.advice, style = style(15.sp, color = Color.White.copy(alpha = 0.9f)))
        } else if (aqi != null && cat != null) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Ring("${aqi.rndInt()}", aqiColor(cat))
                Spacer(Modifier.width(14.dp))
                Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(cat.label, style = style(17.sp, FontWeight.SemiBold))
                    air.todayMaxAQI?.let { peak ->
                        if (peak.rndInt() > aqi.rndInt() + 4) Text("Up to ${peak.rndInt()} later today", style = style(13.sp, color = White82))
                    }
                }
            }
            Canvas(Modifier.fillMaxWidth().height(8.dp)) {
                val stops = arrayOf(0f to aqiColor(AQICategory.good), 0.15f to aqiColor(AQICategory.good),
                    0.25f to aqiColor(AQICategory.moderate), 0.42f to aqiColor(AQICategory.sensitive),
                    0.58f to aqiColor(AQICategory.unhealthy), 0.8f to aqiColor(AQICategory.veryUnhealthy), 1f to aqiColor(AQICategory.hazardous))
                drawRoundRect(Brush.horizontalGradient(*stops), cornerRadius = CornerRadius(size.height / 2))
                marker((min(max(aqi / 300, 0.0), 1.0) * size.width).toFloat())
            }
            Text(cat.advice, style = style(15.sp, color = Color.White.copy(alpha = 0.9f)))
        }
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            air.pm25?.let { FactChip("PM2.5 ${it.rndInt()}", Icons.Filled.Air) }
            air.pm10?.let { FactChip("PM10 ${it.rndInt()}", Icons.Filled.Air) }
            air.ozone?.let { FactChip("Ozone ${it.rndInt()}", Icons.Filled.WbSunny) }
            air.nitrogenDioxide?.let { FactChip("NO₂ ${it.rndInt()}", Icons.Filled.DirectionsCar) }
        }
        if (air.pollen.isNotEmpty()) {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Icon(Icons.Filled.Eco, null, tint = White82, modifier = Modifier.size(14.dp))
                    Text("Pollen", style = style(13.sp, FontWeight.SemiBold, White82))
                }
                for (p in air.pollen.take(4)) {
                    Row(
                        Modifier.fillMaxWidth().semantics(mergeDescendants = true) {
                            contentDescription = "${p.kind.label} pollen ${p.level.label}"
                        },
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(p.kind.label, style = style(15.sp), modifier = Modifier.weight(1f))
                        PollenDots(p.level)
                        Spacer(Modifier.width(8.dp))
                        Text(p.level.label, style = style(14.sp, FontWeight.SemiBold), modifier = Modifier.width(76.dp))
                    }
                }
            }
        } else if (air.hasPollenData) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(Icons.Filled.Eco, null, tint = White82, modifier = Modifier.size(14.dp))
                Text("No pollen in the air today", style = style(13.sp, color = White82))
            }
        }
    }
}

@Composable
private fun PollenDots(level: Pollen.Level) {
    val active = when (level) {
        Pollen.Level.low -> 1
        Pollen.Level.moderate -> 2
        Pollen.Level.high -> 3
        Pollen.Level.veryHigh -> 4
    }
    val tint = when (level) {
        Pollen.Level.low -> aqiColor(AQICategory.good)
        Pollen.Level.moderate -> aqiColor(AQICategory.moderate)
        Pollen.Level.high -> aqiColor(AQICategory.sensitive)
        Pollen.Level.veryHigh -> aqiColor(AQICategory.unhealthy)
    }
    Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        repeat(4) { i ->
            Box(Modifier.size(7.dp).clip(CircleShape).background(if (i < active) tint else Color.White.copy(alpha = 0.2f)))
        }
    }
}

@Composable
private fun Ring(text: String, colour: Color) {
    Box(Modifier.size(58.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.14f)).border(4.dp, colour, CircleShape),
        contentAlignment = Alignment.Center) {
        Text(text, style = style(22.sp, FontWeight.Bold))
    }
}

private fun androidx.compose.ui.graphics.drawscope.DrawScope.marker(x: Float) {
    val r = (size.height + 4.dp.toPx()) / 2
    drawCircle(Color.White, r, Offset(x, size.height / 2))
    drawCircle(Color.Black.copy(alpha = 0.35f), r, Offset(x, size.height / 2), style = Stroke(1.5.dp.toPx()))
}

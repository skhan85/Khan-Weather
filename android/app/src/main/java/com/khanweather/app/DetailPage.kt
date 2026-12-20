package com.khanweather.app

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.khanweather.core.*

/** Colour for a scale row's tone: green fine, yellow mild, orange take care, red serious, purple extreme. */
fun scaleToneColor(tone: Int): Color = when {
    tone < 1 -> rgb(0.35, 0.80, 0.45)
    tone == 1 -> rgb(0.98, 0.82, 0.25)
    tone == 2 -> rgb(1.00, 0.60, 0.20)
    tone == 3 -> rgb(0.95, 0.32, 0.32)
    else -> rgb(0.72, 0.47, 0.97)
}

/**
 * The page a detail tile opens: the tile's number and note, the next 24 hours on a chart, a few facts
 * and the scale the number is judged on. Same as iOS `DetailPageSheet`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DetailPageDialog(forecast: Forecast, kind: DetailKind, title: String, value: String, icon: ImageVector,
                     note: String, onDismiss: () -> Unit) {
    val zone = forecast.timeZoneIdentifier
    val page = forecast.detailPage(kind, hourText = { TimeText.hour(it, zone) }, timeText = { TimeText.time(it, zone) })
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = Color(0xFF0F1421),
        contentColor = Color.White,
    ) {
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(title, style = style(18.sp, FontWeight.Bold), modifier = Modifier.weight(1f))
                Text("Done", style = style(16.sp, FontWeight.SemiBold, Gold), modifier = Modifier.clickable { onDismiss() }.padding(8.dp))
            }
            // The tile's number, how it rates and its note.
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(icon, null, tint = Gold, modifier = Modifier.size(36.dp))
                Spacer(Modifier.width(14.dp))
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(value, style = style(32.sp, FontWeight.Bold), maxLines = 1)
                    page.currentBand?.let { i ->
                        Text(page.scale[i].label, style = style(16.sp, FontWeight.SemiBold, scaleToneColor(page.scale[i].tone)))
                    }
                    if (note.isNotEmpty()) Text(note, style = style(14.sp, color = Color.White.copy(alpha = 0.8f)))
                }
            }
            page.chart?.let { chart -> DetailCard(chart.title) { DetailChartView(kind, chart, zone) } }
            if (page.facts.isNotEmpty()) {
                DetailCard(null) {
                    page.facts.forEachIndexed { i, fact ->
                        if (i > 0) Box(Modifier.fillMaxWidth().height(1.dp).background(Color.White.copy(alpha = 0.12f)))
                        Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), verticalAlignment = Alignment.Top) {
                            Text(fact.label, style = style(14.sp, color = Color.White.copy(alpha = 0.75f)))
                            Spacer(Modifier.width(12.dp))
                            Text(fact.value, style = style(14.sp, FontWeight.SemiBold).copy(textAlign = TextAlign.End),
                                modifier = Modifier.weight(1f))
                        }
                    }
                }
            }
            if (page.scale.isNotEmpty()) {
                DetailCard(DetailScale.title(kind)) {
                    page.scale.forEachIndexed { i, band ->
                        val isNow = i == page.currentBand
                        Row(
                            Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp))
                                .background(if (isNow) Color.White.copy(alpha = 0.1f) else Color.Transparent)
                                .padding(horizontal = 8.dp, vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Box(Modifier.size(10.dp).clip(RoundedCornerShape(50)).background(scaleToneColor(band.tone)))
                            Spacer(Modifier.width(10.dp))
                            Text(band.label, style = style(14.sp, if (isNow) FontWeight.Bold else FontWeight.Normal),
                                modifier = Modifier.weight(1f))
                            Text(DetailScale.rangeText(kind, band),
                                style = style(14.sp, color = Color.White.copy(alpha = if (isNow) 0.95f else 0.65f)))
                        }
                    }
                    page.footnote?.let {
                        Text(it, style = style(12.sp, color = Color.White.copy(alpha = 0.65f)), modifier = Modifier.padding(top = 2.dp))
                    }
                }
            }
        }
    }
}

@Composable
private fun DetailCard(heading: String?, content: @Composable ColumnScope.() -> Unit) {
    Column(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(Color.White.copy(alpha = 0.07f)).padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        heading?.let { Text(it.uppercase(), style = style(12.sp, FontWeight.SemiBold, Color.White.copy(alpha = 0.6f))) }
        content()
    }
}

/**
 * The detail page's chart: a gold line over a soft fill (bars for rain), gusts as a dashed line, a dot
 * at now, hour labels every 6 hours in the place's time zone and the low and high on the right.
 */
@Composable
private fun DetailChartView(kind: DetailKind, chart: DetailChart, zone: String) {
    val values = chart.values
    val all = values + (chart.secondary ?: emptyList())
    val lo = if (chart.bars) 0.0 else all.min()
    val hi = maxOf(all.max(), lo + if (chart.bars) 1.0 else 0.5)
    val pad = (hi - lo) * 0.12
    val bottom = lo - if (chart.bars) 0.0 else pad
    val top = hi + pad
    /** "−8°", "13", "1021" with the unit dropped, since the page's number shows it. */
    fun short(v: Double): String {
        val text = DetailScale.valueText(kind, v)
        val space = text.lastIndexOf(' ')
        return if (kind == DetailKind.feelsLike || kind == DetailKind.humidity || space < 0) text else text.substring(0, space)
    }
    val blue = rgb(0.45, 0.75, 1.0)
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(Modifier.fillMaxWidth().height(170.dp)) {
            Canvas(Modifier.weight(1f).fillMaxHeight()) {
                val n = values.size
                val step = size.width / n
                fun x(i: Int) = step * (i + 0.5f)
                fun y(v: Double) = (size.height * (1 - (v - bottom) / (top - bottom))).toFloat()
                // Grid lines at the low and high, and every 6 hours.
                for (v in listOf(lo, hi)) {
                    drawLine(Color.White.copy(alpha = 0.12f), Offset(0f, y(v)), Offset(size.width, y(v)), 1.dp.toPx())
                }
                for (i in 0 until n step 6) {
                    drawLine(Color.White.copy(alpha = 0.12f), Offset(x(i), 0f), Offset(x(i), size.height), 1.dp.toPx())
                }
                if (chart.bars) {
                    val w = minOf(step * 0.7f, 7.dp.toPx())
                    values.forEachIndexed { i, v ->
                        if (v > 0) drawRect(blue, Offset(x(i) - w / 2, y(v)), androidx.compose.ui.geometry.Size(w, y(bottom) - y(v)))
                    }
                } else {
                    val line = Path().apply {
                        moveTo(x(0), y(values[0]))
                        for (i in 1 until n) lineTo(x(i), y(values[i]))
                    }
                    val fill = Path().apply {
                        addPath(line)
                        lineTo(x(n - 1), size.height)
                        lineTo(x(0), size.height)
                        close()
                    }
                    drawPath(fill, Brush.verticalGradient(listOf(Gold.copy(alpha = 0.32f), Gold.copy(alpha = 0f))))
                    drawPath(line, Gold, style = Stroke(2.5.dp.toPx(), cap = StrokeCap.Round))
                }
                chart.secondary?.let { gusts ->
                    val g = Path().apply {
                        moveTo(x(0), y(gusts[0]))
                        for (i in 1 until gusts.size) lineTo(x(i), y(gusts[i]))
                    }
                    drawPath(g, Color.White.copy(alpha = 0.6f),
                        style = Stroke(1.5.dp.toPx(), cap = StrokeCap.Round, pathEffect = PathEffect.dashPathEffect(floatArrayOf(12f, 9f))))
                }
                if (!chart.bars && chart.nowIndex in values.indices) {
                    drawCircle(Color.White, 4.dp.toPx(), Offset(x(chart.nowIndex), y(values[chart.nowIndex])))
                }
            }
            // The low and high, lined up with their grid lines.
            BoxWithConstraints(Modifier.width(48.dp).fillMaxHeight()) {
                val h = maxHeight
                for (v in listOf(hi, lo)) {
                    val frac = (1 - (v - bottom) / (top - bottom)).toFloat()
                    Text(short(v), style = style(11.sp, color = Color.White.copy(alpha = 0.7f)),
                        modifier = Modifier.padding(start = 6.dp).offset(y = h * frac - 8.dp))
                }
            }
        }
        // Hour labels every 6 hours, under their grid lines.
        BoxWithConstraints(Modifier.fillMaxWidth().padding(end = 48.dp).height(16.dp)) {
            val step = maxWidth / values.size
            for (i in values.indices step 6) {
                val label = if (i == chart.nowIndex) "Now" else TimeText.hour(chart.times[i], zone)
                Text(label, style = style(11.sp, color = Color.White.copy(alpha = 0.7f)),
                    modifier = Modifier.offset(x = maxOf(step * (i + 0.5f) - 14.dp, 0.dp)))
            }
        }
        if (chart.secondary != null && chart.secondaryLabel != null) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.width(16.dp).height(2.dp).background(Gold))
                Spacer(Modifier.width(5.dp))
                Text("Wind", style = style(12.sp, color = Color.White.copy(alpha = 0.7f)))
                Spacer(Modifier.width(14.dp))
                Box(Modifier.width(16.dp).height(2.dp).background(Color.White.copy(alpha = 0.6f)))
                Spacer(Modifier.width(5.dp))
                Text(chart.secondaryLabel!!, style = style(12.sp, color = Color.White.copy(alpha = 0.7f)))
            }
        }
    }
}

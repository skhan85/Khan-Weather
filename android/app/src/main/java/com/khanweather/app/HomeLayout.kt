package com.khanweather.app

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties

/**
 * The cards under the Now card, which each person can reorder or hide ("Customize weather
 * screen"). Saved on this device. Same cards and keys as iOS `HomeCard`.
 */
enum class HomeCard(val title: String, val icon: ImageVector) {
    nextTwoHours("Next 2 hours", Icons.Filled.Umbrella),
    todayTonight("Today and tonight", Icons.Filled.WbTwilight),
    hourly("Hourly forecast", Icons.Filled.Schedule),
    weekend("Weekend forecast", Icons.Filled.WbSunny),
    daily("14-day forecast", Icons.Filled.CalendarMonth),
    // Same default order as the iPhone app.
    radar("Radar", Icons.Filled.Radar),
    details("Today's details", Icons.Filled.WbSunny),
    airQuality("Outdoor wellbeing", Icons.Filled.Hiking);

    val leftColumn: Boolean
        get() = this == nextTwoHours || this == todayTonight || this == hourly || this == radar

    companion object {
        /** The saved order, then any card not in it (new since it was saved) in its usual order. */
        fun order(stored: String): List<HomeCard> {
            val cards = stored.split(",").mapNotNull { n -> entries.firstOrNull { it.name == n } }.distinct().toMutableList()
            cards += entries.filter { it !in cards }
            return cards
        }

        fun hidden(stored: String): Set<HomeCard> = stored.split(",").mapNotNull { n -> entries.firstOrNull { it.name == n } }.toSet()
    }
}

/** "Customize weather screen": arrows to reorder, switches to hide. */
@Composable
fun CustomizeHomeDialog(order: List<HomeCard>, isShown: (HomeCard) -> Boolean,
                        onOrder: (List<HomeCard>) -> Unit, onShown: (HomeCard, Boolean) -> Unit,
                        onReset: () -> Unit, onDismiss: () -> Unit) {
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(
            Modifier.padding(16.dp).fillMaxWidth().clip(RoundedCornerShape(20.dp))
                .background(Color(0xFF1C2433)).padding(16.dp).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Customize weather screen", style = style(18.sp, FontWeight.Bold), modifier = Modifier.weight(1f))
                Text("Done", style = style(16.sp, FontWeight.SemiBold, Gold), modifier = Modifier.clickable { onDismiss() }.padding(8.dp))
            }
            Text("Move cards up or down, switch off to hide. The Now card stays on top. Saved on this phone only.",
                style = style(13.sp, color = White82))
            order.forEachIndexed { i, card ->
                Row(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(Color.White.copy(alpha = 0.08f))
                        .padding(start = 12.dp, end = 4.dp, top = 2.dp, bottom = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(card.icon, null, tint = Gold, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(10.dp))
                    Text(card.title, style = style(15.sp, FontWeight.Medium), modifier = Modifier.weight(1f))
                    IconButton(onClick = { if (i > 0) onOrder(order.toMutableList().also { it.add(i - 1, it.removeAt(i)) }) }, enabled = i > 0) {
                        Icon(Icons.Filled.KeyboardArrowUp, "Move ${card.title} up", tint = if (i > 0) Color.White else Color.White.copy(alpha = 0.25f))
                    }
                    IconButton(onClick = { if (i < order.lastIndex) onOrder(order.toMutableList().also { it.add(i + 1, it.removeAt(i)) }) }, enabled = i < order.lastIndex) {
                        Icon(Icons.Filled.KeyboardArrowDown, "Move ${card.title} down", tint = if (i < order.lastIndex) Color.White else Color.White.copy(alpha = 0.25f))
                    }
                    Switch(checked = isShown(card), onCheckedChange = { onShown(card, it) },
                        colors = SwitchDefaults.colors(checkedTrackColor = Gold, checkedThumbColor = Color.White))
                }
            }
            Text("Reset to the usual layout", style = style(14.sp, FontWeight.SemiBold, Gold),
                modifier = Modifier.clickable { onReset() }.padding(vertical = 10.dp))
        }
    }
}

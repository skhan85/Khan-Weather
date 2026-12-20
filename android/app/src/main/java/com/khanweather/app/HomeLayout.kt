package com.khanweather.app

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex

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

/** "Customize weather screen": drag handle or arrows to reorder, switches to hide. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CustomizeHomeDialog(order: List<HomeCard>, isShown: (HomeCard) -> Boolean,
                        onOrder: (List<HomeCard>) -> Unit, onShown: (HomeCard, Boolean) -> Unit,
                        onReset: () -> Unit, onDismiss: () -> Unit) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val rowHeightPx = with(LocalDensity.current) { 58.dp.toPx() }
    var draggingCard by remember { mutableStateOf<HomeCard?>(null) }
    var dragOffsetY by remember { mutableFloatStateOf(0f) }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = Color(0xFF1C2433),
        contentColor = Color.White,
    ) {
        Column(
            Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(bottom = 24.dp).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Customize weather screen", style = style(18.sp, FontWeight.Bold), modifier = Modifier.weight(1f))
                Text("Done", style = style(16.sp, FontWeight.SemiBold, Gold), modifier = Modifier.clickable { onDismiss() }.padding(8.dp))
            }
            Text("Drag or use arrows to reorder, switch off to hide. The Now card stays on top. Saved on this phone only.",
                style = style(13.sp, color = White82))
            order.forEachIndexed { i, card ->
                val isDragging = draggingCard == card
                Row(
                    Modifier
                        .zIndex(if (isDragging) 1f else 0f)
                        .graphicsLayer { translationY = if (isDragging) dragOffsetY else 0f }
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(12.dp))
                        .background(Color.White.copy(alpha = if (isDragging) 0.18f else 0.08f))
                        .padding(start = 10.dp, end = 4.dp, top = 2.dp, bottom = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(
                        Icons.Filled.DragHandle,
                        "Drag to reorder ${card.title}",
                        tint = Color.White.copy(alpha = 0.55f),
                        modifier = Modifier
                            .size(24.dp)
                            .padding(end = 6.dp)
                            .pointerInput(card) {
                                detectDragGestures(
                                    onDragStart = {
                                        draggingCard = card
                                        dragOffsetY = 0f
                                    },
                                    onDragEnd = {
                                        draggingCard = null
                                        dragOffsetY = 0f
                                    },
                                    onDragCancel = {
                                        draggingCard = null
                                        dragOffsetY = 0f
                                    },
                                    onDrag = { change, dragAmount ->
                                        change.consume()
                                        dragOffsetY += dragAmount.y
                                        val curIdx = order.indexOf(card)
                                        if (curIdx >= 0) {
                                            if (dragOffsetY > rowHeightPx * 0.6f && curIdx < order.lastIndex) {
                                                onOrder(order.toMutableList().also { it.add(curIdx + 1, it.removeAt(curIdx)) })
                                                dragOffsetY -= rowHeightPx
                                            } else if (dragOffsetY < -rowHeightPx * 0.6f && curIdx > 0) {
                                                onOrder(order.toMutableList().also { it.add(curIdx - 1, it.removeAt(curIdx)) })
                                                dragOffsetY += rowHeightPx
                                            }
                                        }
                                    },
                                )
                            },
                    )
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

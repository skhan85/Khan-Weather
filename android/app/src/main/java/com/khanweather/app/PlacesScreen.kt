package com.khanweather.app

import android.location.Geocoder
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
import com.khanweather.core.Coordinate
import com.khanweather.core.PlaceSearch
import com.khanweather.core.SavedPlace
import com.khanweather.core.WeatherCondition
import com.khanweather.core.WeatherFormat
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.util.Locale

@Suppress("DEPRECATION")
private suspend fun geocodeAddress(context: android.content.Context, query: String): List<SavedPlace> =
    withContext(Dispatchers.IO) {
        if (!Geocoder.isPresent()) return@withContext emptyList()
        runCatching {
            Geocoder(context, Locale.getDefault()).getFromLocationName(query, 5)?.mapNotNull { a ->
                val name = a.locality ?: a.subAdminArea ?: a.featureName ?: a.postalCode ?: return@mapNotNull null
                val detail = listOfNotNull(a.adminArea, a.countryName).filter { it.isNotBlank() && it != name }.joinToString(", ")
                SavedPlace(name = name, detail = detail.ifEmpty { null }, coordinate = Coordinate(a.latitude, a.longitude))
            } ?: emptyList()
        }.getOrDefault(emptyList())
    }

/** Pick the current location or a saved place, add places by name, rename, or remove them. */
@Composable
fun PlacesScreen(
    selectedId: String?,
    preview: (SavedPlace) -> Triple<Double, WeatherCondition, Boolean>? = { null },
    onDeletedSelected: () -> Unit = {},
    onSelect: (String?) -> Unit,
) {
    val context = LocalContext.current
    var places by remember { mutableStateOf(Prefs.places) }
    var pinnedId by remember { mutableStateOf(Prefs.pinnedCompareId) }
    var query by remember { mutableStateOf("") }
    var results by remember { mutableStateOf<List<SavedPlace>>(emptyList()) }
    var searching by remember { mutableStateOf(false) }
    var searchError by remember { mutableStateOf<String?>(null) }
    var renaming by remember { mutableStateOf<SavedPlace?>(null) }
    var renameText by remember { mutableStateOf("") }
    val looksPartialCanadianPostal = remember(query) {
        val t = query.trim()
        t.length in 3..4 && Regex("^[A-Za-z]\\d[A-Za-z]\\s?$").matches(t)
    }
    LaunchedEffect(query) {
        val trimmed = query.trim()
        searchError = null
        if (trimmed.length < 2) { results = emptyList(); return@LaunchedEffect }
        delay(350)
        searching = true
        val looksLikeCode = trimmed.any { it.isDigit() }
        var found = if (looksLikeCode) geocodeAddress(context, trimmed) else emptyList()
        var failed = false
        if (found.isEmpty()) {
            try { found = PlaceSearch().search(trimmed) } catch (_: Exception) { failed = true }
        }
        if (found.isEmpty() && !looksLikeCode) found = geocodeAddress(context, trimmed)
        results = found
        if (found.isEmpty() && failed) searchError = "Search failed. Check your connection."
        searching = false
    }
    renaming?.let { target ->
        AlertDialog(
            onDismissRequest = { renaming = null },
            title = { Text("Rename place") },
            text = {
                OutlinedTextField(renameText, { renameText = it }, singleLine = true, placeholder = { Text("Place name") })
            },
            confirmButton = {
                TextButton(onClick = {
                    val trimmed = renameText.trim()
                    if (trimmed.isNotEmpty()) {
                        places = places.map { if (it.id == target.id) it.copy(name = trimmed) else it }
                        Prefs.places = places
                    }
                    renaming = null
                }) { Text("Save") }
            },
            dismissButton = { TextButton(onClick = { renaming = null }) { Text("Cancel") } },
        )
    }
    Column(Modifier.verticalScroll(rememberScrollState()).padding(vertical = 8.dp)) {
        Section("Places", Icons.Filled.Place, PaddingValues(horizontal = 16.dp, vertical = 2.dp)) {
            PlaceRow(Icons.Filled.NearMe, "Current location", null, selectedId == null, onClick = { onSelect(null) })
            places.forEachIndexed { idx, p ->
                RowDivider()
                PlaceRow(
                    Icons.Filled.Place, p.name, p.detail, selectedId == p.id,
                    preview = preview(p),
                    onClick = { onSelect(p.id) },
                    onMoveUp = if (idx > 0) ({
                        val m = places.toMutableList()
                        val item = m.removeAt(idx); m.add(idx - 1, item)
                        places = m; Prefs.places = m
                    }) else null,
                    onMoveDown = if (idx < places.lastIndex) ({
                        val m = places.toMutableList()
                        val item = m.removeAt(idx); m.add(idx + 1, item)
                        places = m; Prefs.places = m
                    }) else null,
                    onRename = { renaming = p; renameText = p.name },
                    pinned = pinnedId == p.id,
                    onTogglePin = {
                        val next = if (pinnedId == p.id) null else p.id
                        pinnedId = next
                        Prefs.pinnedCompareId = next
                    },
                    onDelete = {
                        places = places.filter { it.id != p.id }
                        Prefs.places = places
                        if (pinnedId == p.id) { pinnedId = null; Prefs.pinnedCompareId = null }
                        if (selectedId == p.id) onDeletedSelected()
                    },
                )
            }
        }
        Section("Add a place", Icons.Filled.Search, PaddingValues(horizontal = 16.dp, vertical = 10.dp)) {
            OutlinedTextField(query, { query = it }, Modifier.fillMaxWidth(), placeholder = { Text("City, postal code or zip code") }, singleLine = true,
                colors = OutlinedTextFieldDefaults.colors(focusedTextColor = Color.White, unfocusedTextColor = Color.White,
                    focusedBorderColor = Gold, unfocusedBorderColor = Color.White.copy(alpha = 0.4f), cursorColor = Gold,
                    focusedPlaceholderColor = White82, unfocusedPlaceholderColor = White82))
            if (looksPartialCanadianPostal) {
                Text("Enter the full 6-character Canadian postal code (e.g. L9T 1A1).", style = style(12.sp, color = Gold), modifier = Modifier.padding(top = 6.dp))
            }
            if (searching) {
                Text("Searching…", style = style(13.sp, color = White82), modifier = Modifier.padding(top = 8.dp))
            } else if (searchError != null) {
                Text(searchError!!, style = style(13.sp, color = Color(0xFFFF9F40)), modifier = Modifier.padding(top = 8.dp))
            } else if (results.isEmpty() && query.trim().length >= 2 && !looksPartialCanadianPostal) {
                Text("No places found", style = style(13.sp, color = White82), modifier = Modifier.padding(top = 8.dp))
            }
            for (r in results) {
                PlaceRow(Icons.Filled.Add, r.name, r.detail, false, onClick = {
                    places = places + r
                    Prefs.places = places
                    query = ""
                    onSelect(r.id)
                })
            }
            Text("Place search: Open-Meteo and GeoNames (CC BY 4.0).", style = style(11.sp, color = Color.White.copy(alpha = 0.7f)), modifier = Modifier.padding(top = 8.dp))
        }
    }
}

@Composable
private fun PlaceRow(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    name: String,
    detail: String?,
    selected: Boolean,
    preview: Triple<Double, WeatherCondition, Boolean>? = null,
    onClick: () -> Unit,
    onMoveUp: (() -> Unit)? = null,
    onMoveDown: (() -> Unit)? = null,
    pinned: Boolean = false,
    onTogglePin: (() -> Unit)? = null,
    onRename: (() -> Unit)? = null,
    onDelete: (() -> Unit)? = null,
) {
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = Gold, modifier = Modifier.size(20.dp))
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(name, style = style(16.sp, FontWeight.SemiBold))
            detail?.let { Text(it, style = style(13.sp, color = White82)) }
        }
        if (preview != null) {
            ConditionIcon(preview.second, preview.third, 22.dp)
            Spacer(Modifier.width(6.dp))
            Text(WeatherFormat.temperature(preview.first), style = style(15.sp, FontWeight.SemiBold))
            Spacer(Modifier.width(6.dp))
        }
        if (selected) Icon(Icons.Filled.Check, null, tint = Gold)
        if (onMoveUp != null) IconButton(onClick = onMoveUp, modifier = Modifier.size(32.dp)) { Icon(Icons.Filled.KeyboardArrowUp, "Move up", tint = White82) }
        if (onMoveDown != null) IconButton(onClick = onMoveDown, modifier = Modifier.size(32.dp)) { Icon(Icons.Filled.KeyboardArrowDown, "Move down", tint = White82) }
        if (onTogglePin != null) IconButton(onClick = onTogglePin) { Icon(Icons.Filled.SwapHoriz, "Compare", tint = if (pinned) Gold else White82) }
        if (onRename != null) IconButton(onClick = onRename) { Icon(Icons.Filled.Edit, "Rename", tint = White82) }
        if (onDelete != null) IconButton(onClick = onDelete) { Icon(Icons.Filled.Delete, "Remove", tint = White82) }
    }
}

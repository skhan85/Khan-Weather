package com.khanweather.core

// The page that opens when a detail tile is tapped. Same as iOS WeatherCore `DetailPages.swift`.
// Each tile under the Now card (Feels like, Wind, Pressure, Humidity, UV index, Visibility, Daylight,
// Rain and snow today) opens a page with the next 24 hours on a chart, a few facts and the scale the
// number is judged on. The scales live here so both apps call the same number the same thing
// (parity-cases.json "detailScale").

enum class DetailKind { feelsLike, wind, pressure, humidity, uv, visibility, daylight, precipitation }

/** One row of a tile's scale, such as "Moderate, 3–5". [from] is inclusive, [to] exclusive. */
data class ScaleBand(
    val label: String,
    val from: Double?,
    val to: Double?,
    /** 0 fine, 1 mild, 2 take care, 3 serious, 4 extreme. The apps pick the colour from it. */
    val tone: Int,
) {
    fun contains(value: Double): Boolean = (from == null || value >= from) && (to == null || value < to)
}

object DetailScale {
    /**
     * The rows of a tile's scale, lowest value first. Daylight has none.
     * Units: °C (feels like, dew point), km/h, hPa, UV index, km, mm an hour.
     */
    fun bands(kind: DetailKind): List<ScaleBand> = when (kind) {
        // WHO UV index bands.
        DetailKind.uv -> listOf(
            ScaleBand("Low", null, 3.0, 0), ScaleBand("Moderate", 3.0, 6.0, 1), ScaleBand("High", 6.0, 8.0, 2),
            ScaleBand("Very high", 8.0, 11.0, 3), ScaleBand("Extreme", 11.0, null, 4))
        // Beaufort, grouped: 0–1, 2–3, 4–5, 6–7, 8–9, 10+.
        DetailKind.wind -> listOf(
            ScaleBand("Calm", null, 6.0, 0), ScaleBand("Light", 6.0, 20.0, 0), ScaleBand("Moderate", 20.0, 39.0, 1),
            ScaleBand("Strong", 39.0, 62.0, 2), ScaleBand("Gale", 62.0, 89.0, 3), ScaleBand("Storm", 89.0, null, 4))
        // Environment Canada: frostbite in under 30 minutes from -28; humidex discomfort past 35.
        DetailKind.feelsLike -> listOf(
            ScaleBand("Extreme cold", null, -28.0, 4), ScaleBand("Very cold", -28.0, -10.0, 3),
            ScaleBand("Cold", -10.0, 5.0, 1), ScaleBand("Comfortable", 5.0, 25.0, 0),
            ScaleBand("Hot", 25.0, 35.0, 2), ScaleBand("Dangerous heat", 35.0, null, 3))
        // By dew point, the same cut-offs as the tile's note (DetailNotes.humidity).
        DetailKind.humidity -> listOf(
            ScaleBand("Very dry", null, -5.0, 1), ScaleBand("Comfortable", -5.0, 10.0, 0),
            ScaleBand("A little humid", 10.0, 16.0, 1), ScaleBand("Muggy", 16.0, 21.0, 2),
            ScaleBand("Oppressive", 21.0, null, 3))
        DetailKind.pressure -> listOf(
            ScaleBand("Very low", null, 980.0, 3), ScaleBand("Low", 980.0, 1000.0, 2),
            ScaleBand("Normal", 1000.0, 1020.0, 0), ScaleBand("High", 1020.0, 1035.0, 0),
            ScaleBand("Very high", 1035.0, null, 1))
        // The same cut-offs as the tile's note (DetailNotes.visibility).
        DetailKind.visibility -> listOf(
            ScaleBand("Fog", null, 1.0, 3), ScaleBand("Hazy or misty", 1.0, 5.0, 2),
            ScaleBand("A little haze", 5.0, 10.0, 1), ScaleBand("Clear", 10.0, null, 0))
        // Rain rate an hour (American Meteorological Society).
        DetailKind.precipitation -> listOf(
            ScaleBand("Light", null, 2.5, 0), ScaleBand("Moderate", 2.5, 7.6, 1),
            ScaleBand("Heavy", 7.6, 50.0, 2), ScaleBand("Violent", 50.0, null, 3))
        DetailKind.daylight -> emptyList()
    }

    /** Index of the row a value falls in. */
    fun index(kind: DetailKind, value: Double): Int? = bands(kind).indexOfFirst { it.contains(value) }.takeIf { it >= 0 }

    /** The heading over the scale. */
    fun title(kind: DetailKind): String? = when (kind) {
        DetailKind.humidity -> "How it feels, by dew point"
        DetailKind.precipitation -> "Rain an hour"
        DetailKind.daylight -> null
        else -> "Scale"
    }

    /** A value in the user's units, for chart labels and scale rows. */
    fun valueText(kind: DetailKind, value: Double): String = when (kind) {
        DetailKind.feelsLike -> WeatherFormat.temperature(value)
        DetailKind.humidity -> WeatherFormat.percent(value)
        DetailKind.wind -> WeatherFormat.wind(value)
        DetailKind.pressure -> WeatherFormat.pressure(value) ?: ""
        DetailKind.uv -> "${Math.round(value)}"
        DetailKind.visibility -> WeatherFormat.distance(value) ?: ""
        DetailKind.precipitation -> WeatherFormat.rainAmount(value)
        DetailKind.daylight -> ""
    }

    /** "0–2", "Under 6 km/h", "6 to 20 km/h", "89 km/h and up". */
    fun rangeText(kind: DetailKind, band: ScaleBand): String {
        if (kind == DetailKind.uv) {
            val lo = (band.from ?: 0.0).toInt()
            val to = band.to ?: return "$lo+"
            return "$lo–${to.toInt() - 1}"
        }
        // Humidity's scale is in dew point, a temperature.
        val format: (Double) -> String =
            if (kind == DetailKind.humidity) { v -> WeatherFormat.temperature(v) } else { v -> valueText(kind, v) }
        val from = band.from
        val to = band.to
        return when {
            from == null && to != null -> "Under ${format(to)}"
            from != null && to == null -> "${format(from)} and up"
            from != null && to != null -> "${dropSharedUnit(format(from), format(to))} to ${format(to)}"
            else -> ""
        }
    }

    /** "6 km/h" before "20 km/h" reads as "6". */
    internal fun dropSharedUnit(a: String, b: String): String {
        val i = a.lastIndexOf(' ')
        val j = b.lastIndexOf(' ')
        if (i < 0 || j < 0 || a.substring(i + 1) != b.substring(j + 1)) return a
        return a.substring(0, i)
    }
}

/** The chart on a detail page. */
data class DetailChart(
    val title: String,
    val times: List<Epoch>,
    val values: List<Double>,
    /** A second, fainter line (wind gusts), the same length as [values]. */
    val secondary: List<Double>? = null,
    val secondaryLabel: String? = null,
    val nowIndex: Int = 0,
    /** Bars instead of a line (rain an hour). */
    val bars: Boolean = false,
)

data class DetailFact(val label: String, val value: String)

data class DetailPage(
    val kind: DetailKind,
    val chart: DetailChart?,
    val facts: List<DetailFact>,
    val scale: List<ScaleBand>,
    /** The row that holds now's value, highlighted. */
    val currentBand: Int?,
    /** One line under the scale on what it means. */
    val footnote: String?,
) {
    /** The current row's label, shown under the big number ("Low", "Muggy"). */
    val level: String? get() = currentBand?.let { scale[it].label }
}

/** Hourly values from [back] hours ago to [ahead] hours on, with their times and the index of now. */
fun Forecast.timedSeries(back: Int = 0, ahead: Int = 24, date: Epoch = nowEpoch(),
                         value: (HourlyForecast) -> Double?): Triple<List<Epoch>, List<Double>, Int>? {
    val byTime = LinkedHashMap<Double, HourlyForecast>()
    for (h in recentHours ?: emptyList()) byTime[h.time] = h
    for (h in hourly) byTime[h.time] = h
    val now = hour(date) ?: return null
    val start = now.time - back * 3600.0
    val end = now.time + ahead * 3600.0
    val times = mutableListOf<Epoch>()
    val values = mutableListOf<Double>()
    var nowIndex = 0
    for (h in byTime.values.filter { it.time >= start && it.time < end }.sortedBy { it.time }) {
        val v = value(h) ?: continue
        if (h.time <= now.time) nowIndex = values.size
        times += h.time
        values += v
    }
    return if (values.size >= 3) Triple(times, values, nowIndex) else null
}

/**
 * Everything on a tile's page but the tile's own number and note, which the page repeats as is.
 * [hourText] gives "3 PM", [timeText] gives "4:42 PM", both in the place's time zone.
 */
fun Forecast.detailPage(kind: DetailKind, date: Epoch = nowEpoch(),
                        hourText: (Epoch) -> String, timeText: (Epoch) -> String): DetailPage {
    val now = current
    val hour = hour(date)
    val day = day(date)
    val shown = hoursStartingNow(date, 24)
    val bands = DetailScale.bands(kind)
    val facts = mutableListOf<DetailFact>()
    var chart: DetailChart? = null
    var nowValue: Double? = null
    var footnote: String? = null

    fun next24(value: (HourlyForecast) -> Double?): DetailChart? {
        val pairs = shown.mapNotNull { h -> value(h)?.let { h.time to it } }
        if (pairs.size < 3) return null
        return DetailChart("Next 24 hours", pairs.map { it.first }, pairs.map { it.second })
    }
    fun extreme(highest: Boolean, value: (HourlyForecast) -> Double?): Pair<Double, Epoch>? {
        val pairs = shown.mapNotNull { h -> value(h)?.let { it to h.time } }
        return if (highest) pairs.maxByOrNull { it.first } else pairs.minByOrNull { it.first }
    }
    /** "−8° at 6 AM" for the lowest or highest of the next 24 hours. */
    fun whenText(pair: Pair<Double, Epoch>?): String? =
        pair?.let { "${DetailScale.valueText(kind, it.first)} at ${hourText(it.second)}" }

    when (kind) {
        DetailKind.feelsLike -> {
            nowValue = now.feelsLike
            chart = next24 { it.feelsLike ?: it.temperature }
            facts += DetailFact("Actual temperature", WeatherFormat.temperature(now.temperature))
            if (now.feelsLikeKind == FeelsLikeKind.windChill && now.feelsLike < now.temperature - 0.5) {
                facts += DetailFact("Why", "Wind makes it feel colder")
            } else if (now.feelsLikeKind == FeelsLikeKind.humidex && now.feelsLike > now.temperature + 0.5) {
                facts += DetailFact("Why", "Humidity makes it feel warmer")
            }
            whenText(extreme(false) { it.feelsLike ?: it.temperature })?.let { facts += DetailFact("Coldest", it) }
            whenText(extreme(true) { it.feelsLike ?: it.temperature })?.let { facts += DetailFact("Warmest", it) }
            footnote = "Below ${WeatherFormat.temperature(-28.0)}, skin can freeze in under 30 minutes."
        }
        DetailKind.wind -> {
            nowValue = now.windSpeed ?: hour?.windSpeed
            val rows = shown.filter { it.windSpeed != null }
            if (rows.size >= 3) {
                chart = DetailChart("Next 24 hours", rows.map { it.time }, rows.map { it.windSpeed!! },
                    secondary = if (rows.any { it.windGusts != null }) rows.map { it.windGusts ?: it.windSpeed!! } else null,
                    secondaryLabel = "Gusts")
            }
            WeatherFormat.compass(now.windDirection ?: hour?.windDirection)?.let { facts += DetailFact("Coming from", it) }
            (now.windGusts ?: hour?.windGusts)?.let { facts += DetailFact("Gusts now", WeatherFormat.wind(it)) }
            whenText(extreme(true) { it.windGusts ?: it.windSpeed })?.let { facts += DetailFact("Strongest gust", it) }
            footnote = "Gusts over ${WeatherFormat.wind(60.0)} can bring down branches."
        }
        DetailKind.pressure -> {
            nowValue = now.pressure ?: hour?.pressure
            timedSeries(back = 12, ahead = 12, date = date) { it.pressure }?.let { (times, values, nowIndex) ->
                chart = DetailChart("Last 12 and next 12 hours", times, values, nowIndex = nowIndex)
            }
            pressureChange(date)?.let { change ->
                facts += DetailFact("Last 3 hours", PressureTrend.label(change))
                facts += DetailFact("What it means", PressureTrend.from(change).advice)
            }
            footnote = "Falling pressure often brings cloud and rain. Rising pressure brings clearer skies."
        }
        DetailKind.humidity -> {
            nowValue = hour?.dewPoint
            chart = next24 { it.humidity }
            hour?.dewPoint?.let { facts += DetailFact("Dew point", WeatherFormat.temperature(it)) }
            whenText(extreme(false) { it.humidity })?.let { facts += DetailFact("Driest", it) }
            whenText(extreme(true) { it.humidity })?.let { facts += DetailFact("Most humid", it) }
            footnote = "The dew point shows how sticky the air feels better than humidity does."
        }
        DetailKind.uv -> {
            nowValue = hour?.uvIndex
            chart = next24 { it.uvIndex }
            WeatherFormat.uvLevel(day?.uvIndexMax)?.let { facts += DetailFact("Today's peak", it) }
            val today = upcomingHours(date, 24).filter { cal.isSameDay(it.time, date) }
            facts += DetailFact("Sun protection", DetailNotes.uv(today, hourText).replace("Use sun protection ", "Needed "))
            footnote = "From 3 up, wear sunscreen, a hat and sunglasses when outside."
        }
        DetailKind.visibility -> {
            nowValue = hour?.visibility?.let { it / 1000 }
            chart = next24 { h -> h.visibility?.let { it / 1000 } }
            whenText(extreme(false) { h -> h.visibility?.let { it / 1000 } })?.let { facts += DetailFact("Lowest", it) }
            footnote = "Under ${WeatherFormat.distance(1.0) ?: "1 km"}, drive slowly with low beams."
        }
        DetailKind.precipitation -> {
            val rows = shown.filter { it.precipitation != null }
            if (rows.size >= 3) chart = DetailChart("Next 24 hours", rows.map { it.time }, rows.map { it.precipitation!! }, bars = true)
            rows.firstOrNull()?.precipitation?.takeIf { it >= 0.1 }?.let { nowValue = it }
            if (day != null) {
                facts += DetailFact("Today", WeatherFormat.precipitationTotals(day.rainSum, day.snowfallSum) ?: "None")
                day.precipitationProbability?.let { facts += DetailFact("Chance today", WeatherFormat.percent(it)) }
            }
            precipitationTotals(7, date)?.let {
                facts += DetailFact("Next 7 days", WeatherFormat.precipitationTotals(it.first, it.second) ?: "None")
            }
            extreme(true) { it.precipitation }?.takeIf { it.first >= 0.1 }?.let { w ->
                whenText(w)?.let { facts += DetailFact("Wettest hour", it) }
            }
            footnote = "Snow shows as the water it melts to on the chart."
        }
        DetailKind.daylight -> {
            val rise = day?.sunrise
            val set = day?.sunset
            if (rise != null && set != null) {
                facts += DetailFact("Sunrise", timeText(rise))
                facts += DetailFact("Sunset", timeText(set))
                facts += DetailFact("Sun highest", timeText(rise + (set - rise) / 2))
                val mins = ((set - rise) / 60).toInt()
                facts += DetailFact("Daylight", "${mins / 60} hr ${mins % 60} min")
                val days = displayDaily(date)
                val i = days.indexOfFirst { it.date == day?.date }
                val next = if (i >= 0 && i + 1 < days.size) days[i + 1] else null
                val r2 = next?.sunrise
                val s2 = next?.sunset
                if (r2 != null && s2 != null) {
                    val diff = (((s2 - r2) - (set - rise)) / 60).toInt()
                    facts += DetailFact("Tomorrow",
                        if (diff == 0) "About the same" else "${kotlin.math.abs(diff)} min ${if (diff > 0) "longer" else "shorter"}")
                }
            }
        }
    }

    val currentBand = nowValue?.let { DetailScale.index(kind, it) }
    return DetailPage(kind, chart, facts, bands, currentBand, footnote)
}

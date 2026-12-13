package com.khanweather.core

/** Morning, afternoon, evening and overnight, for the "today in four parts" row. */
data class DayPart(
    val kind: Kind,
    val start: Epoch,
    val temperature: Double,
    val feelsLike: Double?,
    val precipitationProbability: Double?,
    val precipitationKind: PrecipitationKind,
    val condition: WeatherCondition,
    val isDay: Boolean,
) {
    enum class Kind(val label: String) {
        Overnight("Overnight"), Morning("Morning"), Afternoon("Afternoon"), Evening("Evening");

        val showsHigh: Boolean get() = this == Morning || this == Afternoon
    }
}

/** The part of the day we're in and the three after it, from the same hours as the hourly curve. */
fun Forecast.dayParts(date: Epoch = nowEpoch(), count: Int = 4): List<DayPart> {
    val calendar = cal
    val hours = hoursStartingNow(date, 6 * (count + 1))
    if (hours.isEmpty()) return emptyList()
    val startOfDay = calendar.startOfDay(date)
    val partIndex = calendar.hour(date) / 6
    val out = mutableListOf<DayPart>()
    for (n in 0 until count) {
        val index = partIndex + n
        val kind = DayPart.Kind.entries[index % 4]
        val start = startOfDay + index * 6 * 3600.0
        val end = start + 6 * 3600
        val inPart = hours.filter { it.time + 3600 > start && it.time < end }
        if (inPart.isEmpty()) continue
        out.add(dayPart(kind, start, inPart))
    }
    return out
}

/**
 * Morning, afternoon, evening and the overnight after it for one day of the daily list, for that
 * day's page. Built from the same hours as the page's hourly curve (`displayHours`), so the numbers
 * match. A part needs at least three hours of forecast; past the end of the hourly data it is left out.
 */
fun Forecast.dayParts(day: DailyForecast, date: Epoch = nowEpoch()): List<DayPart> {
    val calendar = cal
    val startOfDay = calendar.startOfDay(day.date)
    val hours = displayHours(day, date).toMutableList()
    val i = daily.indexOfFirst { calendar.isSameDay(it.date, day.date) }
    if (i >= 0 && i + 1 < daily.size) hours += displayHours(daily[i + 1], date)
    val out = mutableListOf<DayPart>()
    for (index in 1..4) {
        val kind = DayPart.Kind.entries[index % 4]
        val start = startOfDay + index * 6 * 3600.0
        val end = start + 6 * 3600
        val inPart = hours.filter { it.time >= start && it.time < end }
        if (inPart.size < 3) continue
        out.add(dayPart(kind, start, inPart))
    }
    return out
}

/** One part from its hours: the warmest (day) or coldest (night) hour, the highest chance. */
fun dayPart(kind: DayPart.Kind, start: Epoch, inPart: List<HourlyForecast>): DayPart {
    val pick = if (kind.showsHigh) inPart.maxBy { it.temperature } else inPart.minBy { it.temperature }
    val wettest = inPart.maxBy { it.precipitationProbability ?: 0.0 }
    val chance = inPart.mapNotNull { it.precipitationProbability }.maxOrNull()
    return DayPart(kind, start, pick.temperature, pick.feelsLike, chance, wettest.precipitationKind,
        partCondition(inPart), inPart.count { it.isDay } * 2 >= inPart.size)
}

/** Rain or snow when it's likely in the part (or falls in at least two hours); otherwise the most common sky. */
fun partCondition(hours: List<HourlyForecast>): WeatherCondition {
    val wet = hours.filter { it.condition.isWetOrStorm }
    val maxChance = hours.mapNotNull { it.precipitationProbability }.maxOrNull()
    val likely = hours.any { (it.precipitationProbability ?: 0.0) >= Forecast.headlineChance && it.condition.isPrecipitation }
    if ((maxChance ?: 100.0) >= 30.0 && wet.isNotEmpty() && (likely || wet.size >= 2)) return Forecast.mostCommon(wet.map { it.condition })!!
    return Forecast.mostCommon(hours.filter { !it.condition.isWetOrStorm }.map { it.condition })
        ?: hours[0].condition
}

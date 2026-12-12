package com.khanweather.core

/**
 * The outdoor wellbeing card's one-line verdict, from air quality (Canada's AQHI where there is
 * one, else the US AQI) and the strongest sun left today.
 */
object OutdoorWellbeing {
    /**
     * 0 good, 1 moderate, 2 poor, 3 very poor. The AQHI uses Environment Canada's risk bands,
     * the US AQI the EPA's (good, moderate, unhealthy for sensitive groups, unhealthy and worse).
     */
    fun airLevel(aqhi: Double?, usAQI: Double?): Int? {
        if (aqhi != null) return when {
            aqhi < 3.5 -> 0
            aqhi < 6.5 -> 1
            aqhi < 10.5 -> 2
            else -> 3
        }
        val aqi = usAQI ?: return null
        return when {
            aqi < 50.5 -> 0
            aqi < 100.5 -> 1
            aqi < 150.5 -> 2
            else -> 3
        }
    }

    /** 0 low (under 3), 1 moderate (3 to 5), 2 high (6 to 7), 3 very high or extreme (8 and up). */
    fun sunLevel(uv: Double?): Int? {
        val v = uv ?: return null
        return when {
            v < 3 -> 0
            v < 6 -> 1
            v < 8 -> 2
            else -> 3
        }
    }

    /**
     * "A good day to be outside." and so on, naming whichever of air and sun is worse. Null when
     * there is neither.
     */
    fun headline(aqhi: Double?, usAQI: Double?, uvPeak: Double?): String? {
        val air = airLevel(aqhi, usAQI)
        val sun = sunLevel(uvPeak)
        if (air == null && sun == null) return null
        val a = air ?: 0
        val s = sun ?: 0
        return when (maxOf(a, s)) {
            0 -> "A good day to be outside."
            1 -> when {
                a == s -> "Fine outside, with sunscreen. Take it easier if air pollution bothers you."
                s > a -> "Fine outside, with sunscreen at midday."
                else -> "Fine outside. Take it easier if air pollution bothers you."
            }
            2 -> when {
                a >= 2 && s >= 2 -> "Poor air and strong sun. Take it easy outside."
                s > a -> "Strong sun. Cover up and find shade at midday."
                else -> "Poor air. Cut back on hard exercise outside."
            }
            else -> when {
                a >= 2 && s >= 2 -> "Poor air and strong sun. Stay in when you can."
                s > a -> "Very strong sun. Limit time outside at midday."
                else -> "Very poor air. Avoid hard exercise outside."
            }
        }
    }
}

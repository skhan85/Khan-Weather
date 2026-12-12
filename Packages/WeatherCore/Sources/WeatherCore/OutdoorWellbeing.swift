import Foundation

/// The outdoor wellbeing card's one-line verdict, from air quality (Canada's AQHI where there is
/// one, else the US AQI) and the strongest sun left today.
public enum OutdoorWellbeing {
    /// 0 good, 1 moderate, 2 poor, 3 very poor. The AQHI uses Environment Canada's risk bands,
    /// the US AQI the EPA's (good, moderate, unhealthy for sensitive groups, unhealthy and worse).
    public static func airLevel(aqhi: Double?, usAQI: Double?) -> Int? {
        if let aqhi {
            switch aqhi {
            case ..<3.5: return 0
            case ..<6.5: return 1
            case ..<10.5: return 2
            default: return 3
            }
        }
        guard let usAQI else { return nil }
        switch usAQI {
        case ..<50.5: return 0
        case ..<100.5: return 1
        case ..<150.5: return 2
        default: return 3
        }
    }

    /// 0 low (under 3), 1 moderate (3 to 5), 2 high (6 to 7), 3 very high or extreme (8 and up).
    public static func sunLevel(uv: Double?) -> Int? {
        guard let uv else { return nil }
        switch uv {
        case ..<3: return 0
        case ..<6: return 1
        case ..<8: return 2
        default: return 3
        }
    }

    /// "A good day to be outside." and so on, naming whichever of air and sun is worse. Nil when
    /// there is neither.
    public static func headline(aqhi: Double?, usAQI: Double?, uvPeak: Double?) -> String? {
        let air = airLevel(aqhi: aqhi, usAQI: usAQI)
        let sun = sunLevel(uv: uvPeak)
        guard air != nil || sun != nil else { return nil }
        let a = air ?? 0, s = sun ?? 0
        let worst = max(a, s)
        switch worst {
        case 0:
            return "A good day to be outside."
        case 1:
            if a == s { return "Fine outside, with sunscreen. Take it easier if air pollution bothers you." }
            return s > a ? "Fine outside, with sunscreen at midday."
                : "Fine outside. Take it easier if air pollution bothers you."
        case 2:
            if a >= 2 && s >= 2 { return "Poor air and strong sun. Take it easy outside." }
            return s > a ? "Strong sun. Cover up and find shade at midday."
                : "Poor air. Cut back on hard exercise outside."
        default:
            if a >= 2 && s >= 2 { return "Poor air and strong sun. Stay in when you can." }
            return s > a ? "Very strong sun. Limit time outside at midday."
                : "Very poor air. Avoid hard exercise outside."
        }
    }
}

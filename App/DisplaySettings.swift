import SwiftUI

/// Look-and-feel choices from Settings, stored in UserDefaults.
enum Appearance: String, CaseIterable {
    case system, light, dark

    var label: String {
        switch self {
        case .system: return "Automatic"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum ClockStyle: String, CaseIterable {
    case automatic, twelveHour, twentyFourHour

    var label: String {
        switch self {
        case .automatic: return "Automatic"
        case .twelveHour: return "12-hour"
        case .twentyFourHour: return "24-hour"
        }
    }
}

enum MainTemperature: String, CaseIterable {
    case actual, feelsLike

    var label: String { self == .actual ? "Actual" : "Feels like" }
}

enum DisplaySettings {
    static let appearanceKey = "appearance"
    static let clockKey = "clockStyle"
    static let mainTemperatureKey = "mainTemperature"
    static let hourlyCountKey = "hourlyCount"
    static let showDetailsKey = "showTodayDetails"
    static let showAirQualityKey = "showAirQuality"

    static var clock: ClockStyle {
        UserDefaults.standard.string(forKey: clockKey).flatMap(ClockStyle.init) ?? .automatic
    }
}

/// Clock times that follow the 12/24-hour setting.
enum TimeText {
    private static func formatter(_ pattern: String, _ timeZone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = pattern
        if pattern.contains("a") {
            f.amSymbol = "am"
            f.pmSymbol = "pm"
        }
        return f
    }

    private static var is24HourSystem: Bool {
        let format = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? ""
        return format.contains("H") || format.contains("k")
    }

    /// "3 pm" or "15:00".
    static func hour(_ date: Date, _ timeZone: TimeZone) -> String {
        switch DisplaySettings.clock {
        case .automatic:
            if is24HourSystem {
                return formatter("HH:00", timeZone).string(from: date)
            }
            return date.formatted(Date.FormatStyle(timeZone: timeZone).hour())
        case .twelveHour: return formatter("h a", timeZone).string(from: date)
        case .twentyFourHour: return formatter("HH:00", timeZone).string(from: date)
        }
    }

    /// "Sunday 3 pm" or "Sunday 15:00".
    static func weekdayAndHour(_ date: Date, _ timeZone: TimeZone) -> String {
        let weekday = date.formatted(Date.FormatStyle(timeZone: timeZone).weekday(.wide))
        return "\(weekday) \(hour(date, timeZone))"
    }

    /// "3:42 pm" or "15:42".
    static func time(_ date: Date, _ timeZone: TimeZone) -> String {
        switch DisplaySettings.clock {
        case .automatic: return date.formatted(Date.FormatStyle(time: .shortened, timeZone: timeZone))
        case .twelveHour: return formatter("h:mm a", timeZone).string(from: date)
        case .twentyFourHour: return formatter("HH:mm", timeZone).string(from: date)
        }
    }

    /// "9:40 pm", or "yesterday at 9:40 pm" when it's from an earlier day.
    static func dayAndTime(_ date: Date, _ timeZone: TimeZone, now: Date = Date()) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let t = time(date, timeZone)
        if calendar.isDate(date, inSameDayAs: now) { return t }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: y) {
            return "yesterday at " + t
        }
        return date.formatted(Date.FormatStyle(timeZone: timeZone).weekday(.wide)) + " at " + t
    }
}

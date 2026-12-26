import Foundation
import WeatherCore

/// Keeps `FellToday` on this phone: what the Now card showed falling at each place today, so today's
/// row in the daily list keeps it after it stops. The open app and the background check (which
/// reads the same nearby stations, radar and family reports every 15-30 minutes) both note it, so
/// a morning's flurries count even when the app wasn't open while it snowed.
enum FellTodayStore {
    static let key = "fellToday"

    /// Notes `f`'s Now card and returns `f` with what fell here earlier today.
    @discardableResult
    static func remember(_ f: Forecast, now: Date = Date()) -> Forecast {
        let saved = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([FellToday].self, from: $0) } ?? []
        let list = FellToday.updated(saved, with: f, at: now)
        if list != saved, let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
        return f.noting(fellToday: list, at: now)
    }
}

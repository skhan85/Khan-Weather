import ActivityKit
import Foundation
import WeatherCore

/// Keeps the lock-screen rain countdown in step with the nowcast where you are.
///
/// iOS only lets an app start a Live Activity while it's open, so a countdown appears when the
/// app sees rain coming within the hour. After that, background checks move it along (rain
/// starting, then ending) and take it away once it's dry. Between checks the timer runs on its own.
@MainActor
enum RainLiveActivity {
    static let enabledKey = "rainLiveActivity"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// Starts, moves along or ends the countdown for the current location's forecast.
    /// `canStart`: the app is on screen, so iOS allows a new one.
    static func update(with forecast: Forecast, canStart: Bool, now: Date = Date()) async {
        let running = Activity<RainCountdownAttributes>.activities
        guard isEnabled, ActivityAuthorizationInfo().areActivitiesEnabled,
              let countdown = RainCountdown.from(forecast.nowcast(at: now), now: now) else {
            await endAll()
            return
        }
        let content = ActivityContent(state: countdown, staleDate: countdown.staleAfter)
        if let first = running.first {
            await first.update(content)
            for extra in running.dropFirst() { await extra.end(nil, dismissalPolicy: .immediate) }
        } else if canStart, countdown.startsCountdown {
            _ = try? Activity.request(attributes: RainCountdownAttributes(), content: content, pushType: nil)
        }
    }

    static func endAll() async {
        for activity in Activity<RainCountdownAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}

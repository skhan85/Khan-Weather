import ActivityKit
import Foundation
import WeatherCore

/// The lock-screen rain countdown's Live Activity. The app starts and updates it
/// (`RainLiveActivity`); the widget extension draws it (`RainCountdownLiveActivity`).
/// Updates come only from the app itself, so it works without push notifications.
struct RainCountdownAttributes: ActivityAttributes {
    typealias ContentState = RainCountdown
}

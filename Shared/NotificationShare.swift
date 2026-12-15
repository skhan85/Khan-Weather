import Foundation
import UserNotifications
import WeatherCore

/// The app and the widget both post rain and storm heads-ups and schedule the morning briefing,
/// but they share no storage (an App Group needs a paid Apple ID). They do share the
/// notification centre, so it carries what they need from each other:
/// - the app's notification switches, in a pending request set a year out and re-set every time
///   the app goes to the background, so it never fires (`publish`, read by the widget with
///   `appSwitches`): switching rain or the morning briefing off in the app stops the widget's too;
/// - the last rain or storm heads-up either of them posted (`lastPosted`), so the cooldown is
///   shared and the same rain isn't announced twice;
/// - when either last showed rain, drizzle or snow falling now, and where (`publishShownWet`,
///   `shownWet`), so a background check that couldn't see it (no station reading) doesn't
///   announce "Rain starting in about 50 min" under a card that says "Drizzle";
/// - the station reading the app last showed where you are (`publishReading`, `appReading`), so a
///   widget refresh whose own station fetch fails or runs out of time shows the app's "now"
///   rather than the forecast model's (13 Dec, 7:10 am in Milton: app 9°, feels 8°; widget 7°,
///   feels 5°).
enum NotificationShare {
    static let beaconID = "khanweather-settings"

    struct Switches: Equatable {
        var rain: Bool
        var storm: Bool
        var morning: Bool
        var cooldown: TimeInterval
    }

    /// Leaves the app's switches where the widget can read them.
    static func publish(_ s: Switches) {
        let content = UNMutableNotificationContent()
        content.userInfo = ["rain": s.rain, "storm": s.storm, "morning": s.morning, "cooldown": s.cooldown]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 365 * 86400, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: beaconID, content: content, trigger: trigger))
    }

    /// The app's switches, or nil when the app hasn't left them yet (older version, never opened).
    static func appSwitches() async -> Switches? {
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
        guard let info = pending.first(where: { $0.identifier == beaconID })?.content.userInfo else { return nil }
        return switches(from: info)
    }

    static func switches(from info: [AnyHashable: Any]) -> Switches? {
        guard let rain = info["rain"] as? Bool, let storm = info["storm"] as? Bool,
              let morning = info["morning"] as? Bool else { return nil }
        return Switches(rain: rain, storm: storm, morning: morning,
                        cooldown: (info["cooldown"] as? Double) ?? 3600)
    }

    /// When the latest heads-up in these threads ("rain", "storm") was shown, by the app or the
    /// widget, while it's still in Notification Centre.
    static func lastPosted(threads: Set<String>) async -> Date? {
        await UNUserNotificationCenter.current().deliveredNotifications()
            .filter { threads.contains($0.request.content.threadIdentifier) }
            .map(\.date).max()
    }

    static let shownWetID = "khanweather-shown-wet"

    /// Records that the screen (app or widget) shows rain, drizzle or snow falling now at this spot.
    static func publishShownWet(_ forecast: Forecast, now: Date = Date()) {
        guard forecast.current.condition.isWetOrStorm else { return }
        let content = UNMutableNotificationContent()
        content.userInfo = ["at": now.timeIntervalSince1970,
                            "lat": forecast.location.latitude, "lon": forecast.location.longitude]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 365 * 86400, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: shownWetID, content: content, trigger: trigger))
    }

    /// Whether the app or the widget showed rain, drizzle or snow falling within 10 km of `here`
    /// in the last `RainHeadsUp.shownWetHolds`.
    static func shownWet(near here: Coordinate, now: Date = Date()) async -> Bool {
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
        guard let info = pending.first(where: { $0.identifier == shownWetID })?.content.userInfo else { return false }
        return shownWet(info, near: here, now: now)
    }

    static func shownWet(_ info: [AnyHashable: Any], near here: Coordinate, now: Date) -> Bool {
        guard let at = info["at"] as? Double, let lat = info["lat"] as? Double, let lon = info["lon"] as? Double else { return false }
        let age = now.timeIntervalSince1970 - at
        guard age >= -60, age < RainHeadsUp.shownWetHolds else { return false }
        return EnvironmentCanadaProvider.distanceKm(here, Coordinate(latitude: lat, longitude: lon)) <= 10
    }

    static let readingID = "khanweather-station-reading"
    /// How old the app's reading can be and still stand in for the widget's own.
    static let readingMaxAge: TimeInterval = 45 * 60
    /// How far the widget can be from where the app read it.
    static let readingMaxKm: Double = 3

    /// Leaves the station reading the app is showing for `spot` where the widget can read it.
    static func publishReading(_ o: Observation, at spot: Coordinate) {
        guard let data = try? JSONEncoder().encode(o) else { return }
        let content = UNMutableNotificationContent()
        content.userInfo = ["obs": data, "lat": spot.latitude, "lon": spot.longitude]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 365 * 86400, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: readingID, content: content, trigger: trigger))
    }

    /// The app's last station reading near `here`, if it's recent enough to show as "now".
    static func appReading(near here: Coordinate, now: Date = Date()) async -> Observation? {
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
        guard let info = pending.first(where: { $0.identifier == readingID })?.content.userInfo else { return nil }
        return reading(info, near: here, now: now)
    }

    static func reading(_ info: [AnyHashable: Any], near here: Coordinate, now: Date) -> Observation? {
        guard let data = info["obs"] as? Data, let lat = info["lat"] as? Double, let lon = info["lon"] as? Double,
              let o = try? JSONDecoder().decode(Observation.self, from: data) else { return nil }
        let age = now.timeIntervalSince(o.observedAt)
        guard age >= -300, age < readingMaxAge,
              EnvironmentCanadaProvider.distanceKm(here, Coordinate(latitude: lat, longitude: lon)) <= readingMaxKm
        else { return nil }
        return o
    }

    /// The newer of the widget's own reading and the app's (its own when they're the same age).
    static func newer(_ own: Observation?, _ app: Observation?) -> Observation? {
        guard let app else { return own }
        guard let own else { return app }
        return app.observedAt > own.observedAt ? app : own
    }
}

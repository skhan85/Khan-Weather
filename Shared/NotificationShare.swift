import Foundation
import UserNotifications

/// The app and the widget both post rain and storm heads-ups and schedule the morning briefing,
/// but they share no storage (an App Group needs a paid Apple ID). They do share the
/// notification centre, so it carries what they need from each other:
/// - the app's notification switches, in a pending request set a year out and re-set every time
///   the app goes to the background, so it never fires (`publish`, read by the widget with
///   `appSwitches`): switching rain or the morning briefing off in the app stops the widget's too;
/// - the last rain or storm heads-up either of them posted (`lastPosted`), so the cooldown is
///   shared and the same rain isn't announced twice.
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
}

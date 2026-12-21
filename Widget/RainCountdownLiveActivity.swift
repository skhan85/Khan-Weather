import ActivityKit
import SwiftUI
import WidgetKit
import WeatherCore

/// Draws the rain countdown on the Lock Screen and in the Dynamic Island, and on iOS 18 and later
/// for the Apple Watch too: a Live Activity running on the iPhone shows in the watch's Smart Stack
/// with no watch app, so this works with a free sideloaded install. `.small` is the watch's size;
/// `.medium` is the iPhone's.
struct RainCountdownLiveActivity: Widget {
    var body: some WidgetConfiguration {
        let config = ActivityConfiguration(for: RainCountdownAttributes.self) { context in
            RainCountdownActivityContent(countdown: context.state, stale: context.isStale)
                .activityBackgroundTint(Color.black.opacity(0.45))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            rainCountdownIsland(context.state)
        }
        if #available(iOS 18.0, *) {
            return config.supplementalActivityFamilies([.small, .medium])
        } else {
            return config
        }
    }
}

/// The Lock Screen layout on iOS 17; from iOS 18 the layout follows where it's being drawn.
struct RainCountdownActivityContent: View {
    let countdown: RainCountdown
    let stale: Bool

    var body: some View {
        if #available(iOS 18.0, *) {
            RainCountdownFamilyContent(countdown: countdown, stale: stale)
        } else {
            RainCountdownLockScreenView(countdown: countdown, stale: stale)
                .padding(16)
        }
    }
}

/// Picks the watch layout or the Lock Screen layout by the Live Activity's family.
@available(iOS 18.0, *)
struct RainCountdownFamilyContent: View {
    @Environment(\.activityFamily) private var family
    let countdown: RainCountdown
    let stale: Bool

    var body: some View {
        switch family {
        case .small:
            RainCountdownWatchView(countdown: countdown, stale: stale)
                .padding(10)
        default:
            RainCountdownLockScreenView(countdown: countdown, stale: stale)
                .padding(16)
        }
    }
}

/// The Dynamic Island.
func rainCountdownIsland(_ c: RainCountdown) -> DynamicIsland {
    DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
            Image(systemName: c.symbol)
                .font(.title2)
                .symbolRenderingMode(.multicolor)
        }
        DynamicIslandExpandedRegion(.trailing) {
            RainCountdownTimer(countdown: c)
                .font(.title2.monospacedDigit().weight(.semibold))
        }
        DynamicIslandExpandedRegion(.bottom) {
            VStack(alignment: .leading, spacing: 2) {
                Text(c.title).font(.headline)
                if let sub = c.subtitle { Text(sub).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    } compactLeading: {
        Image(systemName: c.symbol).symbolRenderingMode(.multicolor)
    } compactTrailing: {
        RainCountdownTimer(countdown: c)
            .font(.caption.monospacedDigit())
            .frame(maxWidth: 44)
    } minimal: {
        Image(systemName: c.symbol).symbolRenderingMode(.multicolor)
    }
}

/// The watch's Smart Stack card: what's happening, a big running timer and a bar filling up to
/// the change. It's small, so the words come first and the timer is the largest thing on it.
struct RainCountdownWatchView: View {
    let countdown: RainCountdown
    let stale: Bool

    private var counting: Bool {
        if let at = countdown.at { return at > countdown.updated }
        return false
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: countdown.symbol)
                .font(.system(size: 26))
                .symbolRenderingMode(.multicolor)
            VStack(alignment: .leading, spacing: 2) {
                Text(countdown.at == nil ? "\(countdown.kind.noun) for 2 hr+" : countdown.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let at = countdown.at, counting {
                    Text(timerInterval: countdown.updated...at, countsDown: true)
                        .font(.title3.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .multilineTextAlignment(.leading)
                    ProgressView(timerInterval: countdown.updated...at, countsDown: false) {
                        EmptyView()
                    } currentValueLabel: {
                        EmptyView()
                    }
                    .tint(.white)
                } else if countdown.at != nil {
                    Text("now")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                }
                if stale {
                    Text("Open Khan Weather")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.75))
                } else if let sub = countdown.subtitle {
                    Text(sub)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// "12:34" counting down to the change, or "now" once it's due.
struct RainCountdownTimer: View {
    let countdown: RainCountdown

    var body: some View {
        if let at = countdown.at, at > countdown.updated {
            Text(timerInterval: countdown.updated...at, countsDown: true)
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        } else if countdown.at != nil {
            Text("now")
                .lineLimit(1)
        } else {
            Text("2 hr+")
                .lineLimit(1)
        }
    }
}

struct RainCountdownLockScreenView: View {
    let countdown: RainCountdown
    let stale: Bool

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: countdown.symbol)
                .font(.system(size: 34))
                .symbolRenderingMode(.multicolor)
            VStack(alignment: .leading, spacing: 3) {
                Text(countdown.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                if stale {
                    Text("Open Khan Weather to update")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                } else if let sub = countdown.subtitle {
                    Text(sub)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                }
                if let at = countdown.at, at > countdown.updated {
                    ProgressView(timerInterval: countdown.updated...at, countsDown: false) {
                        EmptyView()
                    } currentValueLabel: {
                        EmptyView()
                    }
                    .tint(.white)
                }
            }
            Spacer(minLength: 8)
            if countdown.at != nil {
                RainCountdownTimer(countdown: countdown)
                    .font(.system(size: 26, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(maxWidth: 120, alignment: .trailing)
            }
        }
    }
}

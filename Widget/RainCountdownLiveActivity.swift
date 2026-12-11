import ActivityKit
import SwiftUI
import WidgetKit
import WeatherCore

/// Draws the rain countdown on the Lock Screen and in the Dynamic Island.
struct RainCountdownLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RainCountdownAttributes.self) { context in
            RainCountdownLockScreenView(countdown: context.state, stale: context.isStale)
                .padding(16)
                .activityBackgroundTint(Color.black.opacity(0.45))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let c = context.state
            return DynamicIsland {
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
    }
}

/// "12:34" counting down to the change, or "now" once it's due.
struct RainCountdownTimer: View {
    let countdown: RainCountdown

    var body: some View {
        if let at = countdown.at, at > countdown.updated {
            Text(timerInterval: countdown.updated...at, countsDown: true)
                .multilineTextAlignment(.trailing)
        } else if countdown.at != nil {
            Text("now")
        } else {
            Text("2 hr+")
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
                    .font(.system(size: 30, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(maxWidth: 110, alignment: .trailing)
            }
        }
    }
}

import SwiftUI
import WeatherCore

/// The whole TV app: now, the next 12 hours and the next 10 days on one screen, over the sky for
/// the weather outside. Refreshes itself every 15 minutes, so it can stay up on the TV.
struct TVDashboard: View {
    @StateObject private var model = WeatherViewModel()
    @State private var place: SavedPlace? = TVPlace.saved
    /// Rough place from the internet connection, used only while the TV can't place itself.
    @State private var approximatePlace: SavedPlace?
    @State private var choosingPlace = false
    @State private var shownAlert: WeatherAlert?

    /// What the forecast is for: the chosen place, else the TV's own location (nil), else the rough one.
    private var shownPlace: SavedPlace? { place ?? approximatePlace }
    private var isApproximate: Bool { place == nil && approximatePlace != nil }

    private var forecast: Forecast? {
        if case .loaded(let f) = model.state { return f }
        return nil
    }

    var body: some View {
        ZStack {
            SkyBackground(condition: forecast?.current.condition ?? .partlyCloudy,
                          isDay: forecast?.current.isDay ?? true)
                .ignoresSafeArea()
            if let forecast {
                content(forecast)
            } else if case .failed(let message) = model.state {
                VStack(spacing: 30) {
                    Text("Couldn't load the weather").font(.title2.bold())
                    Text(message).font(.body).foregroundStyle(.white.opacity(0.75))
                    Button("Try again") { Task { await model.refresh(place: shownPlace) } }
                }
            } else {
                ProgressView().scaleEffect(2)
            }
        }
        .foregroundStyle(.white)
        .task(id: "\(place?.id.uuidString ?? "here")|\(approximatePlace?.id.uuidString ?? "")") {
            // First load, then every 15 minutes while the app is open.
            while !Task.isCancelled {
                await model.refresh(place: shownPlace)
                try? await Task.sleep(nanoseconds: 15 * 60 * 1_000_000_000)
            }
        }
        .onChange(of: model.usingFallbackLocation) { _, fellBack in
            // The TV couldn't place itself (no permission, or no fix): try its internet connection
            // before settling for Toronto.
            guard fellBack, place == nil, approximatePlace == nil else { return }
            Task { approximatePlace = await TVApproximatePlace.lookUp() }
        }
        .sheet(isPresented: $choosingPlace) {
            TVPlacePicker(current: place) { picked in
                place = picked
                TVPlace.saved = picked
                // Back to "this TV's location": try the TV itself again before the rough place.
                if picked == nil { approximatePlace = nil }
                choosingPlace = false
            }
        }
        .sheet(item: $shownAlert) { alert in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text(alert.title).font(.title.bold())
                    if let area = alert.area { Text(area).foregroundStyle(.secondary) }
                    Text(alert.text).font(.body)
                }
                .padding(60)
                .frame(maxWidth: 1400, alignment: .leading)
            }
        }
    }

    // MARK: Layout

    private func content(_ f: Forecast) -> some View {
        let zone = TimeZone(identifier: f.timeZoneIdentifier) ?? .current
        return VStack(alignment: .leading, spacing: 34) {
            header(f, zone)
            if let alert = model.alerts.first { alertBanner(alert) }
            HStack(alignment: .top, spacing: 60) {
                now(f)
                    .frame(width: 640, alignment: .leading)
                hourly(f, zone)
            }
            daily(f, zone)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 80)
        .padding(.vertical, 50)
    }

    private func header(_ f: Forecast, _ zone: TimeZone) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 30) {
            VStack(alignment: .leading, spacing: 6) {
                Text(shownPlace?.name ?? model.placeName ?? "Current location")
                    .font(.system(size: 52, weight: .bold))
                Text(locationNote + (model.isRefreshing ? "Updating…" : "Updated \(TVTime.clock(f.fetchedAt, zone))"))
                    .font(.system(size: 24)).foregroundStyle(.white.opacity(0.7))
            }
            Spacer()
            Button {
                Task { await model.refresh(place: shownPlace) }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .buttonStyle(TVHeaderButtonStyle())
            Button {
                choosingPlace = true
            } label: {
                Label("Change place", systemImage: "mappin.and.ellipse")
            }
            .buttonStyle(TVHeaderButtonStyle())
        }
    }

    /// Says where the place came from when it isn't a chosen one or the TV's own location.
    private var locationNote: String {
        if isApproximate { return "Approximate location · " }
        if place == nil && model.usingFallbackLocation { return "Couldn't find this TV, pick a place · " }
        return ""
    }

    private func alertBanner(_ alert: WeatherAlert) -> some View {
        Button { shownAlert = alert } label: {
            HStack(spacing: 18) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(alert.title).font(.system(size: 28, weight: .semibold))
                if model.alerts.count > 1 {
                    Text("+\(model.alerts.count - 1) more").foregroundStyle(.white.opacity(0.75))
                }
                Spacer()
                Text("Details").font(.system(size: 22)).foregroundStyle(.white.opacity(0.8))
            }
            .padding(.horizontal, 28).padding(.vertical, 16)
            .frame(maxWidth: .infinity)
            .background(Self.alertColor(alert.risk).opacity(0.85), in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
    }

    private static func alertColor(_ risk: WeatherAlert.Risk) -> Color {
        switch risk {
        case .red: return Color(red: 0.78, green: 0.16, blue: 0.16)
        case .orange: return Color(red: 0.86, green: 0.45, blue: 0.08)
        case .yellow: return Color(red: 0.72, green: 0.58, blue: 0.05)
        case .unknown: return Color(red: 0.35, green: 0.38, blue: 0.48)
        }
    }

    private func now(_ f: Forecast) -> some View {
        let c = f.current
        let today = f.displayDay()  // same high/low as the phone's Now card
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 28) {
                ConditionIcon(condition: c.condition, isDay: c.isDay)
                    .font(.system(size: 130))
                Text(WeatherFormat.temperature(c.temperature))
                    .font(.system(size: 170, weight: .thin))
                    .minimumScaleFactor(0.6)
            }
            Text(f.observation?.conditionText ?? c.condition.description)
                .font(.system(size: 40, weight: .semibold))
            Text("\(WeatherFormat.feelsLikeLabel(c.feelsLikeKind)) \(WeatherFormat.temperature(c.feelsLike))")
                .font(.system(size: 30)).foregroundStyle(.white.opacity(0.85))
            if let today {
                Text("High \(WeatherFormat.temperature(today.high)) · Low \(WeatherFormat.temperature(today.low))")
                    .font(.system(size: 30)).foregroundStyle(.white.opacity(0.85))
            }
            HStack(spacing: 34) {
                fact("wind", WeatherFormat.wind(c.windSpeed))
                fact("humidity", WeatherFormat.percent(c.humidity))
            }
            .padding(.top, 6)
            if let summary = today?.summary, !summary.isEmpty {
                Text(summary)
                    .font(.system(size: 26)).foregroundStyle(.white.opacity(0.85))
                    .lineLimit(3)
            }
        }
    }

    private func fact(_ icon: String, _ text: String) -> some View {
        Label(text, systemImage: icon).font(.system(size: 28))
    }

    private func hourly(_ f: Forecast, _ zone: TimeZone) -> some View {
        let hours = f.hoursStartingNow(count: 12)  // same hours as the phone's hourly list
        return VStack(alignment: .leading, spacing: 18) {
            Text("Next 12 hours").font(.system(size: 28, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
            HStack(spacing: 14) {
                ForEach(Array(hours.enumerated()), id: \.offset) { i, h in
                    VStack(spacing: 12) {
                        Text(i == 0 ? "Now" : TVTime.hour(h.time, zone))
                            .font(.system(size: 24, weight: .medium))
                            .lineLimit(1).minimumScaleFactor(0.6)
                        ConditionIcon(condition: h.condition, isDay: h.isDay)
                            .font(.system(size: 44))
                            .frame(height: 54)
                        Text(WeatherFormat.temperature(h.temperature))
                            .font(.system(size: 32, weight: .semibold))
                        Text(chance(h.precipitationProbability))
                            .font(.system(size: 20)).foregroundStyle(Color(red: 0.5, green: 0.85, blue: 1))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                    .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 18))
                }
            }
        }
    }

    private func daily(_ f: Forecast, _ zone: TimeZone) -> some View {
        let days = Array(f.displayDaily().prefix(10))  // same days as the phone's daily list
        let weekLow = days.map(\.low).min() ?? 0
        let weekHigh = days.map(\.high).max() ?? 1
        return VStack(alignment: .leading, spacing: 18) {
            Text("Next 10 days").font(.system(size: 28, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
            HStack(spacing: 14) {
                ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                    VStack(spacing: 12) {
                        Text(i == 0 ? "Today" : TVTime.weekday(d.date, zone))
                            .font(.system(size: 24, weight: .semibold))
                        ConditionIcon(condition: d.condition, isDay: true)
                            .font(.system(size: 44))
                            .frame(height: 54)
                        Text(WeatherFormat.temperature(d.high)).font(.system(size: 30, weight: .semibold))
                        TemperatureRangeBar(low: d.low, high: d.high, weekLow: weekLow, weekHigh: weekHigh)
                            .frame(height: 8)
                            .padding(.horizontal, 14)
                        Text(WeatherFormat.temperature(d.low))
                            .font(.system(size: 26)).foregroundStyle(.white.opacity(0.7))
                        Text(chance(d.precipitationProbability))
                            .font(.system(size: 20)).foregroundStyle(Color(red: 0.5, green: 0.85, blue: 1))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                    .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 18))
                }
            }
        }
    }

    /// "40%" from 20% up; blank below, so dry hours stay quiet.
    private func chance(_ p: Double?) -> String {
        guard let p, p >= 20 else { return " " }
        return "\(Int((p / 10).rounded() * 10))%"
    }
}

/// Clock and day names in the forecast place's own time zone, following the TV's 12/24-hour setting.
enum TVTime {
    private static func formatter(_ template: String, _ zone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate(template)
        f.timeZone = zone
        f.amSymbol = "am"
        f.pmSymbol = "pm"
        return f
    }

    static func clock(_ date: Date, _ zone: TimeZone) -> String { formatter("jmm", zone).string(from: date) }
    static func hour(_ date: Date, _ zone: TimeZone) -> String { formatter("j", zone).string(from: date) }
    static func weekday(_ date: Date, _ zone: TimeZone) -> String { formatter("EEE", zone).string(from: date) }
}

/// Header buttons: the dashboard's white text would vanish on tvOS's white focused button,
/// so the focused one turns white with dark blue text, and the others stay frosted.
private struct TVHeaderButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { TVHeaderButtonLabel(configuration: configuration) }

    private struct TVHeaderButtonLabel: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(focused ? Color(red: 0.08, green: 0.33, blue: 0.75) : .white)
                .padding(.horizontal, 30).padding(.vertical, 16)
                .background(focused ? Color.white : Color.white.opacity(0.18), in: Capsule())
                .scaleEffect(focused ? 1.08 : (configuration.isPressed ? 0.96 : 1))
                .shadow(color: .black.opacity(focused ? 0.3 : 0), radius: 12, y: 6)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

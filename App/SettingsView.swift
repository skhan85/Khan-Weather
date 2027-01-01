import SwiftUI
import UIKit
import UserNotifications
import WeatherCore

/// Units and display choices. Stored in UserDefaults; the views read them when they draw.
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(UnitSettings.temperatureKey) private var temperature = TemperatureUnit.celsius.rawValue
    @AppStorage(UnitSettings.windKey) private var wind = WindUnit.kmh.rawValue
    @AppStorage(UnitSettings.precipitationKey) private var precipitation = PrecipitationUnit.metric.rawValue
    @AppStorage(UnitSettings.pressureKey) private var pressure = PressureUnit.kPa.rawValue
    @AppStorage(UnitSettings.distanceKey) private var distance = DistanceUnit.km.rawValue
    @AppStorage(DisplaySettings.appearanceKey) private var appearance = Appearance.system.rawValue
    @AppStorage(DisplaySettings.clockKey) private var clock = ClockStyle.automatic.rawValue
    @AppStorage(DisplaySettings.mainTemperatureKey) private var mainTemperature = MainTemperature.actual.rawValue
    @AppStorage(DisplaySettings.hourlyCountKey) private var hourlyCount = 24
    @AppStorage(DisplaySettings.showDetailsKey) private var showDetails = true
    @AppStorage(AlertNotifier.enabledKey) private var alertNotifications = false
    @AppStorage(AlertNotifier.advisoriesKey) private var alertAdvisories = false
    @AppStorage(RainLiveActivity.enabledKey) private var rainLiveActivity = true
    @AppStorage(AlertNotifier.rainKey) private var rainNotifications = false
    @AppStorage(AlertNotifier.frostKey) private var frostNotifications = false
    @AppStorage(AlertNotifier.winterKey) private var winterNotifications = true
    /// Nil until switched, so it follows the alert and rain switches (see AlertNotifier.stormEnabled).
    @AppStorage(AlertNotifier.stormKey) private var stormNotifications: Bool?
    @AppStorage(AlertNotifier.morningBriefingKey) private var morningBriefing = true
    @AppStorage(AlertNotifier.frequencyKey) private var notificationFrequency = AlertNotifier.Frequency.frequent.rawValue
    @AppStorage(AlertNotifier.thresholdGustKey) private var thresholdGustKmh = 0.0
    @AppStorage(AlertNotifier.thresholdDewPointKey) private var thresholdDewPointC = 0.0
    @AppStorage(AlertNotifier.thresholdAqhiKey) private var thresholdAqhi = 0.0
    @AppStorage(AlertNotifier.quietHoursKey) private var quietHoursEnabled = false
    @AppStorage(AlertNotifier.quietHoursAllowSevereKey) private var quietHoursAllowSevere = true
    @AppStorage(DisplaySettings.showAirQualityKey) private var showAirQuality = true
    @AppStorage(ObservationSource.hyperlocalKey) private var useHyperlocalPWS = ObservationSource.hyperlocalDefault
    @State private var notificationsDenied = false
    @State private var permissionText = "Checking…"
    @State private var permissionOK = true
    @State private var testSending = false
    @State private var testMessage: String?
    @State private var locationAuthorization = BackgroundLocation.shared.authorization
    @Environment(\.scenePhase) private var scenePhase

    private var currentUnits: UnitSettings {
        UnitSettings(temperature: TemperatureUnit(rawValue: temperature) ?? .celsius,
                     wind: WindUnit(rawValue: wind) ?? .kmh,
                     precipitation: PrecipitationUnit(rawValue: precipitation) ?? .metric,
                     pressure: PressureUnit(rawValue: pressure) ?? .kPa,
                     distance: DistanceUnit(rawValue: distance) ?? .km)
    }

    /// Choosing a preset sets all five units; a mix shows as "Custom".
    private var presetBinding: Binding<UnitPreset?> {
        Binding(get: { currentUnits.preset }, set: { preset in
            guard let s = preset?.settings else { return }
            temperature = s.temperature.rawValue
            wind = s.wind.rawValue
            precipitation = s.precipitation.rawValue
            pressure = s.pressure.rawValue
            distance = s.distance.rawValue
        })
    }

    var body: some View {
        NavigationStack {
          ScrollViewReader { proxy in
            Form {
                Section {
                    Picker("Units", selection: presetBinding) {
                        ForEach(UnitPreset.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                        if currentUnits.preset == nil { Text("Custom").tag(UnitPreset?.none) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Temperature", selection: $temperature) {
                        ForEach(TemperatureUnit.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                    }
                    Picker("Wind", selection: $wind) {
                        ForEach(WindUnit.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                    }
                    Picker("Rain and snow", selection: $precipitation) {
                        ForEach(PrecipitationUnit.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                    }
                    Picker("Pressure", selection: $pressure) {
                        ForEach(PressureUnit.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                    }
                    Picker("Distance and visibility", selection: $distance) {
                        ForEach(DistanceUnit.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                    }
                } header: {
                    header("Units", "ruler")
                } footer: {
                    Text("Pick Canadian, US or UK, then change any single unit. Widgets have their own Units: touch and hold a widget, then Edit Widget.")
                }
                Section {
                    Toggle("Severe weather alerts", isOn: $alertNotifications)
                        .onChange(of: alertNotifications) { _, on in
                            guard on else { return }
                            Task {
                                let allowed = await AlertNotifier.requestPermission()
                                notificationsDenied = !allowed
                                if allowed { AlertNotifier.schedule(); BackgroundLocation.shared.start() } else { alertNotifications = false }
                            }
                        }
                    if alertNotifications {
                        Toggle("Include advisories and statements", isOn: $alertAdvisories)
                    }
                    Toggle("Rain or snow starting soon", isOn: $rainNotifications)
                        .onChange(of: rainNotifications) { _, on in
                            guard on else { return }
                            Task {
                                let allowed = await AlertNotifier.requestPermission()
                                notificationsDenied = !allowed
                                if allowed { AlertNotifier.schedule(); BackgroundLocation.shared.start() } else { rainNotifications = false }
                            }
                        }
                    Toggle("Rain countdown on the Lock Screen", isOn: $rainLiveActivity)
                        .onChange(of: rainLiveActivity) { _, on in
                            if !on { Task { await RainLiveActivity.endAll() } }
                        }
                    Toggle("Storm heading your way", isOn: Binding(
                        get: { stormNotifications ?? AlertNotifier.stormEnabled },
                        set: { stormNotifications = $0 }))
                        .onChange(of: stormNotifications) { _, on in
                            guard on == true else { return }
                            Task {
                                let allowed = await AlertNotifier.requestPermission()
                                notificationsDenied = !allowed
                                if allowed { AlertNotifier.schedule(); BackgroundLocation.shared.start() } else { stormNotifications = false }
                            }
                        }
                    Toggle("Frost tonight", isOn: $frostNotifications)
                        .onChange(of: frostNotifications) { _, on in
                            guard on else { return }
                            Task {
                                let allowed = await AlertNotifier.requestPermission()
                                notificationsDenied = !allowed
                                if allowed { AlertNotifier.schedule(); BackgroundLocation.shared.start() } else { frostNotifications = false }
                            }
                        }
                    Toggle("Freezing rain, icy roads and snow tonight", isOn: $winterNotifications)
                        .onChange(of: winterNotifications) { _, on in
                            guard on else { return }
                            Task {
                                let allowed = await AlertNotifier.requestPermission()
                                notificationsDenied = !allowed
                                if allowed { AlertNotifier.schedule(); BackgroundLocation.shared.start() } else { winterNotifications = false }
                            }
                        }
                    Toggle("Morning briefing (7:30 AM)", isOn: $morningBriefing)
                        .onChange(of: morningBriefing) { _, on in
                            guard on else { return }
                            Task {
                                let allowed = await AlertNotifier.requestPermission()
                                notificationsDenied = !allowed
                                if allowed { AlertNotifier.schedule(); BackgroundLocation.shared.start() } else { morningBriefing = false }
                            }
                        }
                    Picker("Rain & storm frequency", selection: $notificationFrequency) {
                        ForEach(AlertNotifier.Frequency.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                    }
                    Toggle("Quiet hours (10 PM – 7 AM)", isOn: $quietHoursEnabled)
                    if quietHoursEnabled {
                        Toggle("Allow severe weather alerts", isOn: $quietHoursAllowSevere)
                    }
                    Picker("Wind gust alert", selection: $thresholdGustKmh) {
                        Text("Off").tag(0.0)
                        Text("40+ km/h").tag(40.0)
                        Text("50+ km/h").tag(50.0)
                        Text("60+ km/h").tag(60.0)
                    }
                    Picker("Muggy dew point alert", selection: $thresholdDewPointC) {
                        Text("Off").tag(0.0)
                        Text("18+ °C").tag(18.0)
                        Text("20+ °C").tag(20.0)
                        Text("22+ °C").tag(22.0)
                    }
                    Picker("AQHI alert", selection: $thresholdAqhi) {
                        Text("Off").tag(0.0)
                        Text("5+ (Moderate)").tag(5.0)
                        Text("7+ (High)").tag(7.0)
                        Text("9+ (Very High)").tag(9.0)
                    }
                } header: {
                    header("Notifications", "bell.fill")
                } footer: {
                    if notificationsDenied {
                        Text("Notifications are turned off for Khan Weather. Turn them on in the iPhone Settings app, under Notifications.")
                    } else {
                        Text("Alerts come from Environment Canada, the US National Weather Service and Germany's DWD, for your location and saved places. Heads-ups are for where you are, planned up to 24 hours ahead each time the app or widget runs.")
                    }
                }
                Section {
                    statusSummary
                    statusRow("Notifications allowed", permissionText, ok: permissionOK)
                    statusRow("Background App Refresh", backgroundRefreshText, ok: UIApplication.shared.backgroundRefreshStatus == .available)
                    if ProcessInfo.processInfo.isLowPowerModeEnabled {
                        statusRow("Low Power Mode", "On (pauses checks)", ok: false)
                    }
                    statusRow("Location access", locationText, ok: locationAlways)
                    statusRow("Last background check", lastCheckText, ok: backgroundChecksOK)
                    Button(testSending ? "Sending…" : "Send a test notification") {
                        testSending = true
                        testMessage = "Sent. It arrives in \(Int(AlertNotifier.testDelay)) seconds; you can lock the phone to watch for it."
                        Task {
                            let result = await AlertNotifier.sendTest()
                            await refreshPermission()
                            testSending = false
                            switch result {
                            case .delivered:
                                testMessage = "iOS delivered the test notification. If no banner or sound came, a Focus such as Sleep or Do Not Disturb is holding it: swipe down for Notification Center, and add Khan Weather to the Focus's allowed apps in Settings > Focus."
                            case .notDelivered:
                                testMessage = "iOS didn't deliver the test notification. Check Settings > Notifications > Khan Weather and make sure Allow Notifications is on."
                            case .failed(let error):
                                testMessage = "iOS refused the notification: \(error)"
                            }
                        }
                    }
                    .disabled(testSending)
                    if let testMessage {
                        Text(testMessage).font(.footnote).foregroundStyle(.secondary)
                    }
                    if !locationAlways && locationAuthorization != .denied {
                        Button("Allow location Always") { BackgroundLocation.shared.requestAlways() }
                    }
                    if !permissionOK || !locationAlways || UIApplication.shared.backgroundRefreshStatus != .available {
                        Button("Open iPhone Settings for Khan Weather") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                    }
                } header: {
                    header("Notification status", "bell.badge.fill")
                        .id("notificationStatus")
                } footer: {
                    Text("A free Apple ID has no push, so checks run when iOS wakes the app: Background App Refresh, moving about 500 m with location on Always, and each widget refresh. Swiping the app away stops checks until you open it again.")
                }
                Section {
                    Picker("Big number shows", selection: $mainTemperature) {
                        ForEach(MainTemperature.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                    }
                    Picker("Hourly forecast", selection: $hourlyCount) {
                        Text("24 hours").tag(24)
                        Text("48 hours").tag(48)
                    }
                    Toggle("Today's details", isOn: $showDetails)
                    Toggle("Outdoor wellbeing (air, pollen and UV)", isOn: $showAirQuality)
                } header: {
                    header("Main screen", "house.fill")
                } footer: {
                    Text("Today's details shows pressure, UV, visibility, dew point, gusts, sunrise and sunset under the current conditions.")
                }
            Section {
                Toggle("Home weather stations", isOn: $useHyperlocalPWS)
            } header: {
                header("Observations", "sensor.fill")
            } footer: {
                Text("Uses nearby personal weather stations when there are some, otherwise official stations. Widgets have their own switch under Edit Widget.")
            }
                Section {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(Appearance.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                    }
                    Picker("Time format", selection: $clock) {
                        ForEach(ClockStyle.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                    }
                } header: {
                    header("Display", "paintpalette.fill")
                }
                Section {
                    Button("Reset to defaults", role: .destructive, action: reset)
                }
                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    LabeledContent("Build", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")
                    Link("Forecast and air quality: Open-Meteo.com (CC BY 4.0)", destination: URL(string: "https://open-meteo.com/")!)
                    Link("Canada: Environment and Climate Change Canada", destination: URL(string: "https://weather.gc.ca/")!)
                    Link("US: National Weather Service", destination: URL(string: "https://www.weather.gov/")!)
                    Link("US airport forecasts: NOAA LAMP and MOS via Iowa Environmental Mesonet", destination: URL(string: "https://mesonet.agron.iastate.edu/mos/")!)
                    Link("Germany: Deutscher Wetterdienst via Bright Sky", destination: URL(string: "https://brightsky.dev/")!)
                    Link("Airports: NOAA Aviation Weather Center", destination: URL(string: "https://aviationweather.gov/")!)
                    Link("Personal weather stations: Netatmo", destination: URL(string: "https://weathermap.netatmo.com/")!)
                } header: {
                    header("About", "info.circle.fill")
                }
            }
            .toggleStyle(SwitchToggleStyle(tint: Brand.gold))
            .fontDesign(.rounded)
            .task {
                // CI screenshots: "-settingsScreen YES" opens Settings at Notification status.
                if UserDefaults.standard.bool(forKey: "settingsScreen") {
                    try? await Task.sleep(for: .milliseconds(600))
                    proxy.scrollTo("notificationStatus", anchor: .top)
                }
            }
            .task { await refreshPermission() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await refreshPermission() } }
            }
            .onReceive(NotificationCenter.default.publisher(for: .locationAuthorizationChanged)) { _ in
                locationAuthorization = BackgroundLocation.shared.authorization
            }
            .navigationTitle("Settings")
            .onDisappear { AlertNotifier.publishSwitches() }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
          }
        }
        .preferredColorScheme(Appearance(rawValue: appearance)?.colorScheme)
    }

    /// Section header with a gold icon, like the Customize screen and the Android app.
    private func header(_ title: String, _ systemImage: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(Brand.gold)
        }
    }

    private var backgroundChecksOK: Bool {
        AlertNotifier.lastBackgroundCheck.map { -$0.timeIntervalSinceNow < 6 * 3600 } ?? false
    }

    /// One line on top of Notification status: all good, or how many things need a look.
    private var statusSummary: some View {
        let problems = [permissionOK, UIApplication.shared.backgroundRefreshStatus == .available, locationAlways,
                        backgroundChecksOK, !ProcessInfo.processInfo.isLowPowerModeEnabled].filter { !$0 }.count
        return HStack(spacing: 12) {
            Image(systemName: problems == 0 ? "checkmark.seal.fill" : "exclamationmark.circle.fill")
                .font(.title2)
                .foregroundStyle(problems == 0 ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(problems == 0 ? "All set" : (problems == 1 ? "1 thing needs a look" : "\(problems) things need a look"))
                    .font(.headline)
                Text(problems == 0 ? "Alerts and heads-ups can reach you." : "Notifications may arrive late or not at all.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    /// Label on the left, tick or warning and the value on the right. Built by hand: a Label inside
    /// LabeledContent was measured one letter wide on iOS 26, so each row grew hundreds of points tall
    /// with empty space under it (seen on Saad's iPhone, Dec 2026).
    private func statusRow(_ label: String, _ value: String, ok: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .layoutPriority(1)
            Spacer(minLength: 8)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .imageScale(.small)
                Text(value)
                    .multilineTextAlignment(.trailing)
            }
            .foregroundStyle(ok ? .green : .orange)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var backgroundRefreshText: String {
        switch UIApplication.shared.backgroundRefreshStatus {
        case .available: return "On"
        case .denied: return "Off"
        case .restricted: return "Restricted"
        @unknown default: return "Unknown"
        }
    }

    private var lastCheckText: String {
        guard let last = AlertNotifier.lastBackgroundCheck else { return "Never yet" }
        let when = last.formatted(.relative(presentation: .named))
        return AlertNotifier.lastBackgroundReason.map { "\(when), \($0)" } ?? when
    }

    private var locationAlways: Bool { locationAuthorization == .authorizedAlways }

    private var locationText: String {
        switch locationAuthorization {
        case .authorizedAlways: return "Always"
        case .authorizedWhenInUse: return "While Using"
        case .denied: return "Off"
        case .restricted: return "Restricted"
        case .notDetermined: return "Not asked yet"
        @unknown default: return "Unknown"
        }
    }

    private func refreshPermission() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            let banners = settings.alertSetting == .enabled || settings.lockScreenSetting == .enabled || settings.notificationCenterSetting == .enabled
            permissionText = banners ? "Yes" : "Yes, but hidden"
            permissionOK = banners
        case .denied:
            permissionText = "No"
            permissionOK = false
        case .notDetermined:
            permissionText = "Not asked yet"
            permissionOK = false
        @unknown default:
            permissionText = "Unknown"
            permissionOK = false
        }
    }

    private func reset() {
        let units = UnitSettings.deviceDefault
        temperature = units.temperature.rawValue
        wind = units.wind.rawValue
        precipitation = units.precipitation.rawValue
        pressure = units.pressure.rawValue
        distance = units.distance.rawValue
        appearance = Appearance.system.rawValue
        clock = ClockStyle.automatic.rawValue
        mainTemperature = MainTemperature.actual.rawValue
        hourlyCount = 24
        showDetails = true
        showAirQuality = true
        useHyperlocalPWS = ObservationSource.hyperlocalDefault
    }
}

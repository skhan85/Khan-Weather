import SwiftUI
import WeatherCore

struct ContentView: View {
    @StateObject private var model = WeatherViewModel()
    @StateObject private var places = SavedPlacesStore()
    @State private var showingPlaces = false
    @State private var showingSettings = false
    @State private var showingTravel = false
    @State private var showingRadar = false
    @State private var pendingTravelRoute: SavedTravelRoute?
    @State private var lastReload: Date = .distantPast
    // Watched so the forecast redraws when units change in Settings.
    @AppStorage(UnitSettings.temperatureKey) private var temperatureUnit = TemperatureUnit.celsius.rawValue
    @AppStorage(UnitSettings.windKey) private var windUnit = WindUnit.kmh.rawValue
    @AppStorage(UnitSettings.precipitationKey) private var precipitationUnit = PrecipitationUnit.metric.rawValue
    @AppStorage(UnitSettings.pressureKey) private var pressureUnit = PressureUnit.kPa.rawValue
    @AppStorage(UnitSettings.distanceKey) private var distanceUnit = DistanceUnit.km.rawValue
    @AppStorage(DisplaySettings.appearanceKey) private var appearance = Appearance.system.rawValue
    @AppStorage(DisplaySettings.clockKey) private var clock = ClockStyle.automatic.rawValue
    @AppStorage(DisplaySettings.mainTemperatureKey) private var mainTemperature = MainTemperature.actual.rawValue
    @AppStorage(DisplaySettings.hourlyCountKey) private var hourlyCount = 24
    @AppStorage(DisplaySettings.showDetailsKey) private var showDetails = true
    @AppStorage(DisplaySettings.showAirQualityKey) private var showAirQuality = true
    @AppStorage(ObservationSource.hyperlocalKey) private var useHyperlocalPWS = ObservationSource.hyperlocalDefault
    // bool(forKey:) also reads "-unitsChosen YES" from the launch arguments (CI screenshots).
    @State private var unitsChosen = UserDefaults.standard.bool(forKey: UnitSettings.chosenKey)
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        // Travel opens from a car button at the top instead of a tab bar, so the forecast gets the
        // whole screen (Saad, 2026-12-27).
        weatherTab
        .tint(.white)
        .preferredColorScheme(Appearance(rawValue: appearance)?.colorScheme)
        .task { await reload() }
        .onAppear {
            // CI screenshots: "-settingsScreen YES" opens Settings.
            if UserDefaults.standard.bool(forKey: "settingsScreen") { showingSettings = true }
        }
        .onOpenURL { url in
            switch url.host {
            case "radar": showingRadar = true
            case "travel": showingTravel = true
            case "settings": showingSettings = true
            default: break
            }
        }
        .onChange(of: places.selectedID) { _, _ in
            Task { await reload() }
        }
        .onChange(of: useHyperlocalPWS) { _, _ in Task { await reload() } }
        .onChange(of: scenePhase) { _, phase in
            // Coming back within two minutes doesn't refetch (Open-Meteo answers HTTP 429 when hit too often).
            if phase == .active, Date().timeIntervalSince(lastReload) > 120 { Task { await reload() } }
        }
    }

    private var weatherTab: some View {
        NavigationStack {
            Group {
                switch model.state {
                case .loading:
                    ProgressView("Getting your weather…")
                        .tint(.white)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Couldn't load weather", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try again") { Task { await reload() } }
                            .buttonStyle(.bordered)
                    }
                case .loaded(let forecast):
                    VStack(spacing: 0) {
                        if let pinned = firstPinnedTravelRoute {
                            let cached = TravelWeatherView.loadCachedReport(id: pinned.id)
                            Button {
                                pendingTravelRoute = pinned
                                showingTravel = true
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "car.fill")
                                        .font(.caption)
                                        .foregroundStyle(.yellow)
                                    Text("\(pinned.originName) → \(pinned.destName)")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Spacer()
                                    if let s = cached?.summary {
                                        Text(TravelFormatting.durationText(s.duration_s))
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.white)
                                        Circle()
                                            .fill(s.worst_hazard_level == "severe" ? Color.red : (s.worst_hazard_level == "moderate" ? Color.orange : (s.worst_hazard_level == "caution" ? Color.yellow : Color.green)))
                                            .frame(width: 7, height: 7)
                                    }
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.white.opacity(0.75))
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.14), lineWidth: 1))
                                .padding(.horizontal, 16)
                                .padding(.top, 6)
                            }
                            .buttonStyle(.plain)
                        }
                        ForecastList(forecast: forecast,
                                     alerts: model.alerts,
                                     airQuality: model.airQuality,
                                     normals: model.normals,
                                     placeName: model.placeName,
                                     isSavedPlace: places.selected != nil,
                                     attribution: model.provider.attribution,
                                     usingFallbackLocation: model.usingFallbackLocation,
                                     isRefreshing: model.isRefreshing,
                                     ownReport: places.selected == nil ? model.activeOwnReport : nil,
                                     // Reports are for where you're standing, so only on Current location.
                                     onReport: places.selected == nil && !model.usingFallbackLocation
                                         ? { model.report($0) } : nil,
                                     onUndoReport: { model.undoReport() },
                                     compareSummary: places.pinnedCompare.flatMap { p in
                                         model.cachedForecast(for: p).map {
                                             CommuteCompare.summarize(primaryName: model.placeName ?? "Here", primary: forecast, compareName: p.name, compare: $0)
                                         }
                                     })
                            .id([temperatureUnit, windUnit, precipitationUnit, pressureUnit, distanceUnit, clock,
                                 mainTemperature, String(hourlyCount)].joined(separator: "-"))
                            .refreshable { await reload() }
                            .transition(.opacity)
                    }
                }
            }
            .animation(.easeInOut(duration: 0.2), value: stateKey)
            .skyBackground(sky.condition, isDay: sky.isDay)
            .tint(.white)
            .navigationTitle("Khan Weather")
            .navigationBarTitleDisplayMode(.inline)
            // Back buttons on the hour and day screens show just a white arrow, not "Khan Weather".
            .toolbarRole(.editor)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Image("Logo")
                        .resizable()
                        .frame(width: 30, height: 30)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(.white.opacity(0.35), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                        .accessibilityLabel("Khan Weather")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button { showingSettings = true } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                    .tint(.white)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingTravel = true } label: {
                        Label("Travel", systemImage: "car.fill")
                    }
                    .tint(.white)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Place", selection: $places.selectedID) {
                            Label("Current location", systemImage: "location.fill").tag(UUID?.none)
                            ForEach(places.places) { place in
                                Text(place.name).tag(UUID?.some(place.id))
                            }
                        }
                        Divider()
                        Button { showingPlaces = true } label: {
                            Label("Add or edit places", systemImage: "pencil")
                        }
                    } label: {
                        Label("Places", systemImage: places.selected == nil ? "location.circle" : "mappin.circle")
                    }
                    .tint(.white)
                }
            }
            .navigationDestination(isPresented: $showingTravel) {
                TravelWeatherView(
                    currentLocation: deviceCoord,
                    currentPlaceName: places.selected == nil ? model.placeName : "Current Location",
                    places: places,
                    pendingRoute: $pendingTravelRoute
                )
            }
            .navigationDestination(isPresented: $showingRadar) {
                if case .loaded(let forecast) = model.state {
                    RadarMapView(center: forecast.location, timeZone: forecast.timeZone)
                }
            }
            .sheet(isPresented: $showingPlaces) {
                PlacesView(store: places) { model.cachedPreview(for: $0) }
                    .tint(.blue)
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView()
                    .tint(.blue)
            }
            // The first time the app opens: which units to use.
            .fullScreenCover(isPresented: Binding(get: { !unitsChosen }, set: { if !$0 { unitsChosen = true } })) {
                UnitsWelcomeView()
            }
        }
        .tint(.white)
    }

    private var firstPinnedTravelRoute: SavedTravelRoute? {
        guard let data = UserDefaults.standard.data(forKey: TravelWeatherView.savedRoutesKey),
              let routes = try? JSONDecoder().decode([SavedTravelRoute].self, from: data) else { return nil }
        return routes.first(where: \.pinned)
    }

    private var deviceCoord: Coordinate? {
        if let a = UserDefaults.standard.array(forKey: LocationManager.lastFixKey) as? [Double], a.count == 2 {
            return Coordinate(latitude: a[0], longitude: a[1])
        }
        if places.selected == nil, case .loaded(let f) = model.state { return f.location }
        return nil
    }

    /// The sky to draw: the current conditions once loaded, a soft day sky before that.
    private var sky: (condition: WeatherCondition, isDay: Bool) {
        if case .loaded(let f) = model.state { return (f.current.condition, f.current.isDay) }
        return (.partlyCloudy, true)
    }

    private var stateKey: String {
        switch model.state {
        case .loading: return "loading"
        case .failed: return "failed"
        case .loaded: return "loaded"
        }
    }

    private func reload() async {
        lastReload = Date()
        model.onCurrentLocation = { AlertNotifier.rememberCurrentLocation($0) }
        await model.refresh(place: places.selected)
        AlertNotifier.markSeen(model.alerts)
        // After a failed load, skip the widget reload and prefetch: more requests would only add to a 429.
        guard case .loaded(let f) = model.state else { return }
        if places.selected == nil { await AlertNotifier.planHeadsUps(using: f, foreground: true) }
        // Warm up the saved places so the first switch to one is quick.
        Task { await model.prefetch(places.places) }
    }
}

private struct ForecastList: View {
    let forecast: Forecast
    let alerts: [WeatherAlert]
    let airQuality: AirQuality?
    var normals: ClimateNormals? = nil
    let placeName: String?
    let isSavedPlace: Bool
    let attribution: String
    let usingFallbackLocation: Bool
    var isRefreshing = false
    /// This phone's report the Now card is showing.
    var ownReport: ConditionReport? = nil
    /// nil hides the "What's it doing?" button (saved places, or no real location).
    var onReport: ((ReportKind) -> Void)? = nil
    var onUndoReport: () -> Void = {}
    var compareSummary: CommuteCompare.Summary? = nil
    @State private var showingReport = false
    @State private var selectedActivity: ActivityWindow? = nil
    @State private var showExtendedDays = false
    @AppStorage(DisplaySettings.hourlyCountKey) private var hourlyCount = 24
    @AppStorage(DisplaySettings.showDetailsKey) private var showDetails = true
    @AppStorage(DisplaySettings.showAirQualityKey) private var showAirQuality = true
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// iPad (and other wide windows): two columns side by side, each scrolling on its own.
    /// In Split View or Slide Over the window turns compact and goes back to one column.
    private var twoColumns: Bool { sizeClass == .regular }

    /// Short credit line; the full credits are one tap away.
    private var sourceNames: String {
        "Sources: " + Credits.shortNames(forecast: forecast, alerts: alerts).joined(separator: ", ")
    }

    /// The next hours, with "Now" showing the same temperature as the Now card
    /// (which may come from a nearby station rather than the forecast model).
    private var hoursStartingNow: [HourlyForecast] {
        forecast.hoursStartingNow(count: hourlyCount)
    }
    /// Daily rows as displayed: today's low is tonight's low, the same on every screen and the widget.
    private var days: [DailyForecast] { forecast.displayDaily() }
    private var todayDisplay: DailyForecast? { forecast.displayDay() }
    /// Normals for this spot only (never the previous place's).
    private var localNormals: ClimateNormals? {
        guard let normals, normals.covers(forecast.location) else { return nil }
        return normals
    }
    private func normalHigh(_ day: DailyForecast) -> Double? {
        localNormals?.normal(for: day.date, timeZone: forecast.timeZone)?.high
    }
    /// "6° warmer than usual · normal high 7°" for today, from the same high as the chip.
    private var vsNormal: (text: String, trend: Int)? {
        guard let today = todayDisplay, let normal = normalHigh(today) else { return nil }
        return (NormalComparison.shortText(high: today.high, normalHigh: normal),
                NormalComparison.trend(high: today.high, normalHigh: normal))
    }

    var body: some View {
        Group {
            if twoColumns {
                HStack(alignment: .top, spacing: 0) {
                    column { nowSections }
                    column { forecastSections }
                }
            } else {
                column { nowSections; forecastSections }
            }
        }
        .task(id: forecast.observation?.observedAt ?? forecast.fetchedAt) {
            // Keep score of the models for where the user actually is, not saved places.
            guard !isSavedPlace, !usingFallbackLocation else { return }
            await AccuracyTracker.update(location: forecast.location, timeZone: forecast.timeZone,
                                        observation: forecast.observation,
                                        shownTemperature: forecast.current.temperature,
                                        appTomorrow: forecast.appTomorrow())
        }
        .task(id: "\(forecast.fetchedAt.timeIntervalSince1970)|\(forecast.nowcastEvidence?.reportTime?.timeIntervalSince1970 ?? 0)") {
            // Next 2 hours scorecard, for where the user actually is (see RainScorecard).
            guard !isSavedPlace, !usingFallbackLocation else { return }
            RainScorecardStore.record(forecast)
        }
        .fontDesign(.rounded)
        .onAppear {
            // CI screenshots: "-showReportSheet YES" opens the sheet.
            if onReport != nil, UserDefaults.standard.bool(forKey: "showReportSheet") { showingReport = true }
        }
        .sheet(isPresented: $showingCustomize) {
            CustomizeHomeView()
                .tint(Brand.gold)
        }
        .onAppear {
            // CI screenshots: "-customizeScreen YES" opens Customize weather screen.
            if UserDefaults.standard.bool(forKey: "customizeScreen") { showingCustomize = true }
        }
        .sheet(isPresented: $showingReport) {
            ReportSheet(isDay: forecast.current.isDay, current: ownReport?.kind) { kind in
                onReport?(kind)
                showingReport = false
            }
            .presentationDetents([.medium, .large])
            .tint(.blue)
        }
        .sheet(item: $selectedActivity) { w in
            ActivityWindowsDetailSheet(
                selectedKind: w.kind,
                windows: ActivityWindows.best(forecast: forecast, airQuality: airQuality),
                forecast: forecast,
                airQuality: airQuality
            )
            .tint(.blue)
        }
        .task(id: forecast.fetchedAt) {
            let storms = forecast.current.condition.isPrecipitation
                || forecast.current.condition == .thunderstorm
                || forecast.radar?.isPrecipitating == true
            let cold = forecast.current.temperature <= 3
            hazards = await RelayExtrasProvider().hazards(near: forecast.location, storms: storms, cold: cold)
        }
    }

    private func column<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        List { content() }
            .listSectionSpacing(14)
            // Less empty sky between the top buttons and the Now card.
            .contentMargins(.top, 6, for: .scrollContent)
    }

    /// Live radar loop, with any storm heading this way.
    private var radarSection: some View {
        Section {
            NavigationLink {
                RadarMapView(center: forecast.location, timeZone: forecast.timeZone)
            } label: {
                RadarPreviewCard(center: forecast.location, timeZone: forecast.timeZone, refreshKey: forecast.fetchedAt)
            }
        } header: {
            SkySectionHeader(title: "Radar", systemImage: "dot.radiowaves.left.and.right")
        }
        .glassRow()
    }

    @State private var hazards: RelayHazards?

    @AppStorage(HomeLayout.orderKey) private var orderText = ""
    @AppStorage(HomeLayout.hiddenKey) private var hiddenText = ""
    @State private var showingCustomize = false

    /// The cards under Now, in this person's order, without the ones they hid.
    private var cards: [HomeCard] {
        let hidden = HomeLayout.hidden(hiddenText)
        return HomeLayout.order(orderText).filter { card in
            switch card {
            case .details: return showDetails
            case .airQuality: return showAirQuality
            default: return !hidden.contains(card)
            }
        }
    }

    /// Alerts, now, the next hours: the left column on iPad.
    @ViewBuilder private var nowSections: some View {
        topSections
        ForEach(twoColumns ? cards.filter(\.leftColumn) : cards) { card in
            cardSection(card)
        }
    }

    /// Days, details, air and sources: the right column on iPad.
    @ViewBuilder private var forecastSections: some View {
        if twoColumns {
            ForEach(cards.filter { !$0.leftColumn }) { card in
                cardSection(card)
            }
        }
        customizeButton
            Section {
                NavigationLink {
                    SourcesView(forecast: forecast, alerts: alerts, isSavedPlace: isSavedPlace)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sourceNames)
                            .font(.footnote)
                        Text("Updated \(TimeText.time(forecast.fetchedAt, .current))")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.82))
                    }
                }
            }
            .glassRow()
    }

    private var customizeButton: some View {
        Section {
            Button {
                showingCustomize = true
            } label: {
                Label {
                    Text("Customize weather screen").font(.subheadline.weight(.semibold))
                } icon: {
                    Image(systemName: "slider.horizontal.3").foregroundStyle(Brand.gold)
                }
                .frame(maxWidth: .infinity)
            }
            .foregroundStyle(.white)
        }
        .glassRow()
    }

    /// Banners, notes and the Now card: always first.
    @ViewBuilder private var topSections: some View {
            if let banners = hazards?.banners, !banners.isEmpty {
                Section {
                    ForEach(banners) { b in
                        Label(b.text, systemImage: b.icon)
                            .font(.footnote.weight(.semibold))
                    }
                }
                .glassRow()
            }
            if usingFallbackLocation {
                Section {
                    Label("Location is off, so this shows Toronto. Turn on location in Settings for weather where you are.",
                          systemImage: "location.slash")
                        .font(.footnote)
                }
                .glassRow()
            }

            if Date().timeIntervalSince(forecast.fetchedAt) > 45 * 60 {
                Section {
                    Label(isRefreshing
                          ? "Updating. This is the forecast from \(TimeText.dayAndTime(forecast.fetchedAt, forecast.timeZone))."
                          : "Couldn't refresh. This is the forecast from \(TimeText.dayAndTime(forecast.fetchedAt, forecast.timeZone)); pull down to try again.",
                          systemImage: "clock.arrow.circlepath")
                        .font(.footnote)
                }
                .glassRow()
            }

            Section {
                CurrentConditionsView(current: forecast.current, placeName: placeName, isSavedPlace: isSavedPlace,
                                      observation: forecast.observation, timeZone: forecast.timeZone,
                                      skySource: forecast.skySource,
                                      reportCheck: forecast.nowcastEvidence?.reportCheck,
                                      today: todayDisplay, outlook: headline,
                                      wear: WhatToWear.tip(current: forecast.current,
                                                           upcoming: Array(forecast.hoursStartingNow(count: 13).dropFirst()),
                                                           hourText: { TimeText.hour($0, forecast.timeZone) }),
                                      trend: trend,
                                      vsNormal: vsNormal,
                                      vsYesterday: forecast.changeSinceYesterday().map {
                                          (YesterdayComparison.shortText($0), YesterdayComparison.trend($0))
                                      },
                                      alerts: alerts,
                                      ownReport: ownReport,
                                      onReportTap: onReport == nil ? nil : { showingReport = true },
                                      onUndoReport: onUndoReport)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            if let compare = compareSummary {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(compare.headline)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Brand.gold)
                        HStack(spacing: 12) {
                            compareColumn(name: compare.primaryName, temp: compare.primaryTemp,
                                          condition: compare.primaryCondition, isDay: compare.primaryIsDay,
                                          pop: compare.primaryPrecipChance)
                            Divider().overlay(.white.opacity(0.2))
                            compareColumn(name: compare.compareName, temp: compare.compareTemp,
                                          condition: compare.compareCondition, isDay: compare.compareIsDay,
                                          pop: compare.comparePrecipChance)
                        }
                    }
                    .padding(.vertical, 2)
                } header: {
                    SkySectionHeader(title: "Quick compare", systemImage: "arrow.left.arrow.right")
                }
                .glassRow()
            }
    }

    private func compareColumn(name: String, temp: Double, condition: WeatherCondition, isDay: Bool, pop: Double?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.82))
                .lineLimit(1)
            HStack(spacing: 6) {
                Image(systemName: condition.symbolName(isDay: isDay))
                    .symbolRenderingMode(.multicolor)
                Text(WeatherFormat.temperature(temp))
                    .font(.headline.weight(.semibold))
                    .monospacedDigit()
                if let pop, pop >= 10 {
                    Text("\(Int(pop.rounded()))%")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.cyan)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.cyan.opacity(0.18), in: Capsule())
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func hourText(_ d: Date) -> String { TimeText.hour(d, forecast.timeZone) }
    /// The pill: the most notable thing now or coming.
    private var headline: String? { Outlook.headline(forecast, hourText: hourText) }
    /// The temperature outlook (under the pill when the headline is about something else) and
    /// any dry window on a wet day.
    private var trend: String? {
        let t = Outlook.text(forecast, hourText: hourText)
        let parts = [
            t == headline ? nil : t,
            Outlook.dryWindow(forecast, hourText: hourText)
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    @ViewBuilder private func cardSection(_ card: HomeCard) -> some View {
        switch card {
        case .nextTwoHours:
            nextTwoHoursSection
        case .todayTonight:
            let parts = forecast.dayParts()
            if parts.count == 4 {
                Section {
                    DayPartsView(parts: parts)
                } header: {
                    SkySectionHeader(title: "Today and tonight", systemImage: "sun.and.horizon")
                }
                .glassRow()
            }
        case .hourly:
            Section {
                HourlyCurve(hours: hoursStartingNow, timeZone: forecast.timeZone)
                    // A new forecast starts the strip back at "now" instead of keeping an old scroll position.
                    .id(forecast.fetchedAt)
            } header: {
                SkySectionHeader(title: "Next \(hourlyCount) hours", systemImage: "clock")
            }
            .glassRow()
        case .weekend:
            Section {
                NavigationLink {
                    WeekendView(forecast: forecast)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "sun.max.fill")
                            .foregroundStyle(Color(red: 1.0, green: 0.82, blue: 0.28))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Weekend forecast")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text("Fri–Sun · Morn / Aft / Eve / Night")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.68))
                        }
                        Spacer()
                    }
                    .padding(.vertical, 2)
                }
            }
            .glassRow()
        case .daily:
            dailySection
        case .radar:
            radarSection
        case .details:
                Section {
                    TodayDetailsView(forecast: forecast)
                } header: {
                    SkySectionHeader(title: "Today", systemImage: "sun.horizon")
                }
                .glassRow()
        case .airQuality:
            outdoorWellbeingSection
        }
    }

    /// The daily list. The days and their range are worked out once per redraw (each costs a pass
    /// over every hour), and each day's page is built only when it opens.
    @ViewBuilder private var dailySection: some View {
        let tz = forecast.timeZone
        let days = self.days
        let weekLow = days.map(\.low).min() ?? 0
        let weekHigh = days.map(\.high).max() ?? 0
        Section {
            if let week = WeekOutlook.text(days, timeZone: tz) {
                Label {
                    Text(week).font(.subheadline.weight(.semibold))
                } icon: {
                    Image(systemName: "text.line.first.and.arrowtriangle.forward").foregroundStyle(Brand.gold)
                }
                .padding(.vertical, 2)
            }
            ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
                if index == OpenMeteoProvider.lessCertainFrom {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { showExtendedDays.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Label("Days \(OpenMeteoProvider.lessCertainFrom + 1)–\(days.count) · Further out, so less certain", systemImage: "binoculars")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.75))
                            Spacer()
                            Image(systemName: showExtendedDays ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.6))
                        }
                        .padding(.top, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .sensoryFeedback(.selection, trigger: showExtendedDays)
                    .accessibilityLabel(showExtendedDays ? "Hide days \(OpenMeteoProvider.lessCertainFrom + 1) to \(days.count)" : "Show days \(OpenMeteoProvider.lessCertainFrom + 1) to \(days.count)")
                }
                if index < OpenMeteoProvider.lessCertainFrom || showExtendedDays {
                    NavigationLink {
                        DayDetailDestination(forecast: forecast, day: day, index: index, normals: localNormals)
                    } label: {
                        DailyRow(day: day, isToday: index == 0, timeZone: forecast.timeZone,
                                 weekLow: weekLow, weekHigh: weekHigh,
                                 current: index == 0 ? forecast.current.temperature : nil,
                                 snowRange: forecast.likelySnow(for: day),
                                 normalTrend: normalHigh(day).map { NormalComparison.trend(high: day.high, normalHigh: $0) })
                            .opacity(index >= OpenMeteoProvider.lessCertainFrom ? 0.75 : 1)
                    }
                }
            }
            NavigationLink {
                MonthCalendarView(forecast: forecast, normals: localNormals)
            } label: {
                Label {
                    Text("Month at a glance").font(.subheadline.weight(.semibold))
                } icon: {
                    Image(systemName: "calendar").foregroundStyle(Brand.gold)
                }
            }
            // Yesterday's forecast against what was recorded, for where the user is (AccuracyTracker).
            if !isSavedPlace, !usingFallbackLocation, let line = AccuracyTracker.howWeDidLine(timeZone: tz) {
                NavigationLink {
                    AccuracyView()
                } label: {
                    Label {
                        Text(line).font(.subheadline.weight(.semibold))
                    } icon: {
                        Image(systemName: "target").foregroundStyle(Brand.gold)
                    }
                }
            }
        } header: {
            SkySectionHeader(title: "\(forecast.daily.count)-day forecast", systemImage: "calendar")
        }
        .glassRow()
    }

    /// Outdoor wellbeing: air quality and the sun together, shown when either is known.
    @ViewBuilder private var outdoorWellbeingSection: some View {
        let tz = forecast.timeZone
        let rest = forecast.restOfTodayHours()
        let uvNow = forecast.hour()?.uvIndex
        let uvPeak = rest.compactMap(\.uvIndex).max()
        let hasAir = airQuality?.usAQI != nil || airQuality?.aqhi != nil
        let windows = ActivityWindows.best(forecast: forecast, airQuality: airQuality)
        if showAirQuality, hasAir || uvNow != nil || uvPeak != nil || !windows.isEmpty {
            Section {
                if hasAir || uvNow != nil || uvPeak != nil {
                    OutdoorWellbeingView(air: airQuality, uvNow: uvNow, uvPeak: uvPeak,
                                         uvNote: DetailNotes.uv(hours: rest, hourText: { TimeText.hour($0, tz) }))
                }
                if !windows.isEmpty {
                    ActivityWindowsView(windows: windows, timeZone: tz) { selectedActivity = $0 }
                }
            } header: {
                SkySectionHeader(title: "Outdoor wellbeing", systemImage: "figure.walk")
            }
            .glassRow()
        }
    }

    /// Next 2 hours: the rain or snow line, or how long it stays dry, with what each source says.
    @ViewBuilder private var nextTwoHoursSection: some View {
        let nowcast = forecast.nowcast()
        let dry = nowcast == nil ? forecast.dryHeadline() : nil
        if nowcast != nil || dry != nil {
            Section {
                let tz = forecast.timeZone
                NextTwoHoursView(nowcast: nowcast, slots: forecast.nowcastSlots(), dryText: dry,
                                 chips: forecast.nowcastChips(),
                                 modelList: forecast.nowcastModelList(time: { TimeText.time($0, tz) }),
                                 stationList: forecast.nowcastStationList(time: { TimeText.time($0, tz) }),
                                 timeZone: tz)
            } header: {
                SkySectionHeader(title: "Next 2 hours", systemImage: "umbrella")
            }
            .glassRow()
        }
    }
}

/// One day in the 14-day list: weekday, icon, chance and amount of rain or snow, and the low-to-high bar.
struct DailyRow: View {
    let day: DailyForecast
    let isToday: Bool
    let timeZone: TimeZone
    let weekLow: Double
    let weekHigh: Double
    var current: Double?
    /// "2–5 cm" where the models differ on the day's snow.
    var snowRange: (lo: Double, hi: Double)? = nil
    /// +1 above normal, -1 below, 0 or nil: no arrow.
    var normalTrend: Int? = nil

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(isToday ? "Today" : day.date.formatted(Date.FormatStyle(timeZone: timeZone).weekday(.abbreviated)))
                    .font(.body.weight(.bold))
                    .foregroundStyle(isToday ? Brand.gold : .white)
                Text(day.date.formatted(Date.FormatStyle(timeZone: timeZone).month(.abbreviated).day()))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.6))
                if let confidence = day.confidence {
                    ConfidenceMark(confidence: confidence)
                }
            }
            .frame(width: 60, alignment: .leading)
            // The chance with the day's amount under it ("58%" over "1 mm"), so a likely but light
            // day reads as light at a glance (CP24's daily rows, Saad, 2026-12-12).
            VStack(spacing: 1) {
                IconBadge(condition: day.condition, size: 34, heavy: (day.rainSum ?? 0) >= 12, mixed: day.isMixedPrecipitation)
                PrecipChance(probability: day.precipitationProbability, kind: day.precipitationKind,
                             font: .caption2.weight(.semibold), showsIcon: false)
                if let totals = WeatherFormat.precipitationTotals(rainMm: day.rainSum, snowCm: day.snowfallSum,
                                                                  snowRange: snowRange) {
                    Text(totals.replacingOccurrences(of: ", ", with: "\n"))
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.82))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                }
            }
            .frame(width: 46)
            HStack(spacing: 1) {
                if let normalTrend, normalTrend != 0 {
                    Image(systemName: normalTrend > 0 ? "arrow.up" : "arrow.down")
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(normalTrend > 0 ? Brand.gold : Color(red: 0.62, green: 0.84, blue: 1))
                        .accessibilityLabel(normalTrend > 0 ? "Above normal" : "Below normal")
                }
                Text(WeatherFormat.temperature(day.high))
                    .font(.body.weight(.semibold))
            }
            .frame(width: 46, alignment: .trailing)
            TemperatureRangeBar(low: day.low, high: day.high, weekLow: weekLow, weekHigh: weekHigh, current: current)
            Text(WeatherFormat.temperature(day.low))
                .font(.body.weight(.medium))
                .foregroundStyle(.white.opacity(0.82))
                .frame(width: 36, alignment: .leading)
        }
        .padding(.vertical, 2)
    }
}

/// The Now card, compact: an alert strip on top (when there is one), then one row with the icon,
/// the big temperature and condition / feels like / today's high and low, then one sentence in a
/// pill. Tapping the pill opens the rest: what to wear, against normal and yesterday, humidity and
/// wind, and where the reading came from (Saad liked The Weather Network's layout, 2026-12-07).
struct CurrentConditionsView: View {
    let current: CurrentConditions
    var placeName: String?
    var isSavedPlace = false
    var observation: Observation?
    var timeZone: TimeZone = .current
    /// Where the sky (rain, cloud) came from; nil means the forecast.
    var skySource: String? = nil
    /// What the relay found when it looked again at this phone's "that's wrong" report.
    var reportCheck: String? = nil
    var today: DailyForecast? = nil
    /// "Cooling to 1° by 11 PM."
    var outlook: String? = nil
    /// "Warm jacket, and an umbrella from 1 PM."
    var wear: String? = nil
    /// "Cooling to a low of -1° by 6 am.", when the pill says something else.
    var trend: String? = nil
    /// "6° warmer than usual · normal high 7°", and +1/-1/0 for the icon.
    var vsNormal: (text: String, trend: Int)? = nil
    /// "5° colder than yesterday at this time", and +1/-1/0 for the icon.
    var vsYesterday: (text: String, trend: Int)? = nil
    /// Alerts for this place: a strip across the top of the card, tap for the full text.
    var alerts: [WeatherAlert] = []
    /// This phone's report the card is showing, for "You said Raining · Undo".
    var ownReport: ConditionReport? = nil
    /// nil hides the "What's it doing?" button.
    var onReportTap: (() -> Void)? = nil
    var onUndoReport: () -> Void = {}
    /// Design preview: show the card opened or closed regardless of the saved choice.
    var forceExpanded: Bool? = nil
    @AppStorage(DisplaySettings.mainTemperatureKey) private var mainTemperature = MainTemperature.actual.rawValue
    /// Remembered, so someone who likes the details open keeps them open.
    @AppStorage("nowCardExpanded") private var savedExpanded = false
    @State private var showingAlerts = false

    private var expanded: Bool { forceExpanded ?? savedExpanded }
    private var feelsFirst: Bool { mainTemperature == MainTemperature.feelsLike.rawValue }

    private var feelsText: String {
        let label = WeatherFormat.feelsLikeLabel(current.feelsLikeKind)
        if feelsFirst { return "Actual \(WeatherFormat.temperature(current.temperature))" }
        return label == "Feels like"
            ? "Feels \(WeatherFormat.temperature(current.feelsLike))"
            : "\(label) \(WeatherFormat.temperature(current.feelsLike))"
    }

    private var conditionText: String { observation?.conditionText ?? current.condition.description }

    /// The one sentence in the pill; the outlook, else the clothing tip.
    private var pillText: String? { outlook ?? wear }

    private var pillIcon: String {
        let t = (pillText ?? "").lowercased()
        if t.contains("thunder") { return "cloud.bolt.fill" }
        if t.contains("snow") || t.contains("flurr") { return "snowflake" }
        if t.contains("rain") || t.contains("drizzle") || t.contains("shower") || t.contains("umbrella") { return "umbrella.fill" }
        if t.contains("wind") || t.contains("gust") { return "wind" }
        if t.contains("cool") || t.contains("low of") || t.contains("drop") || t.contains("colder") { return "thermometer.low" }
        if t.contains("warm") || t.contains("high of") || t.contains("rising") { return "thermometer.high" }
        return "text.bubble.fill"
    }

    private var factChips: some View {
        HStack(alignment: .center, spacing: 8) {
            if let humidity = current.humidity {
                FactChip(text: WeatherFormat.percent(humidity), systemImage: "humidity.fill")
            }
            if let wind = current.windSpeed {
                FactChip(text: WeatherFormat.wind(wind), systemImage: "wind")
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let first = alerts.first {
                alertStrip(first)
            }
            VStack(alignment: .leading, spacing: 12) {
                header
                mainRow
                if pillText != nil || hasMore { pill }
                if expanded { details }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 16)
        }
        .foregroundStyle(.white)
        .fontDesign(.rounded)
        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
        .background {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.06)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous)
            .stroke(.white.opacity(0.3), lineWidth: 1))
        // No extra side padding: the list's own margin already insets it, so the Now card lines up
        // with the cards under it (it used to sit 16 pt narrower on each side).
        .sheet(isPresented: $showingAlerts) {
            AlertsSheet(alerts: alerts, timeZone: timeZone)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: ownReport?.kind)
    }

    private var shareSummary: String {
        let place = placeName ?? "Current location"
        let temp = WeatherFormat.temperature(current.temperature)
        var parts = ["\(place): \(temp), \(conditionText)"]
        if let today {
            parts.append("H \(WeatherFormat.temperature(today.high)) / L \(WeatherFormat.temperature(today.low))")
        }
        if let pillText { parts.append(pillText) }
        return parts.joined(separator: " · ")
    }

    private var hasMore: Bool { trend != nil || wear != nil || vsNormal != nil || vsYesterday != nil || current.humidity != nil }

    private var header: some View {
        HStack(spacing: 10) {
            if let placeName {
                Label(placeName, systemImage: isSavedPlace ? "mappin" : "location.fill")
                    .font(.headline.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            Spacer()
            ShareLink(item: shareSummary) {
                Image(systemName: "square.and.arrow.up")
                    .font(.footnote.weight(.semibold))
                    .frame(width: 30, height: 26)
                    .background(Capsule().fill(.black.opacity(0.22)))
                    .overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Share current forecast")
            if let onReportTap {
                Button(action: onReportTap) {
                    Image(systemName: "hand.raised.fill")
                        .font(.footnote.weight(.semibold))
                        .frame(width: 30, height: 26)
                        .background(Capsule().fill(.black.opacity(0.22)))
                        .overlay(Capsule().stroke(Brand.gold.opacity(0.7), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Wrong weather condition? Report what it's doing")
            }
            Text("NOW")
                .font(.caption.weight(.heavy))
                .tracking(1.5)
                .foregroundStyle(.black.opacity(0.8))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Brand.gold))
        }
    }

    /// Icon, big temperature, and condition / feels / high and low beside it.
    private var mainRow: some View {
        HStack(alignment: .center, spacing: 10) {
            IconBadge(condition: current.condition, isDay: current.isDay, size: 58)
                .symbolEffect(.bounce, value: current.time)
            Text(WeatherFormat.temperature(feelsFirst ? current.feelsLike : current.temperature))
                .font(.system(size: 60, weight: .bold, design: .rounded))
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 2) {
                // One line when it fits at a slightly smaller size ("Mostly Cloudy"); two for long ones.
                ViewThatFits(in: .horizontal) {
                    Text(conditionText).lineLimit(1).minimumScaleFactor(0.85)
                    Text(conditionText).lineLimit(2).minimumScaleFactor(0.75)
                }
                .font(.title3.weight(.semibold))
                Text(feelsText)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let today {
                    Text("H: \(WeatherFormat.temperature(today.high))  L: \(WeatherFormat.temperature(today.low))")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// The one-line insight; tap for the rest of the card.
    private var pill: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { savedExpanded = !expanded }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: pillIcon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Brand.gold)
                    .frame(width: 22)
                Text(pillText ?? "More about now")
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.white.opacity(0.75))
                    .rotationEffect(.degrees(expanded ? 180 : 0))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.black.opacity(0.2)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(expanded ? "Shows less" : "Shows more about now")
    }

    /// What the pill opens.
    @ViewBuilder private var details: some View {
        if let trend {
            Label {
                Text(trend).font(.subheadline.weight(.semibold))
            } icon: {
                Image(systemName: "thermometer.medium").foregroundStyle(Brand.gold)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        if let wear, outlook != nil {
            Label {
                Text(wear).font(.subheadline.weight(.semibold))
            } icon: {
                Image(systemName: "tshirt.fill").foregroundStyle(Brand.gold)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        // Against normal and against yesterday share one line, to keep the card short.
        let comparisons = [vsNormal, vsYesterday].compactMap { $0 }
        if let first = comparisons.first {
            Label {
                Text(comparisons.map(\.text).joined(separator: " · ")).font(.subheadline.weight(.semibold))
            } icon: {
                Image(systemName: first.trend > 0 ? "thermometer.sun.fill"
                      : first.trend < 0 ? "thermometer.snowflake" : "thermometer.medium")
                    .foregroundStyle(Brand.gold)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        // In one row when they fit; on a narrow phone or with large text, a row that scrolls.
        ViewThatFits(in: .horizontal) {
            factChips
            ScrollView(.horizontal, showsIndicators: false) { factChips }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Group {
            if let observation, observation.isLocal {
                Text(Self.localCaption(observation, timeZone: timeZone)
                     + " Sky from \(skySource ?? "the forecast").")
            } else if observation != nil || skySource != nil {
                Text("Sky from \(skySource ?? "the forecast"). Temperature is the forecast for your spot.")
            } else {
                Text("Model estimate (no nearby station)")
            }
        }
        .font(.footnote)
        .foregroundStyle(.white.opacity(0.88))
        .fixedSize(horizontal: false, vertical: true)
        if let reportCheck, ownReport != nil {
            Label(reportCheck, systemImage: "checkmark.seal")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
        }
        if let onReportTap, ownReport != nil {
            reportRow(onReportTap)
        }
    }

    /// "Special weather statement" across the top in the alert's colour; "+1 more" when there are more.
    private func alertStrip(_ alert: WeatherAlert) -> some View {
        let style = AlertBanner(alert: alert)
        return Button { showingAlerts = true } label: {
            HStack(spacing: 10) {
                Image(systemName: style.icon)
                    .font(.headline)
                Text(alert.headline)
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if alerts.count > 1 {
                    Text("+\(alerts.count - 1) more")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.black.opacity(0.15)))
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.bold))
            }
            .foregroundStyle(.black.opacity(0.85))
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(style.stripColour)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows the full alert")
    }

    /// "Changed? Report again" and an undo, after a report.
    @ViewBuilder private func reportRow(_ tap: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Button(action: tap) {
                Label("Changed? Report again", systemImage: "hand.raised.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(.black.opacity(0.22)))
                    .overlay(Capsule().stroke(Brand.gold.opacity(0.7), lineWidth: 1))
            }
            .buttonStyle(.plain)
            Button("Undo", action: onUndoReport)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(Brand.gold)
            Spacer(minLength: 0)
        }
    }

    /// "Temperature from 3 home weather stations about 3 km away, 4:55 am.", then why when the
    /// models sided with an official station over the home stations.
    static func localCaption(_ o: Observation, timeZone: TimeZone) -> String {
        let line = "Temperature from \(WeatherFormat.readingSource(o)), \(TimeText.time(o.observedAt, timeZone))."
        return WeatherFormat.tieBreakNote(o).map { line + " " + $0 } ?? line
    }
}

/// Every alert in full, opened from the strip on the Now card.
struct AlertsSheet: View {
    let alerts: [WeatherAlert]
    var timeZone: TimeZone = .current
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(alerts) { AlertBanner(alert: $0, timeZone: timeZone, expanded: true) }
                }
                .padding(16)
            }
            .background(Color(red: 0.06, green: 0.08, blue: 0.13).ignoresSafeArea())
            .navigationTitle(alerts.count == 1 ? "Alert" : "\(alerts.count) alerts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .environment(\.colorScheme, .dark)
        .presentationDetents([.medium, .large])
    }
}

/// A compact grid of today's extra numbers under the current conditions.
struct TodayDetailsView: View {
    let forecast: Forecast

    /// The tile whose page is open.
    @State private var openTile: Tile?

    private struct Tile: Identifiable {
        /// Which page a tap opens.
        let kind: DetailKind
        let title: String
        let value: String
        let systemImage: String
        /// One short line on what the number means.
        var note: String = ""
        /// Small arrow after the value (pressure trend).
        var trendImage: String? = nil
        /// A small trend line under the note, with a dot at now.
        var spark: (values: [Double], nowIndex: Int)? = nil
        var id: String { kind.rawValue }
    }

    private var tiles: [Tile] {
        let now = forecast.current
        let hour = forecast.hour()
        let day = forecast.day()
        let tz = forecast.timeZone
        var list: [Tile] = []
        func add(_ kind: DetailKind, _ title: String, _ value: String?, _ image: String, note: String = "", trend: String? = nil,
                 spark: (values: [Double], nowIndex: Int)? = nil) {
            if let value {
                list.append(Tile(kind: kind, title: title, value: value, systemImage: image, note: note, trendImage: trend, spark: spark))
            }
        }
        // The next 24 hours as the hourly list shows them, starting with the Now card's numbers.
        let shown = forecast.hoursStartingNow(count: 24)
        func line(_ v: (HourlyForecast) -> Double?) -> (values: [Double], nowIndex: Int)? {
            let values = shown.compactMap(v)
            return values.count >= 3 ? (values, 0) : nil
        }
        // Feels like, the same number as the Now card, and where it goes over the next 12 hours.
        add(.feelsLike, "Feels like", WeatherFormat.temperature(now.feelsLike), "thermometer.medium",
            note: forecast.feelsLikeNote(hours: shown, hourText: { TimeText.hour($0, tz) }),
            spark: line { $0.feelsLike ?? $0.temperature })
        // The rest of today's hours, for when to wear sunscreen.
        let restOfToday = forecast.restOfTodayHours()
        // Wind with its gusts, and the gusts over the next 24 hours.
        if let wind = now.windSpeed ?? hour?.windSpeed {
            var text = WeatherFormat.wind(wind)
            if let dir = WeatherFormat.compass(now.windDirection ?? hour?.windDirection) { text = "\(dir) \(text)" }
            var note = ""
            if let gusts = now.windGusts ?? hour?.windGusts {
                note = "Gusts \(WeatherFormat.wind(gusts))."
                if gusts >= 40 { note += " " + DetailNotes.gusts(gusts: gusts, wind: nil).trimmingCharacters(in: .whitespaces) }
            }
            add(.wind, "Wind", text, "wind", note: note, spark: line { $0.windGusts ?? $0.windSpeed })
        }
        // Pressure with how much it moved in 3 hours, over the last and next 12 hours.
        let trend = forecast.pressureTrend()
        let change = forecast.pressureChange()
        add(.pressure, "Pressure", WeatherFormat.pressure(now.pressure ?? hour?.pressure), "gauge.with.dots.needle.33percent",
            note: change.map { PressureTrend.label(change: $0) + ". " + PressureTrend.from(change: $0).advice } ?? trend?.note ?? "",
            trend: trend?.symbolName,
            spark: forecast.series({ $0.pressure }, back: 12, ahead: 12))
        if let humidity = now.humidity ?? hour?.humidity {
            add(.humidity, "Humidity", WeatherFormat.percent(humidity), "humidity.fill",
                note: DetailNotes.humidity(dewPoint: hour?.dewPoint))
        }
        add(.uv, "UV index", WeatherFormat.uvLevel(hour?.uvIndex), "sun.max.fill",
            note: DetailNotes.uv(hours: restOfToday, hourText: { TimeText.hour($0, tz) }))
        if let km = hour?.visibility.map({ $0 / 1000 }) {
            add(.visibility, "Visibility", WeatherFormat.distance(km), "eye", note: DetailNotes.visibility(km: km))
        }
        if let sunrise = day?.sunrise, let sunset = day?.sunset {
            let mins = Int(sunset.timeIntervalSince(sunrise) / 60)
            add(.daylight, "Daylight", "\(mins / 60) hr \(mins % 60) min", "sun.max",
                note: "Sunset \(TimeText.time(sunset, tz)).")
        }
        if let day, day.rainSum != nil || day.snowfallSum != nil {
            let today = WeatherFormat.precipitationTotals(rainMm: day.rainSum, snowCm: day.snowfallSum) ?? "None"
            let weekTotals = forecast.precipitationTotals(days: 7)
            let week = weekTotals.map {
                WeatherFormat.precipitationTotals(rainMm: $0.rainMm, snowCm: $0.snowCm) ?? "none"
            }
            let r = day.rainSum ?? 0, s = day.snowfallSum ?? 0
            let icon: String
            if r > 0 && s > 0 {
                icon = "cloud.sleet.fill"
            } else if s > 0 {
                icon = "snowflake"
            } else if r > 0 {
                icon = "drop.fill"
            } else if let w = weekTotals, w.rainMm > 0 && w.snowCm > 0 {
                icon = "cloud.sleet.fill"
            } else if let w = weekTotals, w.snowCm > 0 {
                icon = "snowflake"
            } else if let w = weekTotals, w.rainMm > 0 {
                icon = "drop.fill"
            } else {
                icon = "cloud.sleet.fill"
            }
            add(.precipitation, "Rain and snow today", today, icon, note: week.map { "Next 7 days: \($0)." } ?? "")
        }
        return list
    }

    var body: some View {
        VStack(spacing: 10) {
            if let day = forecast.day(), let rise = day.sunrise, let set = day.sunset {
                SunArcView(sunrise: rise, sunset: set, timeZone: forecast.timeZone)
            }
            MoonRow(date: Date(), timeZone: forecast.timeZone)
            grid
        }
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(tiles) { tile in
                Button { openTile = tile } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Label(tile.title, systemImage: tile.systemImage)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.white.opacity(0.82))
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                        HStack(spacing: 4) {
                            Text(tile.value)
                                .font(.body.weight(.semibold))
                            if let trend = tile.trendImage {
                                Image(systemName: trend)
                                    .font(.footnote.weight(.bold))
                                    .foregroundStyle(Brand.gold)
                            }
                        }
                        if !tile.note.isEmpty {
                            Text(tile.note)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.8))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let spark = tile.spark {
                            Spacer(minLength: 2)
                            Sparkline(values: spark.values, nowIndex: spark.nowIndex)
                                .frame(height: 26)
                                .padding(.top, 2)
                        }
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityElement(children: .combine)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows the next 24 hours and what the number means")
            }
        }
        .padding(.vertical, 4)
        .sheet(item: $openTile) { tile in
            DetailPageSheet(forecast: forecast, kind: tile.kind, title: tile.title, value: tile.value,
                            systemImage: tile.systemImage, note: tile.note)
        }
    }
}

/// A small trend line for a detail tile: gold line over a soft fill, a dot at now, and the
/// hours before now (pressure) drawn fainter.
struct Sparkline: View {
    let values: [Double]
    var nowIndex: Int = 0

    var body: some View {
        Canvas { ctx, size in
            guard values.count >= 2, let lo = values.min(), let hi = values.max() else { return }
            let span = max(hi - lo, 0.0001)
            let inset: CGFloat = 3
            func point(_ i: Int) -> CGPoint {
                let x = inset + (size.width - 2 * inset) * CGFloat(i) / CGFloat(values.count - 1)
                let y = inset + (size.height - 2 * inset) * CGFloat(1 - (values[i] - lo) / span)
                return CGPoint(x: x, y: y)
            }
            var path = Path()
            path.move(to: point(0))
            for i in 1..<values.count { path.addLine(to: point(i)) }
            var fill = path
            fill.addLine(to: CGPoint(x: point(values.count - 1).x, y: size.height))
            fill.addLine(to: CGPoint(x: point(0).x, y: size.height))
            fill.closeSubpath()
            ctx.fill(fill, with: .linearGradient(Gradient(colors: [Brand.gold.opacity(0.28), Brand.gold.opacity(0)]),
                                                 startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            let split = min(max(nowIndex, 0), values.count - 1)
            if split > 0 {
                var past = Path()
                past.move(to: point(0))
                for i in 1...split { past.addLine(to: point(i)) }
                ctx.stroke(past, with: .color(.white.opacity(0.45)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            var ahead = Path()
            ahead.move(to: point(split))
            if split < values.count - 1 { for i in (split + 1)..<values.count { ahead.addLine(to: point(i)) } }
            ctx.stroke(ahead, with: .color(Brand.gold), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            let p = point(split)
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)), with: .color(.white))
        }
        .accessibilityHidden(true)
    }
}

/// Three small bars: all gold when the models agree on the day, one when they don't.
struct ConfidenceMark: View {
    let confidence: ForecastConfidence

    private var filled: Int {
        switch confidence {
        case .sure: return 3
        case .fair: return 2
        case .unsure: return 1
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<3, id: \.self) { i in
                Capsule()
                    .fill(i < filled ? Brand.gold : .white.opacity(0.25))
                    .frame(width: 7, height: 4)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(confidence.label)
    }
}

/// "What's it doing outside?": one tap corrects the Now card here, on family phones nearby and in
/// the widget, and gives the learner a ground truth the radar can't (drizzle under the beam).
struct ReportSheet: View {
    var isDay: Bool
    /// What this phone last said, highlighted.
    var current: ReportKind?
    var onPick: (ReportKind) -> Void

    private let columns = [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Tap what you see. The Now card uses it for the next 45 minutes, and family nearby see it too.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(ReportKind.shown) { kind in
                            Button { onPick(kind) } label: {
                                VStack(spacing: 6) {
                                    Image(systemName: kind.condition.symbolName(isDay: isDay))
                                        .symbolRenderingMode(.multicolor)
                                        .font(.system(size: 30))
                                        .frame(height: 36)
                                    Text(kind.label(isDay: isDay))
                                        .font(.footnote.weight(.semibold))
                                        .multilineTextAlignment(.center)
                                        .lineLimit(2)
                                        .minimumScaleFactor(0.8)
                                }
                                .frame(maxWidth: .infinity, minHeight: 84)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(kind == current ? Color.blue.opacity(0.18) : Color.secondary.opacity(0.1)))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(kind == current ? Color.blue : .clear, lineWidth: 2))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(kind.label(isDay: isDay))
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Report Weather Condition")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// A day's page, built only when it opens: its hours and parts each take a pass over the forecast,
/// too slow to do for all 14 rows on every redraw of the main screen.
private struct DayDetailDestination: View {
    let forecast: Forecast
    let day: DailyForecast
    let index: Int
    let normals: ClimateNormals?

    var body: some View {
        DayDetailView(day: day, hours: forecast.displayHours(on: day), timeZone: forecast.timeZone,
                      parts: forecast.dayParts(on: day),
                      // The model comparison covers the first 10 days only.
                      location: index < OpenMeteoProvider.lessCertainFrom ? forecast.location : nil,
                      appDays: forecast.daily,
                      normal: normals?.normal(for: day.date, timeZone: forecast.timeZone),
                      snowRange: forecast.likelySnow(for: day))
    }
}

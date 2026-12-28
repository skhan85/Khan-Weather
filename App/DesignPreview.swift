import SwiftUI
import WidgetKit
import WeatherCore

/// A sample sheet of icons, skies and widgets, shown only when the app is launched with
/// `-designPreview`. CI uses it to take screenshots of looks that depend on the weather,
/// since there's no Mac to preview them on.
struct DesignPreview: View {
    private let samples: [(WeatherCondition, Bool)] = [
        (.clear, true), (.partlyCloudy, true), (.rain, true), (.snow, true),
        (.thunderstorm, true), (.overcast, true), (.clear, false), (.rainShowers, false),
    ]

    private var alertSamples: some View {
        let fog = WeatherAlert(
            id: "sample-fog", title: "Fog advisory", kind: .advisory, risk: .yellow,
            text: "Locally dense fog will dissipate later this morning.\n\nTravel will likely be hazardous in some locations.\n\nBe prepared for areas of near-zero visibility and allow extra time to reach your destination.\n\nPlease continue to monitor alerts and forecasts issued by Environment Canada. To report severe weather, send an email to ONstorm@ec.gc.ca or post reports on social media using #ONStorm.",
            area: "Halton Hills - Milton", issuedAt: Date().addingTimeInterval(-3600),
            eventEndsAt: Date().addingTimeInterval(3 * 3600))
        let storm = WeatherAlert(
            id: "sample-storm", title: "Severe thunderstorm warning", kind: .warning, risk: .orange,
            text: "Conditions are favourable for the development of dangerous thunderstorms that may be capable of producing very strong wind gusts, large hail and heavy rain.\n\nLarge hail can damage property and cause injury. Strong wind gusts can toss loose objects.\n\nSevere thunderstorm warnings are issued when imminent or occurring thunderstorms are likely to produce or are producing one or more of the following: large hail, damaging winds, torrential rainfall.",
            area: "Halton Hills - Milton", issuedAt: Date().addingTimeInterval(-20 * 60))
        return VStack(spacing: 10) {
            AlertBanner(alert: fog)
            AlertBanner(alert: storm)
            AlertBanner(alert: fog, expanded: true)
        }
        .padding(12)
        .background(SkyBackground(condition: .fog, isDay: true))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    /// What the storm heads-up notifications say, as they'd read on the Lock Screen.
    private var stormSamples: some View {
        let now = Date()
        let samples = [
            StormHeadsUp(kind: .thunderstorm, source: .radar, arrival: now.addingTimeInterval(39 * 60),
                         distanceKm: 26, bearing: 265, speedKmh: 40),
            StormHeadsUp(kind: .snowSquall, source: .radar, arrival: now.addingTimeInterval(15 * 60),
                         distanceKm: 16, bearing: 300, speedKmh: 55),
            StormHeadsUp(kind: .thunderstorm, source: .forecast, arrival: now.addingTimeInterval(3600)),
        ]
        return VStack(spacing: 8) {
            ForEach(samples.indices, id: \.self) { i in
                HStack(alignment: .top, spacing: 10) {
                    Image("Logo").resizable().frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(samples[i].title).font(.subheadline.weight(.semibold))
                        Text(samples[i].body(at: now, timeZone: .current)).font(.subheadline)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .padding(12)
        .background(SkyBackground(condition: .thunderstorm, isDay: true))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("New details").font(.headline)
                newSamples
                Text("Storm heads-ups").font(.headline)
                stormSamples
                Text("Alerts").font(.headline)
                alertSamples
                Text("Today").font(.headline)
                todaySamples
                Text("Lock Screen").font(.headline)
                lockScreen
                Text("Widgets").font(.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 158), spacing: 12)], spacing: 12) {
                    ForEach(samples.indices, id: \.self) { i in
                        widget(samples[i].0, isDay: samples[i].1, family: .systemSmall)
                            .frame(width: 158, height: 158)
                    }
                }
                widget(.partlyCloudy, isDay: true, family: .systemMedium)
                    .frame(width: 338, height: 158)
                widget(.clear, isDay: false, family: .systemMedium)
                    .frame(width: 338, height: 158)
                widget(.partlyCloudy, isDay: true, family: .systemLarge)
                    .frame(width: 338, height: 354)

                Text("Icons on dark").font(.headline)
                iconGrid.padding().background(SkyBackground(condition: .clear, isDay: false))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .environment(\.colorScheme, .dark)
                Text("Icons on light").font(.headline)
                iconGrid.padding().background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .environment(\.colorScheme, .light)

                Text("Range bars").font(.headline)
                VStack(spacing: 14) {
                    TemperatureRangeBar(low: -18, high: -6, weekLow: -20, weekHigh: 35)
                    TemperatureRangeBar(low: -2, high: 8, weekLow: -20, weekHigh: 35, current: 4)
                    TemperatureRangeBar(low: 12, high: 24, weekLow: -20, weekHigh: 35)
                    TemperatureRangeBar(low: 22, high: 34, weekLow: -20, weekHigh: 35)
                }
                .padding()
                .background(SkyBackground(condition: .partlyCloudy, isDay: true))
                .clipShape(RoundedRectangle(cornerRadius: 16))
            }
            .padding()
        }
    }

    /// Next 2 hours bars, the detail tiles with their notes, and the moon.
    private var newSamples: some View {
        let now = Date()
        let tz = TimeZone.current
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        let start = c.dateInterval(of: .hour, for: now)!.start
        let amounts: [Double] = [0, 0, 0.05, 0.2, 0.6, 1.1, 0.7, 0.3]
        let slots = amounts.enumerated().map { i, mm in
            PrecipitationSlot(time: start.addingTimeInterval(Double(i) * 900), precipitation: mm, rain: mm)
        }
        let hourly: [HourlyForecast] = (0..<24).map { i in
            let x = Double(i)
            var h = HourlyForecast(time: start.addingTimeInterval(x * 3600), temperature: 6 - x * 0.35, condition: .rain)
            h.feelsLike = 3 - x * 0.45 + sin(x / 3)
            h.uvIndex = i < 3 ? 4 : 1
            h.visibility = 8000
            h.dewPoint = 2
            h.humidity = 78
            h.windSpeed = 22 + 6 * sin(x / 4)
            h.windGusts = 48 + 14 * sin(x / 4)
            h.pressure = 1004 + x * 0.6
            return h
        }
        // Pressure fell through the night and has turned up since.
        let past: [HourlyForecast] = (1...12).map { k in
            var h = hourly[0]
            h.time = start.addingTimeInterval(Double(-k) * 3600)
            h.pressure = 1004 - 0.8 * Double(min(k, 4)) + 0.5 * Double(max(0, k - 4))
            return h
        }
        let recent = Array(past.reversed()) + hourly
        let sunrise = c.date(bySettingHour: 7, minute: 19, second: 0, of: now)!
        let sunset = c.date(bySettingHour: 16, minute: 50, second: 0, of: now)!
        var day = DailyForecast(date: c.startOfDay(for: now), high: 8, low: 2, condition: .rain, rainSum: 6, snowfallSum: 0)
        day.sunrise = sunrise
        day.sunset = sunset
        var week = [day]
        for i in 1..<7 {
            week.append(DailyForecast(date: day.date.addingTimeInterval(Double(i) * 86400), high: 3, low: -4,
                                      condition: .snow, rainSum: 1, snowfallSum: i == 3 ? 8 : 0))
        }
        var forecast = Forecast(location: .fallback, timeZoneIdentifier: tz.identifier,
                                current: CurrentConditions(time: now, temperature: 6, feelsLike: 3, feelsLikeKind: .windChill,
                                                           humidity: 78, windSpeed: 22, windDirection: 290,
                                                           condition: .rain, isDay: true, pressure: 1004, windGusts: 48),
                                hourly: hourly, daily: week, source: "Preview", fetchedAt: now)
        forecast.recentHours = recent
        return VStack(spacing: 12) {
            NextTwoHoursView(nowcast: Nowcast(kind: .rain, change: .starting(minutes: 40)), slots: slots,
                             chips: [
                                NowcastChip(source: .radar, value: "Rain in 40 min", detail: "ECCC radar", wet: true, agrees: true),
                                NowcastChip(source: .models, value: "Rain in 45 min", detail: "5 of 7 agree", wet: true, agrees: true),
                                NowcastChip(source: .stations, value: "Dry", detail: "3 rain gauges", wet: false, agrees: false),
                             ])
            NextTwoHoursView(nowcast: nil, slots: slots, dryText: "Dry for at least the next 2 hours",
                             chips: [
                                NowcastChip(source: .radar, value: "Dry", detail: "ECCC radar", wet: false, agrees: true),
                                NowcastChip(source: .models, value: "Dry", detail: nil, wet: false, agrees: true),
                                NowcastChip(source: .stations, value: "Dry", detail: "None reporting rain", wet: false, agrees: true),
                                NowcastChip(source: .reports, value: "Cloudy", detail: "You, 12 min ago", wet: false, agrees: true),
                             ])
            TodayDetailsView(forecast: forecast)
        }
        .padding(12)
        .background(SkyBackground(condition: .rain, isDay: true))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    /// The Now card's "warmer than usual" line, today in four parts, normal arrows and the sun arc.
    private var todaySamples: some View {
        let now = Date()
        let current = CurrentConditions(time: now, temperature: 6, feelsLike: 3, feelsLikeKind: .windChill,
                                        condition: .clear, isDay: true)
        let today = DailyForecast(date: now, high: 16, low: 4, condition: .clear)
        let parts = [
            DayPart(kind: .morning, start: now, temperature: 9, feelsLike: 7, precipitationProbability: 0,
                    precipitationKind: .rain, condition: .clear, isDay: true),
            DayPart(kind: .afternoon, start: now.addingTimeInterval(21600), temperature: 16, feelsLike: 15,
                    precipitationProbability: 10, precipitationKind: .rain, condition: .mainlyClear, isDay: true),
            DayPart(kind: .evening, start: now.addingTimeInterval(43200), temperature: 7, feelsLike: 5,
                    precipitationProbability: 60, precipitationKind: .rain, condition: .rainShowers, isDay: false),
            DayPart(kind: .overnight, start: now.addingTimeInterval(64800), temperature: -1, feelsLike: -5,
                    precipitationProbability: 40, precipitationKind: .snow, condition: .snowShowers, isDay: false),
        ]
        let rows: [(Double, Double, WeatherCondition, Int)] = [
            (16, 4, .clear, 1), (15, 5, .mainlyClear, 1), (7, -2, .partlyCloudy, 0), (-1, -6, .snow, -1), (4, 0, .overcast, 0),
        ]
        let tz = TimeZone.current
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        let rise = c.date(bySettingHour: 7, minute: 19, second: 0, of: now)!
        let set = c.date(bySettingHour: 16, minute: 50, second: 0, of: now)!
        let afternoon = c.date(bySettingHour: 13, minute: 30, second: 0, of: now)!
        return VStack(spacing: 14) {
            // Closed, with an alert strip on top, and opened.
            CurrentConditionsView(current: current, placeName: "Milton", today: today,
                                  outlook: "Warming to 16° by 2 PM.",
                                  vsNormal: (NormalComparison.shortText(high: 16, normalHigh: 7), 1),
                                  vsYesterday: (YesterdayComparison.shortText(-5), -1),
                                  alerts: [WeatherAlert(id: "sample-sws", title: "Special weather statement", kind: .statement,
                                                        risk: .unknown, text: "Strong winds this afternoon.",
                                                        area: "Halton Hills - Milton", issuedAt: now)],
                                  onReportTap: {}, forceExpanded: false)
                .padding(.horizontal, 16)
            CurrentConditionsView(current: current, placeName: "Milton", today: today,
                                  outlook: "Warming to 16° by 2 PM.",
                                  wear: "Light jacket this morning.",
                                  vsNormal: (NormalComparison.shortText(high: 16, normalHigh: 7), 1),
                                  vsYesterday: (YesterdayComparison.shortText(-5), -1),
                                  forceExpanded: true)
                .padding(.horizontal, 16)
            VStack(spacing: 10) {
                DayPartsView(parts: parts)
                ForEach(rows.indices, id: \.self) { i in
                    let r = rows[i]
                    DailyRow(day: DailyForecast(date: now.addingTimeInterval(Double(i) * 86400), high: r.0, low: r.1,
                                                condition: r.2),
                             isToday: i == 0, timeZone: tz, weekLow: -6, weekHigh: 16, normalTrend: r.3)
                }
                SunArcView(sunrise: rise, sunset: set, timeZone: tz, now: afternoon)
            }
            .padding(12)
        }
        .padding(.vertical, 12)
        .background(SkyBackground(condition: .clear, isDay: true))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    /// A mock Lock Screen with the inline, circular and rectangular widgets, drawn white the way
    /// iOS tints them over a wallpaper.
    private var lockScreen: some View {
        let clear = lockEntry(.clear, isDay: true, temp: 7, feels: 5, place: "Milton")
        let alert = lockEntry(.thunderstorm, isDay: true, temp: 24, feels: 29, place: "Milton",
                              alert: "Severe thunderstorm warning")
        let snow = lockEntry(.snow, isDay: false, temp: -12, feels: -21, place: "Campbellville")
        let rain = lockEntry(.rainShowers, isDay: true, temp: 3, feels: -1, place: "Toronto")
        return VStack(spacing: 14) {
            VStack(spacing: 2) {
                KhanWeatherWidgetView(entry: clear, family: .accessoryInline)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                    .frame(width: 260, height: 22)
                Text("7:45")
                    .font(.system(size: 88, weight: .bold, design: .rounded))
            }
            HStack(spacing: 10) {
                lockWidget(clear, .accessoryRectangular).frame(width: 170, height: 72)
                lockWidget(clear, .accessoryCircular).frame(width: 72, height: 72)
                lockWidget(snow, .accessoryCircular).frame(width: 72, height: 72)
            }
            HStack(spacing: 10) {
                lockWidget(alert, .accessoryRectangular).frame(width: 170, height: 72)
                lockWidget(snow, .accessoryRectangular).frame(width: 170, height: 72)
            }
            HStack(spacing: 10) {
                lockWidget(rain, .accessoryRectangular).frame(width: 170, height: 72)
                lockWidget(rain, .accessoryCircular).frame(width: 72, height: 72)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .background(LinearGradient(colors: [Color(white: 0.62), Color(white: 0.45)],
                                   startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    private func lockWidget(_ entry: WeatherEntry, _ family: WidgetFamily) -> some View {
        KhanWeatherWidgetView(entry: entry, family: family)
    }

    private func lockEntry(_ condition: WeatherCondition, isDay: Bool, temp: Double, feels: Double,
                           place: String, alert: String? = nil) -> WeatherEntry {
        let base = WeatherEntry.placeholder
        return WeatherEntry(
            date: base.date,
            current: CurrentConditions(time: base.date, temperature: temp, feelsLike: feels,
                                       feelsLikeKind: .apparent, condition: condition, isDay: isDay),
            high: temp + 4, low: temp - 5, placeName: place, error: nil, alert: alert,
            hours: base.hours, days: base.days)
    }

    private var iconGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 14) {
            ForEach(WeatherCondition.allCases, id: \.self) { c in
                ConditionIcon(condition: c, isDay: true).font(.title)
            }
            ForEach([WeatherCondition.clear, .mainlyClear, .partlyCloudy], id: \.self) { c in
                ConditionIcon(condition: c, isDay: false).font(.title)
            }
        }
    }

    private func widget(_ condition: WeatherCondition, isDay: Bool, family: WidgetFamily) -> some View {
        var entry = WeatherEntry.placeholder
        let base = entry.current!
        entry = WeatherEntry(
            date: entry.date,
            current: CurrentConditions(time: base.time, temperature: condition == .snow ? -4 : 6,
                                       feelsLike: condition == .snow ? -9 : 3, feelsLikeKind: .apparent,
                                       condition: condition, isDay: isDay),
            high: entry.high, low: entry.low, placeName: "Milton", error: nil,
            alert: condition == .thunderstorm ? "Severe thunderstorm warning" : nil,
            hours: entry.hours, days: entry.days)
        return KhanWeatherWidgetView(entry: entry, family: family)
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(WidgetSky(entry: entry))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// `-radarScreen`: the main screen's radar card on its own, then (after a few seconds) the full
/// radar map, both for Milton. CI screenshots each.
struct RadarScreenPreview: View {
    private let milton = Coordinate(latitude: 43.5183, longitude: -79.8774)
    @State private var showMap = false
    @State private var opened = Date()

    var body: some View {
        NavigationStack {
            Group {
                if showMap {
                    RadarMapView(center: milton, timeZone: TimeZone(identifier: "America/Toronto")!)
                } else {
                    List {
                        Section {
                            RadarPreviewCard(center: milton, timeZone: TimeZone(identifier: "America/Toronto")!,
                                             refreshKey: opened)
                        } header: {
                            SkySectionHeader(title: "Radar", systemImage: "dot.radiowaves.left.and.right")
                        }
                        .glassRow()
                    }
                    .skyBackground(.rain, isDay: true)
                    .navigationTitle("Khan Weather")
                    .navigationBarTitleDisplayMode(.inline)
                }
            }
        }
        .task {
            // Show every radar option on the map screenshot: three hours, lightning, warnings, rings.
            UserDefaults.standard.set(3, forKey: "radarHours")
            UserDefaults.standard.set(true, forKey: "radarLightning")
            UserDefaults.standard.set(true, forKey: "radarWarnings")
            UserDefaults.standard.set(true, forKey: "radarRings")
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            showMap = true
        }
    }
}

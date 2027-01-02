import XCTest
@testable import WeatherCore

/// 7 Dec, 4:05 pm in Milton: flurrying at 3.8° in dry air (home stations 64-79%), Pearson reporting
/// snow showers at 3°, light snow echoes coming and going, and the Now card said "Cloudy".
final class FlurriesTests: XCTestCase {
    static let milton = Coordinate(latitude: 43.513, longitude: -79.882)

    func forecast(temperature: Double = 3.8, humidity: Double? = 70, snowAt: String? = "Toronto Pearson Int'l Airport",
                  now: Date = Date()) -> Forecast {
        let current = CurrentConditions(time: now, temperature: temperature, feelsLike: temperature - 3, feelsLikeKind: .windChill,
                                        humidity: humidity, condition: .mostlyCloudy, isDay: true)
        var f = Forecast(location: Self.milton, timeZoneIdentifier: "America/Toronto", current: current,
                         hourly: [], daily: [], source: "t", fetchedAt: now)
        var o = Observation(stationName: "4 home stations in Milton", observedAt: now, temperature: temperature, distanceKm: 1)
        if let snowAt { o.noteDrizzle(station: snowAt, km: 30, condition: .snow, observedAt: now.addingTimeInterval(-3900), now: now) }
        f.observation = o
        let start = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 900).rounded(.down) * 900)
        f.minutely = (0..<8).map { PrecipitationSlot(time: start.addingTimeInterval(Double($0) * 900), precipitation: 0) }
        return f
    }

    func testDryColdAirMakesEchoesSnow() {
        let echo = RadarNow(rainMmPerHour: 0.9, snowCmPerHour: 0.7, time: Date())
        // 3.8° and 78% (wet-bulb 1.8°) with snow reported nearby: snow, even with the models typing rain.
        XCTAssertEqual(echo.typed(byTemperature: 3.8, humidity: 78, models: .rain, snowNearby: true).condition, .snow)
        // Same air, models say snow: snow.
        XCTAssertEqual(echo.typed(byTemperature: 3.8, humidity: 78, models: .snow).condition, .snow)
        // Same air, nothing says snow: rain.
        XCTAssertEqual(echo.typed(byTemperature: 3.8, humidity: 78).condition, .rain)
        // Damp air at 3.8° (wet-bulb above 3°) stays rain whatever is reported 30 km away.
        XCTAssertEqual(echo.typed(byTemperature: 3.8, humidity: 95, models: .snow, snowNearby: true).condition, .rain)
        // Below 3° in dry air with the models split: snow; in saturated air, rain.
        XCTAssertEqual(echo.typed(byTemperature: 2, humidity: 70).condition, .snow)
        XCTAssertEqual(echo.typed(byTemperature: 2, humidity: 95).condition, .rain)
    }

    func testLightSnowEchoInDryAirShowsFlurries() {
        let now = Date()
        let f = forecast(now: now)
        // 20:54Z frame over Milton: snow layer about 0.1 cm/h, rain layer under its noise floor.
        let shown = f.applyingRadar(RadarNow(rainMmPerHour: 0.05, snowCmPerHour: 0.1, time: now))
        XCTAssertEqual(shown.current.condition, .snow)
        XCTAssertEqual(shown.observation?.conditionText, "Flurries")
        // Next 2 hours agrees: snow now, not dry.
        XCTAssertEqual(shown.nowcast(at: now)?.kind, .snow)
        if case .starting = shown.nowcast(at: now)?.change { XCTFail("the card says flurries now") }

        // The 15:06 echo (0.9 mm/h read as rain, 0.7 cm/h as snow) is light snow, not dropped as virga.
        let heavier = f.applyingRadar(RadarNow(rainMmPerHour: 0.9, snowCmPerHour: 0.7, time: now))
        XCTAssertEqual(heavier.current.condition, .snow)
        XCTAssertEqual(heavier.observation?.conditionText, "Moderate snow")

        // With no snow reported anywhere, a light rain echo in 78% air at 3.8° is still left out.
        let noReport = forecast(humidity: 78, snowAt: nil, now: now)
        XCTAssertEqual(noReport.applyingRadar(RadarNow(rainMmPerHour: 0.3, snowCmPerHour: 0.2, time: now)).current.condition, .mostlyCloudy)
    }

    func testFlurriesUnderACleanRadarWithShowersAbout() {
        let now = Date()
        var f = forecast(now: now)
        // A snow shower due in about 45 minutes.
        f.minutely[3] = PrecipitationSlot(time: f.minutely[3].time, precipitation: 0.1, snowfall: 0.12)
        let shown = f.applyingRadar(RadarNow(rainMmPerHour: 0, snowCmPerHour: 0, time: now)).agreeingNowWithNowcast(at: now)
        XCTAssertEqual(shown.current.condition, .snow)
        XCTAssertEqual(shown.observation?.conditionText, "Flurries")
        XCTAssertTrue(shown.skySource?.contains("Pearson") == true, shown.skySource ?? "")
        // Next 2 hours: snow now, no "starting" heads-up.
        let n = shown.nowcast(at: now)
        XCTAssertEqual(n?.kind, .snow)
        if case .starting = n?.change { XCTFail("the card says flurries now") }
        XCTAssertNil(RainHeadsUp.shouldNotify(n, lastNotified: nil, now: now))

        // No snow reported nearby, or air too warm and damp for snow, or nothing coming: left alone.
        var noReport = forecast(snowAt: nil, now: now)
        noReport.minutely = f.minutely
        XCTAssertEqual(noReport.agreeingNowWithNowcast(at: now).current.condition, .mostlyCloudy)
        var damp = forecast(humidity: 95, now: now)
        damp.minutely = f.minutely
        XCTAssertNotEqual(damp.agreeingNowWithNowcast(at: now).observation?.conditionText, "Flurries")
        let nothingComing = forecast(now: now)
        XCTAssertEqual(nothingComing.agreeingNowWithNowcast(at: now).current.condition, .mostlyCloudy)
    }

    func testRelaySnowEchoCountsInDryAir() {
        let now = Date()
        var f = forecast(now: now)
        let start = f.minutely[0].time
        // Relay extrapolation at 16:06: nothing until 0.31 "mm/h" at 16:48 (the same echo read as snow).
        let slots = (0..<13).map { i -> RelayNowcast.Slot in
            let v = (i == 7 || i == 8) ? 0.31 : 0
            return RelayNowcast.Slot(time: "", epoch: start.timeIntervalSince1970 + Double(i) * 360, precip_mmh: v, rain_mmh: v, snow_cmh: v)
        }
        f = f.applyingRadarNowcast(RelayNowcast(generated: nil, source: "ECCC Radar 1km", step_minutes: 6, slots: slots), now: now)
        XCTAssertTrue(f.minutely.contains { $0.isWet && $0.kind == .snow }, "\(f.minutely)")
    }

    /// 19 Dec, 9:26 pm in Milton: -1° and 70% RH, models dry, 5 rain gauges dry, yet ECCC radar
    /// showed 0.24 cm/h snow virga aloft while it wasn't snowing on the ground.
    func testWeakSnowVirgaInDryAirIgnoredWhenModelsAndStationsDry() {
        let now = Date()
        let base = forecast(temperature: -1, humidity: 70, snowAt: nil, now: now)
        let virga = RadarNow(rainMmPerHour: 0.22, snowCmPerHour: 0.24, time: now)
        let afterRadar = base.applyingRadar(virga)
        XCTAssertEqual(afterRadar.current.condition, .mostlyCloudy)
        XCTAssertNil(afterRadar.radar)

        let start = base.minutely[0].time
        let slots = (0..<13).map { i in
            RelayNowcast.Slot(time: "", epoch: start.timeIntervalSince1970 + Double(i) * 360,
                              precip_mmh: 0.24, rain_mmh: 0.22, snow_cmh: 0.24)
        }
        let relay = RelayNowcast(generated: nil, source: "ECCC Radar 1km", step_minutes: 6, slots: slots)
        let final = afterRadar.applyingRadarNowcast(relay, radarNow: virga, now: now)
        XCTAssertNil(final.nowcast(at: now))
        XCTAssertEqual(final.nowcastChips(at: now).first { $0.source == .radar }?.value, "Dry")

        // Heavier echo (>= 0.5 cm/h) or damp air (>= 80% RH) still counts.
        XCTAssertEqual(base.applyingRadar(RadarNow(rainMmPerHour: 0.6, snowCmPerHour: 0.6, time: now)).current.condition, .snow)
        let damp = forecast(temperature: -1, humidity: 85, snowAt: nil, now: now)
        XCTAssertEqual(damp.applyingRadar(virga).current.condition, .snow)
    }

    /// 25 Dec, 7:41 am in Milton: -2°, home stations 66-73%, every model dry, Pearson (about 30 km)
    /// with a snow shower and Burlington Pier reporting snow, a 0.19 cm/h echo over the spot. The card
    /// said "Flurries" and "Snow now"; it wasn't snowing.
    func testDistantSnowReportDoesNotCountWhenAirAndModelsAreDry() {
        let now = Date()
        func christmas(humidity: Double = 73, modelsWet: Int = 0, km: Double = 30) -> Forecast {
            var f = forecast(temperature: -2, humidity: humidity, snowAt: nil, now: now)
            f.current.condition = .overcast
            f.observation?.noteDrizzle(station: "Toronto Pearson", km: km, condition: .snowShowers, observedAt: now.addingTimeInterval(-900), now: now)
            f.observation?.noteDrizzle(station: "Burlington Pier", km: 24, condition: .snow, observedAt: now.addingTimeInterval(-600), now: now)
            let hour = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 3600).rounded(.down) * 3600)
            f.hourly = (0..<3).map { i in
                var h = HourlyForecast(time: hour.addingTimeInterval(Double(i) * 3600), temperature: -2, condition: .partlyCloudy)
                h.modelCount = 6
                h.modelsWet = modelsWet
                return h
            }
            return f
        }
        let echo = RadarNow(rainMmPerHour: 0.15, snowCmPerHour: 0.19, time: now)
        let dry = christmas()
        XCTAssertTrue(dry.snowReportsHere.isEmpty)
        let shown = dry.applyingRadar(echo)
        XCTAssertNotEqual(shown.current.condition, .snow)
        XCTAssertNotEqual(shown.observation?.conditionText, "Flurries")
        XCTAssertNotEqual(shown.nowcastChips(at: now).first { $0.source == .stations }?.value, "Snow")
        // No flurries under a clean radar either.
        XCTAssertNotEqual(dry.agreeingNowWithNowcast(at: now).observation?.conditionText, "Flurries")

        // A report within 10 km, damp air, or a model with snow now still counts.
        XCTAssertEqual(christmas(km: 8).applyingRadar(echo).current.condition, .snow)
        XCTAssertEqual(christmas(humidity: 85).applyingRadar(echo).current.condition, .snow)
        XCTAssertFalse(christmas(modelsWet: 1).snowReportsHere.isEmpty)
    }

    /// 25 Dec, 6-9 am in Milton: Campbellville (6 km, the sky station) reported light snow at -2.8°,
    /// the radar over Milton was dry, every model dry, and the card said "Clear". It was flurrying (Saad).
    func testCloseSkyStationSnowStaysUnderDryRadarInColdAir() {
        let now = Date()
        func campbellville(temperature: Double = -2.8, km: Double = 6.2) -> Forecast {
            var f = forecast(temperature: temperature, humidity: 73, snowAt: nil, now: now)
            f.current.condition = .snow
            f.observation?.skyStationName = "CR-27 Campbellville"
            f.observation?.skyDistanceKm = km
            f.observation?.conditionText = "Light Snow"
            let hour = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 3600).rounded(.down) * 3600)
            f.hourly = (0..<3).map { i in
                var h = HourlyForecast(time: hour.addingTimeInterval(Double(i) * 3600), temperature: temperature, condition: .clear)
                h.modelCount = 6
                h.modelsWet = 0
                return h
            }
            return f
        }
        let dryRadar = RadarNow(rainMmPerHour: 0, snowCmPerHour: 0, time: now)
        XCTAssertEqual(campbellville().applyingRadar(dryRadar).current.condition, .snow)
        // Farther than 10 km, or air too mild for snow to hold, the dry radar still wins.
        XCTAssertNotEqual(campbellville(km: 14).applyingRadar(dryRadar).current.condition, .snow)
        XCTAssertNotEqual(campbellville(temperature: 4).applyingRadar(dryRadar).current.condition, .snow)
    }

    /// 1 Jan 2027, 9:22 pm in Milton (Apple TV): "Flurries" from a 0.18 cm/h echo at 1° and 95%, Pearson
    /// reporting light snow 30 km away, every model dry this hour. It wasn't snowing.
    func testFaintEchoWithEveryModelDryIsOnlyPossible() {
        let now = Date()
        func jan1(wet: Int = 0, km: Double = 30) -> Forecast {
            var f = forecast(temperature: 1, humidity: 95, snowAt: nil, now: now)
            f.observation?.noteDrizzle(station: "Toronto Pearson Int'l Airport", km: km, condition: .snow,
                                       observedAt: now.addingTimeInterval(-1200), now: now)
            var h = HourlyForecast(time: now.addingTimeInterval(-900), temperature: 1, condition: .overcast)
            h.modelCount = 10
            h.modelsWet = wet
            f.hourly = [h]
            return f
        }
        let faint = RadarNow(rainMmPerHour: 0.14, snowCmPerHour: 0.18, time: now)
        let shown = jan1().applyingRadar(faint)
        XCTAssertEqual(shown.current.condition, .snow)
        XCTAssertEqual(shown.observation?.conditionText, "Flurries possible")
        XCTAssertTrue(shown.showsFlurriesPossible)
        // Not noted as snow that fell today.
        XCTAssertTrue(FellToday.updated([], with: shown, at: now).isEmpty)
        // Some models snowing, snow reported within 10 km, or a stronger echo: stated as fact.
        XCTAssertEqual(jan1(wet: 3).applyingRadar(faint).observation?.conditionText, "Flurries")
        XCTAssertEqual(jan1(km: 8).applyingRadar(faint).observation?.conditionText, "Flurries")
        XCTAssertEqual(jan1().applyingRadar(RadarNow(rainMmPerHour: 0.5, snowCmPerHour: 0.4, time: now))
            .observation?.conditionText, "Light snow")
    }
}

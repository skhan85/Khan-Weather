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

    func testWetBulb() {
        XCTAssertEqual(RadarNow.wetBulb(temperature: 3.8, humidity: 64), 0.7, accuracy: 0.15)
        XCTAssertEqual(RadarNow.wetBulb(temperature: 4, humidity: 90), 3.0, accuracy: 0.15)
        XCTAssertEqual(RadarNow.wetBulb(temperature: 20, humidity: 50), 13.7, accuracy: 0.3)
    }

    func testDryColdAirMakesEchoesSnow() {
        let echo = RadarNow(rainMmPerHour: 0.9, snowCmPerHour: 0.7, time: Date())
        // 3.8° and 70% with snow reported nearby: snow, even with the models typing rain.
        XCTAssertEqual(echo.typed(byTemperature: 3.8, models: .rain, humidity: 70, snowNearby: true).condition, .snow)
        // Same air, models say snow: snow.
        XCTAssertEqual(echo.typed(byTemperature: 3.8, models: .snow, humidity: 70).condition, .snow)
        // Same air, nothing says snow: rain (at 4° and 60-70% snow lands only about a quarter of the time).
        XCTAssertEqual(echo.typed(byTemperature: 3.8, humidity: 70).condition, .rain)
        // Damp air at 3.8° stays rain whatever is reported 30 km away.
        XCTAssertEqual(echo.typed(byTemperature: 3.8, models: .snow, humidity: 92, snowNearby: true).condition, .rain)
        // 6° and up is rain.
        XCTAssertEqual(echo.typed(byTemperature: 6.5, models: .snow, humidity: 40, snowNearby: true).condition, .rain)
        // Below 3° in dry air with the models split: snow (wet-bulb below 1°).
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

        // With no snow reported anywhere, a light rain echo in 70% air at 3.8° is still left out.
        let noReport = forecast(snowAt: nil, now: now)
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
}

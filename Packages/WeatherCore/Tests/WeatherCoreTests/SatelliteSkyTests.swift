import XCTest
@testable import WeatherCore

/// Daytime sky from the weather satellites (tools/score_satellite.py). Same cases as SatelliteSkyTest.kt.
final class SatelliteSkyTests: XCTestCase {
    static let milton = Coordinate(latitude: 43.513, longitude: -79.882)

    func forecast(_ condition: WeatherCondition = .overcast, isDay: Bool = true) -> Forecast {
        let now = Date()
        let current = CurrentConditions(time: now, temperature: 5, feelsLike: 3, feelsLikeKind: .apparent,
                                        humidity: 70, condition: condition, isDay: isDay)
        return Forecast(location: Self.milton, timeZoneIdentifier: "America/Toronto", current: current,
                        hourly: [], daily: [], source: "t", fetchedAt: now)
    }

    func sky(_ index: Double, minutesAgo: Double = 25, sun: Double = 30, now: Date = Date()) -> SatelliteSky {
        SatelliteSky(time: now.addingTimeInterval(-minutesAgo * 60), clearSkyIndex: index, directIndex: nil,
                     sunElevation: sun)
    }

    func testSunAndClearSkyMatchTheScorer() {
        // tools/score_satellite.py: Milton, 21 Jun 2026 17:20 UTC.
        let t = Date(timeIntervalSince1970: 1_782_062_400)   // 2026-06-21T17:20:00Z
        XCTAssertEqual(SatelliteSky.sunElevation(at: t, latitude: 43.5, longitude: -79.9), 69.95, accuracy: 0.02)
        let cs = SatelliteSky.clearSky(at: t, latitude: 43.5, longitude: -79.9, elevation: 200)
        XCTAssertEqual(cs?.ghi ?? 0, 951.3, accuracy: 0.5)
        XCTAssertEqual(cs?.dni ?? 0, 903.7, accuracy: 0.5)
        XCTAssertNil(SatelliteSky.clearSky(at: t.addingTimeInterval(12 * 3600), latitude: 43.5, longitude: -79.9, elevation: 200))
    }

    func testBrightSunSaysClearAndDimSaysCloudy() {
        let now = Date()
        let sunny = forecast(.overcast).applyingSatelliteSky(sky(SatelliteSky.clearAtOrAbove + 0.1, now: now), now: now)
        XCTAssertEqual(sunny.current.condition, .clear)
        XCTAssertEqual(sunny.skySource, "the weather satellite, 25 min ago")
        let dim = forecast(.clear).applyingSatelliteSky(sky(SatelliteSky.cloudyBelow - 0.35, now: now), now: now)
        XCTAssertEqual(dim.current.condition, .overcast)
        XCTAssertEqual(forecast(.clear).applyingSatelliteSky(sky(0.75, now: now), now: now).current.condition, .mostlyCloudy)
        XCTAssertEqual(forecast(.overcast).applyingSatelliteSky(sky(0.95, now: now), now: now).current.condition, .mainlyClear)
    }

    func testFirstHourFollowsTheCard() {
        let now = Date()
        var f = forecast(.overcast)
        f.hourly = [HourlyForecast(time: now.addingTimeInterval(-600), temperature: 5, condition: .overcast, isDay: true)]
        let shown = f.applyingSatelliteSky(sky(SatelliteSky.clearAtOrAbove + 0.1, now: now), now: now)
        XCTAssertEqual(shown.hoursStartingNow(from: now).first?.condition, shown.current.condition)
    }

    func testLeavesRainNightStaleLowSunAndLocalStationsAlone() {
        let now = Date()
        let bright = sky(SatelliteSky.clearAtOrAbove + 0.1, now: now)
        XCTAssertEqual(forecast(.rain).applyingSatelliteSky(bright, now: now).current.condition, .rain)
        XCTAssertEqual(forecast(.fog).applyingSatelliteSky(bright, now: now).current.condition, .fog)
        XCTAssertEqual(forecast(.overcast, isDay: false).applyingSatelliteSky(bright, now: now).current.condition, .overcast)
        XCTAssertEqual(forecast().applyingSatelliteSky(sky(1.0, minutesAgo: 120, now: now), now: now).current.condition, .overcast)
        XCTAssertEqual(forecast().applyingSatelliteSky(sky(1.0, sun: 5, now: now), now: now).current.condition, .overcast)
        var local = forecast()
        local.observation = Observation(stationName: "Hamilton", observedAt: now, temperature: 5, distanceKm: 4)
        local.observation?.condition = .overcast
        XCTAssertEqual(local.applyingSatelliteSky(bright, now: now).current.condition, .overcast, "a station's own sky wins")
    }

    func testParsesNewestStep() throws {
        let now = Date(timeIntervalSince1970: 1_782_062_400 + 1500)
        let t0 = 1_782_062_400.0 - 1200
        let json = """
        {"elevation": 200, "hourly": {"time": [\(t0), \(t0 + 600), \(t0 + 1200), \(t0 + 1800)],
         "shortwave_radiation": [900, 880, 300, null], "direct_normal_irradiance": [850, 820, 0, null]}}
        """
        let s = try XCTUnwrap(SatelliteSkyProvider.parse(Data(json.utf8), at: Coordinate(latitude: 43.5, longitude: -79.9), now: now))
        XCTAssertEqual(s.time.timeIntervalSince1970, t0 + 1200)
        XCTAssertEqual(s.clearSkyIndex, 300 / 951, accuracy: 0.02)
        XCTAssertEqual(s.directIndex ?? -1, 0, accuracy: 0.001)
    }
}

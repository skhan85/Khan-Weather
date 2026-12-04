import XCTest
@testable import WeatherCore

final class ObservedHighTests: XCTestCase {
    let milton = Coordinate(latitude: 43.5183, longitude: -79.8774)
    // 3 Dec 2026, 9:20 pm EST
    let evening = Date(timeIntervalSince1970: 1796350800)

    func testWindowIsTenToSixLocalSolarTime() {
        let w = ObservedHigh.windowEpochs(now: evening, longitude: milton.longitude)
        XCTAssertEqual(w.count, 9)
        // Milton's solar noon is about 12:19 EST = 17:19 UTC, so 10:00 solar ≈ 15 UTC, 18:00 ≈ 23 UTC.
        XCTAssertEqual(w.first, 1796310000)   // 3 Dec 15:00 UTC
        XCTAssertEqual(w.last, 1796338800)    // 3 Dec 23:00 UTC
        XCTAssertTrue(ObservedHigh.isReady(now: evening, longitude: milton.longitude))
        XCTAssertFalse(ObservedHigh.isReady(now: Date(timeIntervalSince1970: 1796328000), longitude: milton.longitude))
    }

    func testDeltaIsInverseDistanceMeanShrunkByBand() {
        XCTAssertNil(ObservedHigh.delta([]))
        XCTAssertNil(ObservedHigh.delta([(90.0, 2.0)]))
        XCTAssertEqual(ObservedHigh.delta([(15.0, 1.0)])!, 0.7, accuracy: 1e-9)
        // 20 km (k .55) and 40 km (k .45): weights 1/400 and 1/1600.
        let d = ObservedHigh.delta([(20.0, 1.0), (40.0, -1.0)])!
        let num: Double = 0.55 / 400.0 - 0.45 / 1600.0
        let den: Double = 1.0 / 400.0 + 1.0 / 1600.0
        XCTAssertEqual(d, num / den, accuracy: 1e-9)
        XCTAssertEqual(ObservedHigh.delta([(10.0, 20.0)])!, 4)
    }

    func testRecordedHighNeedsEveryHour() {
        let w: [Double] = [0, 3600, 7200]
        let full: [(time: Double, temp: Double)] = [(60.0, 5.0), (3500.0, 8.0), (7300.0, 6.0), (8700.0, 30.0)]
        let gap: [(time: Double, temp: Double)] = [(60.0, 5.0), (7300.0, 6.0)]
        XCTAssertEqual(ObservedHigh.recordedHigh(full, window: w), 8)
        XCTAssertNil(ObservedHigh.recordedHigh(gap, window: w))
    }

    func testModelMeansFromArrayAndObject() {
        let one = #"{"hourly":{"time":[100,200],"temperature_2m_gfs_seamless":[1,2],"temperature_2m_ecmwf_ifs025":[3,4],"temperature_2m_ecmwf_aifs025_single":[5,null],"temperature_2m_icon_seamless":[7,8],"temperature_2m_ukmo_seamless":[9,10],"temperature_2m_gem_seamless":[11,12]}}"#
        let m = ObservedHigh.parseModelMeans(Data(one.utf8))
        XCTAssertEqual(m.count, 1)
        XCTAssertEqual(m[0][100]!, 6, accuracy: 1e-9)
        XCTAssertEqual(m[0][200]!, 7.2, accuracy: 1e-9)
        let two = Data("[\(one),\(one)]".utf8)
        XCTAssertEqual(ObservedHigh.parseModelMeans(two).count, 2)
    }

    private func forecast(high: Double, hours: [(Double, Double)], now: Double, nowTemp: Double) -> Forecast {
        let tz = "America/Toronto"
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: tz)!
        let day = cal.startOfDay(for: Date(timeIntervalSince1970: now))
        let current = CurrentConditions(time: Date(timeIntervalSince1970: now), temperature: nowTemp, feelsLike: nowTemp,
                                        feelsLikeKind: .apparent, condition: .overcast, isDay: false)
        let hourly = hours.map { HourlyForecast(time: Date(timeIntervalSince1970: $0.0), temperature: $0.1, feelsLike: $0.1,
                                                condition: .overcast) }
        return Forecast(location: milton, timeZoneIdentifier: tz, current: current, hourly: hourly,
                        daily: [DailyForecast(date: day, high: high, low: 4, condition: .overcast)],
                        source: "t", fetchedAt: Date(timeIntervalSince1970: now))
    }

    func testLowerHighCapsTodaysPastHoursAndNeverGoesBelowNow() {
        let f = forecast(high: 15.0, hours: [(1796324400, 14.3), (1796328000, 14.0), (1796353200, 9.0)],
                         now: evening.timeIntervalSince1970, nowTemp: 10.5)
        let c = ObservedHighCorrection(delta: -0.8, windowEnd: Date(timeIntervalSince1970: 1796338800), airports: [])
        let out = f.applyingObservedHigh(c)
        XCTAssertEqual(out.daily[0].high, 14.2, accuracy: 1e-9)
        XCTAssertEqual(out.hourly[0].temperature, 14.2, accuracy: 1e-9)
        XCTAssertEqual(out.hourly[1].temperature, 14.0, accuracy: 1e-9)
        XCTAssertEqual(out.hourly[2].temperature, 9.0, accuracy: 1e-9)
        let big = ObservedHighCorrection(delta: -4, windowEnd: c.windowEnd, airports: [])
        XCTAssertEqual(f.applyingObservedHigh(big).daily[0].high, 11.0, accuracy: 1e-9)
        XCTAssertEqual(f.applyingObservedHigh(nil), f)
    }

    func testCorrectionForAnotherDayIsIgnored() {
        let f = forecast(high: 15.0, hours: [], now: evening.timeIntervalSince1970 + 86400, nowTemp: 8)
        let c = ObservedHighCorrection(delta: -1, windowEnd: Date(timeIntervalSince1970: 1796338800), airports: [])
        XCTAssertEqual(f.applyingObservedHigh(c).daily[0].high, 15.0)
    }
}

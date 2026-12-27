import XCTest
@testable import WeatherCore

/// Same cases as WinterHeadsUpTest.kt.
final class WinterHeadsUpTests: XCTestCase {
    private let tz = "America/Toronto"
    /// 2026-12-15 2:00 PM in Toronto.
    private let twoPM = Date(timeIntervalSince1970: 1_797_361_200)

    private func hour(_ t: Date, temp: Double, rain: Double = 0, snow: Double = 0, pop: Double = 0,
                      condition: WeatherCondition? = nil, models: Int? = nil, freezing: Int? = nil) -> HourlyForecast {
        let wet = rain > 0 || snow > 0
        var h = HourlyForecast(time: t, temperature: temp, precipitationProbability: pop,
                               precipitation: rain + snow * 0.7,
                               condition: condition ?? (snow > 0 ? .snow : wet ? .rain : .overcast))
        h.rain = rain
        h.snowfall = snow
        h.modelCount = models
        h.modelsFreezing = freezing
        return h
    }

    private func forecast(_ hours: [HourlyForecast], now: Date) -> Forecast {
        let current = CurrentConditions(time: now, temperature: 2, feelsLike: 0, feelsLikeKind: .windChill,
                                        condition: .overcast, isDay: true)
        return Forecast(location: Coordinate(latitude: 43.513, longitude: -79.882), timeZoneIdentifier: tz,
                        current: current, hourly: hours, daily: [], source: "test", fetchedAt: now)
    }

    /// Hours 1...24 after `now`; `icy(i)` gives the i-th hour's settings or nil for a dry 2° hour.
    private func hours(from now: Date, _ make: (Int, Date) -> HourlyForecast?) -> [HourlyForecast] {
        (1...24).map { i in
            let t = now.addingTimeInterval(Double(i) * 3600)
            return make(i, t) ?? hour(t, temp: 2)
        }
    }

    func testRainBelowZeroWithModelsAgreeingIsIce() throws {
        let f = forecast(hours(from: twoPM) { i, t in
            (13...16).contains(i) ? hour(t, temp: i == 14 ? -1.5 : -0.5, rain: 0.8, pop: i == 15 ? 80 : 60, models: 8, freezing: 6) : nil
        }, now: twoPM)
        let ice = try XCTUnwrap(WinterHeadsUp.ice(f, now: twoPM))
        XCTAssertEqual(ice.start, twoPM.addingTimeInterval(13 * 3600))
        XCTAssertEqual(ice.end, twoPM.addingTimeInterval(17 * 3600))
        XCTAssertFalse(ice.drizzleOnly)
        XCTAssertEqual(ice.coldest, -1.5)
        XCTAssertEqual(ice.chance, 80)
        XCTAssertNil(ice.fireAt)
        XCTAssertEqual(WinterHeadsUp.iceTitle(ice), "Freezing rain likely")
    }

    func testFewModelsFreezingIsNotIce() {
        let f = forecast(hours(from: twoPM) { i, t in
            (13...16).contains(i) ? hour(t, temp: -0.5, rain: 0.8, pop: 80, models: 8, freezing: 3) : nil
        }, now: twoPM)
        XCTAssertNil(WinterHeadsUp.ice(f, now: twoPM))
    }

    func testMostlySnowIsNotIce() {
        let f = forecast(hours(from: twoPM) { i, t in
            i == 5 ? hour(t, temp: -1, rain: 0.2, snow: 2, pop: 80) : nil
        }, now: twoPM)
        XCTAssertNil(WinterHeadsUp.ice(f, now: twoPM))
    }

    func testNamedFreezingDrizzleSoon() throws {
        let f = forecast(hours(from: twoPM) { i, t in
            i == 2 ? hour(t, temp: 0, rain: 0.1, pop: 45, condition: .freezingDrizzle) : nil
        }, now: twoPM)
        let ice = try XCTUnwrap(WinterHeadsUp.ice(f, now: twoPM))
        XCTAssertTrue(ice.drizzleOnly)
        XCTAssertEqual(WinterHeadsUp.iceTitle(ice), "Freezing drizzle possible")
    }

    func testIceFoundAtMidnightWaitsFor7AM() throws {
        let midnight = twoPM.addingTimeInterval(10 * 3600)
        let f = forecast(hours(from: midnight) { i, t in
            i == 9 ? hour(t, temp: -1, rain: 1, pop: 70, condition: .freezingRain) : nil
        }, now: midnight)
        let ice = try XCTUnwrap(WinterHeadsUp.ice(f, now: midnight))
        XCTAssertEqual(ice.fireAt, midnight.addingTimeInterval(7 * 3600))
    }

    func testSnowTonightTotalsTheNightAndWaitsFor6PM() throws {
        let threePM = twoPM.addingTimeInterval(3600)
        let f = forecast(hours(from: threePM) { i, t in
            // 7 PM to 2 AM: 1 cm an hour. 10 AM tomorrow is outside the night.
            (4...11).contains(i) ? hour(t, temp: -3, snow: 1, pop: 70)
                : i == 19 ? hour(t, temp: -3, snow: 5, pop: 90) : nil
        }, now: threePM)
        let snow = try XCTUnwrap(WinterHeadsUp.snowTonight(f, now: threePM))
        XCTAssertEqual(snow.centimetres, 8, accuracy: 0.001)
        XCTAssertEqual(snow.start, threePM.addingTimeInterval(4 * 3600))
        XCTAssertEqual(snow.end, threePM.addingTimeInterval(12 * 3600))
        XCTAssertEqual(snow.fireAt, threePM.addingTimeInterval(3 * 3600))
        XCTAssertEqual(snow.dayKey, "2026-12-15")
        XCTAssertEqual(WinterHeadsUp.snowTitle(snow, unit: .metric), "About 8 cm of snow tonight")
    }

    func testNoSnowHeadsUpForALittleSnowOrLateAtNight() {
        let threePM = twoPM.addingTimeInterval(3600)
        let light = forecast(hours(from: threePM) { i, t in
            (4...6).contains(i) ? hour(t, temp: -3, snow: 0.5, pop: 70) : nil
        }, now: threePM)
        XCTAssertNil(WinterHeadsUp.snowTonight(light, now: threePM))
        let elevenPM = twoPM.addingTimeInterval(9 * 3600)
        let late = forecast(hours(from: elevenPM) { i, t in
            (1...6).contains(i) ? hour(t, temp: -3, snow: 2, pop: 80) : nil
        }, now: elevenPM)
        XCTAssertNil(WinterHeadsUp.snowTonight(late, now: elevenPM))
    }

    /// Rain 3-5 PM at 2°, then -1.5° from 8 PM falling to -4.5° by 2 AM.
    private func refreezeHours(freezing: Int, freezeFrom: Int = 6) -> [HourlyForecast] {
        hours(from: twoPM) { i, t in
            if (1...3).contains(i) { return hour(t, temp: 2, rain: 1, pop: 80) }
            if (freezeFrom...(freezeFrom + 6)).contains(i) {
                return hour(t, temp: -1.5 - Double(i - freezeFrom) * 0.5, models: 8, freezing: freezing)
            }
            return hour(t, temp: 0.5)
        }
    }

    func testRainThenFreezeIsIcyRoads() throws {
        let r = try XCTUnwrap(WinterHeadsUp.refreeze(forecast(refreezeHours(freezing: 7), now: twoPM), now: twoPM))
        XCTAssertEqual(r.wetUntil, twoPM.addingTimeInterval(4 * 3600))
        XCTAssertEqual(r.freezeAt, twoPM.addingTimeInterval(6 * 3600))
        XCTAssertEqual(r.coldest, -4.5, accuracy: 0.001)
    }

    func testNoIcyRoadsWhenFewModelsFreezeOrTheFreezeIsLate() {
        XCTAssertNil(WinterHeadsUp.refreeze(forecast(refreezeHours(freezing: 2), now: twoPM), now: twoPM))
        XCTAssertNil(WinterHeadsUp.refreeze(forecast(refreezeHours(freezing: 7, freezeFrom: 13), now: twoPM), now: twoPM))
    }

    func testNoIcyRoadsWithoutRain() {
        let f = forecast(hours(from: twoPM) { i, t in i >= 6 ? hour(t, temp: -3, models: 8, freezing: 8) : nil }, now: twoPM)
        XCTAssertNil(WinterHeadsUp.refreeze(f, now: twoPM))
    }
}

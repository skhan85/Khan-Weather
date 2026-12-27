import XCTest
@testable import WeatherCore

/// Today's row in the daily list counts only the rest of today, so it agrees with the Today and
/// tonight cards and the hourly curve (15 Dec 2026, Milton: 77% and 2 mm of snow on the list
/// from flurries that ended by 1 AM, while every card and hour after 7 AM was dry and cloudy).
final class RestOfTodayTests: XCTestCase {
    let toronto = TimeZone(identifier: "America/Toronto")!
    let models = ["gem_seamless", "gfs_seamless", "ecmwf_ifs025", "icon_seamless", "ukmo_seamless", "hrrr"]

    /// Midnight, 15 Dec 2026, Toronto.
    var midnight: Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = toronto
        return c.date(from: DateComponents(year: 2026, month: 12, day: 15))!
    }

    struct Wet {
        var chance: Double
        var mm: Double
        var snow: Bool
    }

    /// Two days of hours from midnight on the 15th. `wet(h)` gives an hour's chance, mm and kind.
    func forecast(wet: (Int) -> Wet?) -> Forecast {
        let hours = (0..<48).map { h -> HourlyForecast in
            let w = wet(h)
            var hour = HourlyForecast(time: midnight.addingTimeInterval(Double(h) * 3600), temperature: 1,
                                      precipitationProbability: w?.chance ?? 2, precipitation: w?.mm ?? 0,
                                      condition: w.map { $0.snow ? WeatherCondition.snow : WeatherCondition.rain } ?? .overcast,
                                      isDay: (7...16).contains(h % 24))
            hour.rain = w.map { $0.snow ? 0 : $0.mm } ?? 0
            hour.snowfall = w.map { $0.snow ? $0.mm / SnowWater.mmPerCm : 0 } ?? 0
            hour.modelPrecipitation = Dictionary(uniqueKeysWithValues: models.map { ($0, w?.mm ?? 0) })
            return hour
        }
        let dayHours = hours.prefix(24)
        let current = CurrentConditions(time: midnight, temperature: 1, feelsLike: -2, feelsLikeKind: .apparent,
                                        condition: .overcast, isDay: false)
        var today = DailyForecast(date: midnight, high: 4, low: -1, precipitationProbability: 77, condition: .snow,
                                  rainSum: dayHours.reduce(0) { $0 + ($1.rain ?? 0) },
                                  snowfallSum: dayHours.reduce(0) { $0 + ($1.snowfall ?? 0) })
        today.precipitationHours = Double(dayHours.filter { ($0.precipitation ?? 0) >= 0.1 }.count)
        let tomorrow = DailyForecast(date: midnight.addingTimeInterval(86400), high: 2, low: -2,
                                     precipitationProbability: 20, condition: .overcast)
        return Forecast(location: Coordinate(latitude: 43.52, longitude: -79.88), timeZoneIdentifier: "America/Toronto",
                        current: current, hourly: hours, daily: [today, tomorrow], source: "test", fetchedAt: midnight)
    }

    /// 25 Dec, 10:52 am in Milton: flurrying now, no model snow in the hours left, row showed a cloud.
    func testFallingNowMakesTodayWet() throws {
        var f = forecast { _ in nil }
        let late = midnight.addingTimeInterval(10 * 3600 + 52 * 60)
        f.current.time = late
        f.current.condition = .snow
        XCTAssertEqual(f.displayDay(at: late)?.condition, .snowShowers)
        f.current.condition = .overcast
        XCTAssertEqual(f.displayDay(at: late)?.condition, .overcast)
    }

    /// 25 Dec in Milton: flurries in the morning, and at 6 pm today's row was still a dry cloud.
    func testSnowEarlierTodayStaysOnTodaysRow() throws {
        var f = forecast { _ in nil }
        let morning = midnight.addingTimeInterval(10 * 3600 + 50 * 60)
        f.current.time = morning
        f.current.condition = .snow
        // A Now card that only the forecast made snowy isn't remembered (27 Dec in Milton).
        XCTAssertTrue(FellToday.updated([], with: f, at: morning).isEmpty)
        f.skySource = "snow reported at Toronto Pearson, with snow showers about (radar can't see light flurries)"
        let list = FellToday.updated([], with: f, at: morning)
        XCTAssertEqual(list.count, 1)
        // Entries saved before this rule carry no source and don't count.
        let old = FellToday(day: list[0].day, latitude: list[0].latitude, longitude: list[0].longitude, condition: .snow)
        XCTAssertNil(f.noting(fellToday: [old], at: morning).fellToday)
        // Evening: dry Now card, models dry all day.
        let evening = midnight.addingTimeInterval(18 * 3600 + 9 * 60)
        f.current.time = evening
        f.current.condition = .overcast
        f.skySource = nil
        let kept = FellToday.updated(list, with: f, at: evening)
        XCTAssertEqual(kept, list)
        XCTAssertEqual(f.noting(fellToday: kept, at: evening).displayDay(at: evening)?.condition, .snowShowers)
        // Not the next day, and not 30 km away.
        let tomorrow = evening.addingTimeInterval(86400)
        XCTAssertTrue(FellToday.updated(kept, with: f, at: tomorrow).isEmpty)
        var far = f
        far.location = Coordinate(latitude: 43.79, longitude: -79.88)
        XCTAssertNil(far.noting(fellToday: kept, at: evening).fellToday)
    }

    func testSnowThatEndedOvernightLeavesTodayDry() throws {
        // 1 mm of snow at midnight and 1 AM, dry after.
        let f = forecast { h -> Wet? in
            if h == 0 { return Wet(chance: 83, mm: 1, snow: true) }
            if h == 1 { return Wet(chance: 42, mm: 1, snow: true) }
            return nil
        }
        let morning = midnight.addingTimeInterval(7 * 3600 + 33 * 60)
        let today = try XCTUnwrap(f.displayDay(at: morning))
        XCTAssertEqual(today.precipitationProbability, 2)
        XCTAssertEqual(today.snowfallSum ?? -1, 0, accuracy: 1e-9)
        XCTAssertEqual(today.rainSum ?? -1, 0, accuracy: 1e-9)
        XCTAssertEqual(today.precipitationHours, 0)
        XCTAssertEqual(today.condition, .overcast)
        XCTAssertFalse(today.isMixedPrecipitation)
        // The cards agree: no part of the rest of today is wet.
        XCTAssertTrue(f.dayParts(at: morning).allSatisfy { !$0.condition.isPrecipitation })
        // Tomorrow is untouched.
        XCTAssertEqual(f.displayDaily(at: morning)[1].precipitationProbability, 20)
    }

    func testBeforeAnyHourHasPassedTheWholeDayCounts() throws {
        let f = forecast { h -> Wet? in
            if h == 0 { return Wet(chance: 83, mm: 1, snow: true) }
            if h == 1 { return Wet(chance: 42, mm: 1, snow: true) }
            return nil
        }
        let justAfterMidnight = midnight.addingTimeInterval(30 * 60)
        let today = try XCTUnwrap(f.displayDay(at: justAfterMidnight))
        XCTAssertEqual(today.precipitationProbability, 77)
        XCTAssertEqual(today.condition, .snow)
        XCTAssertEqual(today.snowfallSum ?? 0, 2 / SnowWater.mmPerCm, accuracy: 1e-9)
    }

    func testRainStillToComeKeepsTodayWet() throws {
        // Overnight snow, then rain from 2 to 4 PM that every model has.
        let f = forecast { h -> Wet? in
            if h == 0 { return Wet(chance: 83, mm: 1, snow: true) }
            if (14...16).contains(h) { return Wet(chance: 70, mm: 0.6, snow: false) }
            return nil
        }
        let morning = midnight.addingTimeInterval(7 * 3600 + 33 * 60)
        let today = try XCTUnwrap(f.displayDay(at: morning))
        // All six models are wet over the rest of the day: 0.25 * 70 + 0.75 * 100, below the day's 77.
        XCTAssertEqual(today.precipitationProbability, 77)
        XCTAssertEqual(today.rainSum ?? 0, 1.8, accuracy: 1e-9)
        XCTAssertEqual(today.snowfallSum ?? -1, 0, accuracy: 1e-9)
        XCTAssertEqual(today.condition, .rain)
        XCTAssertNil(today.summary)
    }

    /// 27 Dec, 3:10 pm in Milton: today's row showed snow at 21% while Afternoon and Evening were
    /// dry clouds and the week line said dry. The day's snow total, less what the past hours had,
    /// left more than the hours to come held.
    func testDaySnowTotalAboveTheHoursLeftDoesNotMakeTodaySnow() throws {
        var f = forecast { h -> Wet? in
            if (3...8).contains(h) { return Wet(chance: 40, mm: 0.3, snow: true) }
            if h == 20 { return Wet(chance: 15, mm: 0.1, snow: true) }
            return nil
        }
        // The day's total from another source: 3 cm, more than the hours add up to.
        f.daily[0].snowfallSum = 3
        let afternoon = midnight.addingTimeInterval(15 * 3600 + 10 * 60)
        let today = try XCTUnwrap(f.displayDay(at: afternoon))
        XCTAssertFalse(today.condition.isPrecipitation)
        XCTAssertTrue(f.dayParts(at: afternoon).filter { $0.start < midnight.addingTimeInterval(86400) }
            .allSatisfy { !$0.condition.isPrecipitation })
    }
}

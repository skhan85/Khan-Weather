import XCTest
@testable import WeatherCore

/// 25 Dec 2026 in Milton: flurries in the morning, no model snow, today's row a dry cloud by 6 pm.
final class ReportedTodayTests: XCTestCase {
    let milton = Coordinate(latitude: 43.5183, longitude: -79.8774)
    let toronto = TimeZone(identifier: "America/Toronto")!

    func metar(_ id: String, _ lat: Double, _ lon: Double, _ t: Date, _ wx: String?) -> String {
        let w = wx.map { "\"wxString\":\"\($0)\"," } ?? ""
        return "{\"icaoId\":\"\(id)\",\"lat\":\(lat),\"lon\":\(lon),\(w)\"obsTime\":\(Int(t.timeIntervalSince1970))}"
    }

    func day(_ h: Double) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = toronto
        return c.date(from: DateComponents(year: 2026, month: 12, day: 25))!.addingTimeInterval(h * 3600)
    }

    func testTwoAirportsWithSnowInTwoHoursEachCount() throws {
        let rows = [
            metar("CYYZ", 43.677, -79.631, day(6), "-SHSN"), metar("CYYZ", 43.677, -79.631, day(7.4), "-SHSN"),
            metar("CYHM", 43.173, -79.935, day(8), "-SN"), metar("CYHM", 43.173, -79.935, day(9), "-SN"),
            metar("CYHM", 43.173, -79.935, day(10), nil),
        ]
        let data = Data("[\(rows.joined(separator: ","))]".utf8)
        let r = try XCTUnwrap(TodayReports.evaluate(data, near: milton, timeZone: toronto, now: day(18)))
        XCTAssertEqual(r.condition, .snowShowers)
        XCTAssertEqual(r.day, "2026-12-25")
        XCTAssertEqual(r.stations, ["CYYZ", "CYHM"])
        // Yesterday's reports don't count for today.
        XCTAssertNil(TodayReports.evaluate(data, near: milton, timeZone: toronto, now: day(30)))
    }

    func testOneAirportAloneDoesNotCount() {
        let rows = [
            metar("CYYZ", 43.677, -79.631, day(6), "-SHSN"), metar("CYYZ", 43.677, -79.631, day(7), "-SHSN"),
            metar("CYHM", 43.173, -79.935, day(8), "-SN"),
        ]
        let data = Data("[\(rows.joined(separator: ","))]".utf8)
        XCTAssertNil(TodayReports.evaluate(data, near: milton, timeZone: toronto, now: day(18)))
    }

    func testReportedTodayFillsADryTodayRow() throws {
        let current = CurrentConditions(time: day(18), temperature: -2, feelsLike: -6, feelsLikeKind: .windChill,
                                        condition: .overcast, isDay: false)
        let hours = (0..<48).map { HourlyForecast(time: day(Double($0)), temperature: -2, precipitationProbability: 5,
                                                   precipitation: 0, condition: .overcast, isDay: (7...16).contains($0 % 24)) }
        let today = DailyForecast(date: day(0), high: -1, low: -3, precipitationProbability: 5, condition: .overcast)
        var f = Forecast(location: milton, timeZoneIdentifier: "America/Toronto", current: current, hourly: hours,
                         daily: [today], source: "t", fetchedAt: day(18))
        XCTAssertEqual(f.displayDay(at: day(18))?.condition, .overcast)
        f = f.applyingReportedToday(ReportedToday(day: "2026-12-25", condition: .snowShowers, stations: ["CYYZ", "CYHM"]))
        XCTAssertEqual(f.displayDay(at: day(18))?.condition, .snowShowers)
        XCTAssertEqual(f.displayDay(at: day(30))?.condition, .overcast)
    }
}

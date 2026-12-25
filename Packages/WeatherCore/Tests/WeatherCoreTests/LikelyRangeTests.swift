import XCTest
@testable import WeatherCore

final class LikelyRangeTests: XCTestCase {
    func testRangeTextShowsOnlyWideParts() {
        var d = DailyForecast(date: Date(), high: 4, low: -2, condition: .overcast)
        XCTAssertNil(d.likelyRangeText(unit: .celsius))
        (d.highRangeDown, d.highRangeUp) = (1.2, 1.9)      // 2.8 to 5.9: 3° to 6°
        (d.lowRangeDown, d.lowRangeUp) = (0.3, 0.4)        // -2.3 to -1.6: -2° to -2°
        XCTAssertEqual(d.likelyRangeText(unit: .celsius), "High 3° to 6°")
        (d.lowRangeDown, d.lowRangeUp) = (1.5, 1.0)
        XCTAssertEqual(d.likelyRangeText(unit: .celsius), "High 3° to 6°, low -4° to -1°")
    }

    func testAppNumbersKeptWhenModelsWrittenLater() {
        var log = AccuracyLog()
        log.record(AccuracyLog.Forecast(day: "2026-12-24", highs: [:], lows: [:], appHigh: 4, appLow: -2))
        log.record(AccuracyLog.Forecast(day: "2026-12-24", highs: [:], lows: [:], appHigh: 9, appLow: 9))
        XCTAssertEqual(log.forecasts.first?.appHigh, 4)
        log.record(AccuracyLog.Observed(day: "2026-12-24", high: 5, low: -1, station: "Milton"))
        let c = log.latestAppCheck(today: "2026-12-25")
        XCTAssertEqual(c?.saidHigh, 4)
        XCTAssertEqual(c?.wasLow, -1)
        XCTAssertNil(log.latestAppCheck(today: "2026-12-29"))       // older than three days
        XCTAssertEqual(log.appScore()?.days, 1)
        XCTAssertEqual(log.appScore()?.highError ?? 0, 1, accuracy: 0.001)
    }

    func testOldForecastWithoutAppNumbersGetsThem() {
        var log = AccuracyLog()
        log.record(AccuracyLog.Forecast(day: "2026-12-24", highs: ["gem_seamless": 3], lows: ["gem_seamless": -3]))
        log.record(AccuracyLog.Forecast(day: "2026-12-24", highs: [:], lows: [:], appHigh: 4, appLow: -2))
        XCTAssertEqual(log.forecasts.count, 1)
        XCTAssertEqual(log.forecasts[0].highs["gem_seamless"], 3)
        XCTAssertEqual(log.forecasts[0].appLow, -2)
    }
}

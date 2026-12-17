import XCTest
@testable import WeatherCore

/// Compare models counts today's rain, snow and icon from the hours still to come, like the Today row.
/// Same cases in android/core ModelComparisonRestOfTodayTest.kt.
final class ModelComparisonRestOfTodayTests: XCTestCase {
    /// Midnight Dec 15 2026 in Toronto, and 8 PM that evening.
    static let midnight: TimeInterval = 1797310800
    static let now = Date(timeIntervalSince1970: midnight + 20 * 3600)
    static let json = #"{"daily":{"time":[1797310800,1797397200],"weather_code_gem_seamless":[71,3],"temperature_2m_max_gem_seamless":[3.0,2.0],"temperature_2m_min_gem_seamless":[1.0,-2.0],"rain_sum_gem_seamless":[0,0],"showers_sum_gem_seamless":[0,0],"snowfall_sum_gem_seamless":[1.4,0],"weather_code_gfs_seamless":[61,61],"temperature_2m_max_gfs_seamless":[3.0,2.5],"temperature_2m_min_gfs_seamless":[0.0,-2.0],"rain_sum_gfs_seamless":[3.0,4.0],"showers_sum_gfs_seamless":[0,0],"snowfall_sum_gfs_seamless":[0,0],"weather_code_ecmwf_ifs025":[61,3],"temperature_2m_max_ecmwf_ifs025":[3.0,2.0],"temperature_2m_min_ecmwf_ifs025":[0.0,-1.0],"rain_sum_ecmwf_ifs025":[5.0,0],"showers_sum_ecmwf_ifs025":[0,0],"snowfall_sum_ecmwf_ifs025":[0,0]},"hourly":{"time":[1797382800,1797386400,1797390000,1797393600,1797397200,1797400800,1797404400,1797408000,1797411600,1797415200,1797418800,1797422400,1797426000,1797429600,1797433200,1797436800,1797440400,1797444000,1797447600,1797451200,1797454800,1797458400,1797462000,1797465600],"weather_code_gem_seamless":[3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3],"rain_gem_seamless":[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0],"showers_gem_seamless":[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0],"snowfall_gem_seamless":[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0],"weather_code_gfs_seamless":[61,3,61,3,3,61,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3],"rain_gfs_seamless":[9.0,0.0,0.5,0.0,0.0,2.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0],"showers_gfs_seamless":[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],"snowfall_gfs_seamless":[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0]}}"#

    func row(_ days: [ModelDay], _ model: WeatherModel, day: Int = 0) throws -> ModelDay {
        try XCTUnwrap(days.first { $0.model == model && $0.date.timeIntervalSince1970 == Self.midnight + Double(day) * 86_400 })
    }

    func testFlurriesThatAlreadyFellLeaveTodayDry() throws {
        let days = try ModelComparisonProvider.parse(Data(Self.json.utf8), models: [.canada, .us, .europe], now: Self.now)
        let gem = try row(days, .canada)
        XCTAssertEqual(gem.condition, .overcast)
        XCTAssertEqual(gem.rainMm, 0)
        XCTAssertEqual(gem.snowCm, 0)
        XCTAssertEqual(gem.high, 3.0, "the high stays midnight to midnight")
    }

    func testRainStillToComeCountsAndEarlierOrTomorrowsDoesNot() throws {
        let days = try ModelComparisonProvider.parse(Data(Self.json.utf8), models: [.canada, .us, .europe], now: Self.now)
        let gfs = try row(days, .us)
        XCTAssertEqual(gfs.rainMm ?? -1, 0.5, accuracy: 0.001)
        XCTAssertEqual(gfs.condition, .rain)
        XCTAssertEqual(try row(days, .us, day: 1).rainMm, 4.0, "tomorrow untouched")
    }

    func testAModelWithoutHoursKeepsItsWholeDay() throws {
        let days = try ModelComparisonProvider.parse(Data(Self.json.utf8), models: [.canada, .us, .europe], now: Self.now)
        XCTAssertEqual(try row(days, .europe).rainMm, 5.0)
    }

    func testWithoutNowTheWholeDayStays() throws {
        let days = try ModelComparisonProvider.parse(Data(Self.json.utf8), models: [.canada, .us, .europe])
        XCTAssertEqual(try row(days, .us).rainMm, 3.0)
        XCTAssertEqual(try row(days, .canada).condition, WeatherCondition(wmoCode: 71))
    }
}

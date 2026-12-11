import XCTest
@testable import WeatherCore

/// South Asia's hourly sky comes from the blend's cloud cover (ModelBlend.skyBlendRegions).
final class SkyBlendTests: XCTestCase {
    let lahore = Coordinate(latitude: 31.55, longitude: 74.34)
    let milton = Coordinate(latitude: 43.51, longitude: -79.88)

    /// Every region asks for cloud cover (it tells calm, clear hours apart); only South Asia's sky uses it.
    func testEveryRegionAsksForCloudCover() {
        XCTAssertEqual(BlendRegion.at(lahore).id, "sw_asia")
        XCTAssertTrue(OpenMeteoProvider().blendURL(for: lahore).absoluteString.contains("cloud_cover"))
        XCTAssertTrue(OpenMeteoProvider().blendURL(for: milton).absoluteString.contains("cloud_cover"))
        XCTAssertFalse(ModelBlend.skyBlendRegions.contains(BlendRegion.at(milton).id))
    }

    func testSkyClassEdges() {
        XCTAssertEqual(ModelBlend.skyCondition(cloudCover: 5), .clear)
        XCTAssertEqual(ModelBlend.skyCondition(cloudCover: 29), .mainlyClear)
        XCTAssertEqual(ModelBlend.skyCondition(cloudCover: 30), .partlyCloudy)
        XCTAssertEqual(ModelBlend.skyCondition(cloudCover: 75), .mostlyCloudy)
        XCTAssertEqual(ModelBlend.skyCondition(cloudCover: 95), .overcast)
    }

    private func blendJSON(_ t0: Int) -> Data {
        let models = Set((BlendRegion.at(lahore).models + BlendRegion.at(milton).models).map(\.rawValue)).sorted()
        var fields: [String] = []
        for m in models {
            fields.append("\"temperature_2m_\(m)\": [12.0, 12.0]")
            fields.append("\"cloud_cover_\(m)\": [90.0, 10.0]")
        }
        return "{\"hourly\": {\"time\": [\(t0), \(t0 + 3600)], \(fields.joined(separator: ", "))}}".data(using: .utf8)!
    }

    func testSouthAsiaHoursTakeTheBlendedSky() throws {
        let t0 = 1795000000 / 3600 * 3600
        let now = Date(timeIntervalSince1970: TimeInterval(t0))
        let temps = try OpenMeteoProvider.parseBlend(blendJSON(t0), region: .at(lahore), now: now, coordinate: lahore)
        XCTAssertEqual(try XCTUnwrap(temps.hourly[t0]?.cloudCover), 90, accuracy: 0.001)
        let hours = [HourlyForecast(time: now, temperature: 12, condition: .clear),
                     HourlyForecast(time: now.addingTimeInterval(3600), temperature: 12, condition: .rain)]
        let f = Forecast(location: lahore, timeZoneIdentifier: "Asia/Karachi",
                         current: CurrentConditions(time: now, temperature: 12, feelsLike: 12, feelsLikeKind: .apparent,
                                                    condition: .clear, isDay: true),
                         hourly: hours, daily: [], source: "test", fetchedAt: now).applying(temps)
        XCTAssertEqual(f.hourly[0].condition, .overcast, "a dry hour takes the blended sky")
        XCTAssertTrue(f.hourly[1].condition.isPrecipitation, "rain isn't turned into a clear sky")
    }

    func testElsewhereKeepsBestMatchSky() throws {
        let t0 = 1795000000 / 3600 * 3600
        let temps = try OpenMeteoProvider.parseBlend(blendJSON(t0), region: .at(milton),
                                                     now: Date(timeIntervalSince1970: TimeInterval(t0)), coordinate: milton)
        XCTAssertNil(temps.hourly[t0]?.cloudCover)
    }
}

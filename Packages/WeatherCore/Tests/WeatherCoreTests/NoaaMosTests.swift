import XCTest
@testable import WeatherCore

final class NoaaMosTests: XCTestCase {
    /// The Swift table must hold exactly the stations in mos-stations.json (Android reads the JSON).
    func testStationTableMatchesJSON() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("mos-stations.json")
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let rows = obj["stations"] as! [[Any]]
        XCTAssertEqual(rows.count, NoaaMos.stations.count)
        XCTAssertEqual(rows.first?.first as? String, NoaaMos.stations.first?.icao)
        XCTAssertEqual(rows.last?.first as? String, NoaaMos.stations.last?.icao)
    }

    func testNearestAirportAndTaper() {
        // Hillsboro, Oregon: KHIO is about 2 km away.
        let hillsboro = NoaaMos.nearest(to: Coordinate(latitude: 45.523, longitude: -122.989))
        XCTAssertEqual(hillsboro?.icao, "KHIO")
        XCTAssertEqual(NoaaMos.taper(distanceKm: hillsboro!.distanceKm), 1)
        // Altamonte Springs, Florida: Orlando Executive (KORL) about 13 km away gets part weight.
        let altamonte = NoaaMos.nearest(to: Coordinate(latitude: 28.661, longitude: -81.365))
        XCTAssertNotNil(altamonte)
        XCTAssertEqual(NoaaMos.taper(distanceKm: 12), 0.5, accuracy: 0.001)
        XCTAssertEqual(NoaaMos.taper(distanceKm: 16), 0)
        // Milton, Ontario: no US airport anywhere near.
        XCTAssertNil(NoaaMos.nearest(to: Coordinate(latitude: 43.52, longitude: -79.88)))
    }

    func testParseFillAndCombine() {
        let json = """
        {"schema": {}, "data": [
          {"model": "GFS", "ftime": "2026-11-29T12:00:00.000Z", "tmp": 50},
          {"model": "GFS", "ftime": "2026-11-29T15:00:00.000Z", "tmp": 59},
          {"model": "GFS", "ftime": "2026-11-29 18:00", "tmp": 32}
        ]}
        """
        let gfs = NoaaMos.parse(Data(json.utf8))
        let t12 = 1_795_953_600   // 2026-11-29 12:00 UTC
        XCTAssertEqual(gfs[t12]!, 10, accuracy: 0.001)
        XCTAssertEqual(gfs[t12 + 6 * 3600]!, 0, accuracy: 0.001)
        let filled = NoaaMos.fill(gfs, maxGapHours: 3)
        XCTAssertEqual(filled[t12 + 3600]!, 11.667, accuracy: 0.001)   // a third of the way from 10 to 15
        let lamp = [t12 + 3600: 20.0]
        let hours = NoaaMos.combine(lamp: lamp, gfs: gfs, now: Date(timeIntervalSince1970: Double(t12)))
        XCTAssertEqual(hours.first { $0.epoch == Double(t12 + 3600) }?.temp, 20)   // LAMP wins its hours
        XCTAssertEqual(hours.count, 7)
    }

    func testBlendsByLeadBand() throws {
        var f = try OpenMeteoProvider.parse(OpenMeteoProviderTests.sample, fetchedAt: Date())
        let t0 = f.hourly[0].time.timeIntervalSince1970
        f.current.time = Date(timeIntervalSince1970: t0)
        let mos = NoaaMosForecast(station: "KHIO", distanceKm: 2,
                                  hours: [.init(epoch: t0, temp: 2.0)])
        // Sample hour[0] is -2.0°C; 0.65 * (-2.0) + 0.35 * 2.0 = -0.6°C
        XCTAssertEqual(f.applyingNoaaMos(mos).hourly[0].temperature, -0.6, accuracy: 0.001)
        // Too far from the airport: nothing changes.
        let far = NoaaMosForecast(station: "KHIO", distanceKm: 20, hours: mos.hours)
        XCTAssertEqual(f.applyingNoaaMos(far).hourly[0].temperature, f.hourly[0].temperature)
    }
}

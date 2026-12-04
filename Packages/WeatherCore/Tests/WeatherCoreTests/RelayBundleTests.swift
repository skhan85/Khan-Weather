import XCTest
@testable import WeatherCore

/// `/v1/bundle` is read part by part: a part the app can't read is fetched on its own instead,
/// and never costs the other parts (Dec 2026 review).
final class RelayBundleTests: XCTestCase {
    let spot = Coordinate(latitude: 12.34, longitude: 56.78)

    func testOneUnreadablePartDoesNotLoseTheOthers() throws {
        let json = #"""
        {"weights":{"weights":{"germany":0.4,"europeAI":0.6}},
         "nowcast":{"source":"ECCC Radar 1km","slots":[{"time":"","epoch":1,"precip_mmh":0,"rain_mmh":0,"snow_cmh":0}]},
         "google_hourly":{"hours":"not a list"},
         "mosmix":null,
         "reports":{"reports":[{"id":"a","kind":"drizzle","t":1,"lat":12.3,"lon":56.7}]}}
        """#
        let parsed = try XCTUnwrap(RelayExtrasProvider.parseBundle(Data(json.utf8), near: spot))
        XCTAssertEqual(parsed.bundle.weights?["germany"], 0.4)
        XCTAssertEqual(parsed.bundle.nowcast?.source, "ECCC Radar 1km")
        XCTAssertNil(parsed.bundle.googleHourly)
        XCTAssertNil(parsed.bundle.mosmixHourly)
        XCTAssertEqual(parsed.bundle.reports?.count, 1)
        // Only the part that came back unreadable is asked for again; a null one is just absent.
        XCTAssertEqual(parsed.failed, [.google])
    }

    func testNotJSONAtAllIsNil() {
        XCTAssertNil(RelayExtrasProvider.parseBundle(Data("<html>".utf8), near: spot))
    }
}

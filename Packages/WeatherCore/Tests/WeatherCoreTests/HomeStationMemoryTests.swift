import XCTest
@testable import WeatherCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 5 Dec, 8:45 pm in Milton: the relay had 4 home stations but the card said Campbellville, because
/// a slow relay answer plus the retry pause ran past the app's wait. A slow or failed answer now
/// reuses the last home-station reading for the spot. Same cases as HomeStationMemoryTest.kt.
final class HomeStationMemoryTests: XCTestCase {
    static let milton = Coordinate(latitude: 43.5183, longitude: -79.8774)

    struct Official: ObservationProvider {
        let attribution = "test"
        func observation(near coordinate: Coordinate) async throws -> Observation? {
            Observation(stationName: "Campbellville", observedAt: Date(), temperature: 3.6, distanceKm: 9)
        }
    }

    final class Flaky: @unchecked Sendable {
        var fail = false
        func loader() -> HTTPLoader {
            { [self] request in
                if self.fail { throw URLError(.timedOut) }
                let t = Date().timeIntervalSince1970 - 600
                let json = """
                {"stations": [
                 {"lat": 43.5142, "lon": -79.8845, "temperature": 4.5, "observed": \(t)},
                 {"lat": 43.534, "lon": -79.8603, "temperature": 5.1, "observed": \(t)},
                 {"lat": 43.5189, "lon": -79.8425, "temperature": 4.6, "observed": \(t)}]}
                """
                return (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
    }

    override func setUp() { HomeStationMemory.clear() }

    func testFailedRelayReusesLastHomeReading() async throws {
        let flaky = Flaky()
        let p = HyperlocalObservationProvider(official: Official(), netatmo: NetatmoRelayProvider(loader: flaky.loader()))
        let first = try await p.observation(near: Self.milton)
        XCTAssertEqual(first?.dataProvider, "NETATMO")
        XCTAssertEqual(first?.temperature, 4.6)
        flaky.fail = true
        let second = try await p.observation(near: Self.milton)
        XCTAssertEqual(second?.dataProvider, "NETATMO", "not Campbellville")
        XCTAssertEqual(second?.temperature, 4.6)
        XCTAssertEqual(second?.skyStationName, "Campbellville", "the sky still comes from the official station")
    }

    func testNoMemoryFarAwayOrWhenStale() {
        var o = Observation(stationName: "3 Netatmo stations", observedAt: Date().addingTimeInterval(-50 * 60), temperature: 4.6, distanceKm: 1)
        o.dataProvider = "NETATMO"
        HomeStationMemory.remember(o, near: Self.milton)
        XCTAssertNil(HomeStationMemory.recent(near: Self.milton), "older than 40 min")
        o.observedAt = Date().addingTimeInterval(-600)
        HomeStationMemory.remember(o, near: Self.milton)
        XCTAssertNotNil(HomeStationMemory.recent(near: Self.milton))
        XCTAssertNil(HomeStationMemory.recent(near: Coordinate(latitude: 43.4675, longitude: -79.6877)), "Oakville is another spot")
    }
}

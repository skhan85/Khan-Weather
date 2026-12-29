import XCTest
@testable import WeatherCore

final class RainCountdownTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_765_000_000)

    func testNothingWhenDry() {
        XCTAssertNil(RainCountdown.from(nil, now: now))
    }

    func testRainStartingSoonCountsDown() throws {
        let c = try XCTUnwrap(RainCountdown.from(Nowcast(kind: .rain, change: .starting(minutes: 25)), now: now))
        XCTAssertEqual(c.phase, .starting)
        XCTAssertEqual(c.at, now.addingTimeInterval(25 * 60))
        XCTAssertEqual(c.title, "Rain starting in")
        XCTAssertEqual(c.subtitle, "±5 min (high confidence)")
        XCTAssertTrue(c.startsCountdown)
        XCTAssertEqual(c.staleAfter, now.addingTimeInterval(40 * 60))
    }

    func testRainTooFarOffShowsNothing() {
        XCTAssertNil(RainCountdown.from(Nowcast(kind: .rain, change: .starting(minutes: 90)), now: now))
        XCTAssertNotNil(RainCountdown.from(Nowcast(kind: .rain, change: .starting(minutes: RainCountdown.startWithin)), now: now))
    }

    func testDrizzleThenRain() throws {
        let c = try XCTUnwrap(RainCountdown.from(Nowcast(kind: .rain, change: .heavier(minutes: 30)), now: now))
        XCTAssertEqual(c.phase, .starting)
        XCTAssertEqual(c.subtitle, "Drizzle now · ±5 min (high confidence)")
        XCTAssertEqual(c.symbol, "cloud.drizzle.fill")
    }

    func testSnowEndingDoesNotStartOne() throws {
        let c = try XCTUnwrap(RainCountdown.from(Nowcast(kind: .snow, change: .stopping(minutes: 45)), now: now))
        XCTAssertEqual(c.phase, .ending)
        XCTAssertEqual(c.title, "Snow ending in")
        XCTAssertEqual(c.subtitle, "Snow now · ±10 min (moderate confidence)")
        XCTAssertFalse(c.startsCountdown)
    }

    func testConfidenceReflectsMotionQuality() throws {
        let high = try XCTUnwrap(RainCountdown.from(Nowcast(kind: .rain, change: .starting(minutes: 20)), motionQuality: 0.6, now: now))
        XCTAssertEqual(high.confidence, .sure)
        XCTAssertEqual(high.uncertaintyMinutes, 5)
        XCTAssertEqual(high.subtitle, "±5 min (high confidence)")

        let low = try XCTUnwrap(RainCountdown.from(Nowcast(kind: .rain, change: .starting(minutes: 55)), motionQuality: 0.1, now: now))
        XCTAssertEqual(low.confidence, .unsure)
        XCTAssertEqual(low.uncertaintyMinutes, 15)
    }

    func testRainOnAndOnHasNoTime() throws {
        let c = try XCTUnwrap(RainCountdown.from(Nowcast(kind: .mixed, change: .continuing), now: now))
        XCTAssertEqual(c.phase, .ongoing)
        XCTAssertNil(c.at)
        XCTAssertEqual(c.title, "Rain and snow for at least the next 2 hours")
        XCTAssertEqual(c.staleAfter, now.addingTimeInterval(2 * 3600))
    }

    func testRoundTripsThroughJSON() throws {
        let c = RainCountdown(kind: .rain, phase: .starting, at: now, updated: now, drizzleNow: true)
        XCTAssertEqual(try JSONDecoder().decode(RainCountdown.self, from: JSONEncoder().encode(c)), c)
    }
}

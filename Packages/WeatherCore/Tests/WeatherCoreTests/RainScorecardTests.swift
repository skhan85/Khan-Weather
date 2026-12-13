import XCTest
@testable import WeatherCore

/// Same cases as Android `RainScorecardTest`.
final class RainScorecardTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_797_164_280)   // 13 Dec 2026, 7:18 am in Milton
    let lat = 43.51, lon = -79.88

    func call(_ wet: Bool) -> RainScorecard.Call { .init(time: t0, latitude: lat, longitude: lon, wet: wet) }

    func sample(_ minutes: Double, gaugeMm: Double? = nil, gauges: Int? = nil, radarWet: Bool? = nil,
                reportWet: Bool? = nil, reportAt: Double? = nil, far: Bool = false) -> RainScorecard.Sample {
        .init(time: t0.addingTimeInterval(minutes * 60), latitude: far ? lat + 0.2 : lat, longitude: lon,
              gaugeMm: gaugeMm, gauges: gauges, radarWet: radarWet,
              reportWet: reportWet, reportTime: reportAt.map { t0.addingTimeInterval($0 * 60) })
    }

    var after: Date { t0.addingTimeInterval(3 * 3600) }

    func testNotGradedUntilTwoHoursAreOver() {
        let card = RainScorecard(calls: [call(false)], samples: [sample(60, gaugeMm: 0, gauges: 5)])
        XCTAssertNil(card.grade(call(false), now: t0.addingTimeInterval(2 * 3600)))
        XCTAssertNotNil(card.grade(call(false), now: after))
    }

    func testDryCallRightWhenGaugesStayDry() {
        let card = RainScorecard(calls: [call(false)], samples: [sample(60, gaugeMm: 0, gauges: 5), sample(120, gaugeMm: 0, gauges: 5)])
        XCTAssertEqual(card.grade(call(false), now: after)?.verdict, .right)
    }

    func testDryCallMissedRainWhenGaugesCatchRain() {
        let card = RainScorecard(calls: [call(false)], samples: [sample(90, gaugeMm: 0.6, gauges: 5)])
        XCTAssertEqual(card.grade(call(false), now: after)?.verdict, .missedRain)
    }

    func testOwnWetReportBeatsDryGauges() {
        let card = RainScorecard(calls: [call(false)], samples: [sample(30, reportWet: true, reportAt: 25), sample(90, gaugeMm: 0, gauges: 5)])
        let g = card.grade(call(false), now: after)
        XCTAssertEqual(g?.verdict, .missedRain)
        XCTAssertEqual(g?.reason, "Your report said rain")
    }

    func testWetCallFalseAlarmWhenOwnReportSaysDry() {
        let card = RainScorecard(calls: [call(true)], samples: [sample(40, reportWet: false, reportAt: 40)])
        XCTAssertEqual(card.grade(call(true), now: after)?.verdict, .falseAlarm)
    }

    func testReportFromBeforeTheCallDoesNotCount() {
        let card = RainScorecard(calls: [call(true)], samples: [sample(10, reportWet: false, reportAt: -20)])
        XCTAssertEqual(card.grade(call(true), now: after)?.verdict, .unclear)
    }

    func testOneDryGaugeIsNotEnough() {
        let card = RainScorecard(calls: [call(false)], samples: [sample(60, gaugeMm: 0, gauges: 1)])
        XCTAssertEqual(card.grade(call(false), now: after)?.verdict, .unclear)
    }

    func testGaugeReadSoonAfterTheCallDoesNotCount() {
        // Its last hour is mostly before the call.
        let card = RainScorecard(calls: [call(false)], samples: [sample(20, gaugeMm: 1.0, gauges: 5)])
        XCTAssertEqual(card.grade(call(false), now: after)?.verdict, .unclear)
    }

    func testSamplesFarAwayDoNotCount() {
        let card = RainScorecard(calls: [call(false)], samples: [sample(90, gaugeMm: 2, gauges: 5, far: true)])
        XCTAssertEqual(card.grade(call(false), now: after)?.verdict, .unclear)
    }

    func testRadarOnlyRainIsCounted() {
        let card = RainScorecard(calls: [call(false)], samples: [sample(15, radarWet: true), sample(90, gaugeMm: 0, gauges: 5)])
        let g = card.grade(call(false), now: after)
        XCTAssertEqual(g?.verdict, .right)
        XCTAssertEqual(g?.radarOnly, true)
    }

    func testSummaryCounts() {
        let dry = call(false)
        var later = call(true)
        later.time = t0.addingTimeInterval(3600)
        let card = RainScorecard(calls: [dry, later], samples: [sample(70, radarWet: true, reportWet: false, reportAt: 70)])
        let s = card.summary(now: t0.addingTimeInterval(5 * 3600))
        XCTAssertEqual(s.right, 1)
        XCTAssertEqual(s.falseAlarm, 1)
        XCTAssertEqual(s.checked, 2)
        XCTAssertEqual(s.radarOnly, 2)
    }
}

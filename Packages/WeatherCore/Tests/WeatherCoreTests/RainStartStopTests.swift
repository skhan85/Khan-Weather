import XCTest
@testable import WeatherCore

/// 6 Dec, 9:55 pm in Milton: the Now card said "Drizzle" (light rain at Burlington Pier and Pearson,
/// radar dry here), Next 2 hours "Rain stopping in about 1 hr 5 min", and a notification "Rain
/// starting in about 50 min, around 10:45 PM". ECCC's radar was clean over Milton with a band of
/// up to 13 mm/h arriving at 10:36-10:42, while it drizzled under the beam (Saad, 10:09 pm).
final class RainStartStopTests: XCTestCase {
    static let milton = Coordinate(latitude: 43.5183, longitude: -79.8774)

    func forecast(now: Date, humidity: Double = 96) -> Forecast {
        let current = CurrentConditions(time: now, temperature: 12, feelsLike: 12, feelsLikeKind: .apparent,
                                        humidity: humidity, condition: .overcast, isDay: false)
        var f = Forecast(location: Self.milton, timeZoneIdentifier: "America/Toronto", current: current,
                         hourly: [], daily: [], source: "t", fetchedAt: now)
        let start = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 900).rounded(.down) * 900)
        f.minutely = (0..<9).map { PrecipitationSlot(time: start.addingTimeInterval(Double($0) * 900), precipitation: 0) }
        var o = Observation(stationName: "3 Netatmo stations in Milton", observedAt: now, temperature: 12, distanceKm: 3)
        o.noteDrizzle(station: "Burlington Pier", km: 25, condition: .rain, observedAt: now)
        o.noteDrizzle(station: "Toronto/Pearson Intl", km: 30, condition: .rain, observedAt: now)
        f.observation = o
        return f
    }

    /// The relay's ECCC extrapolation that evening: clean for 40 minutes, then the band.
    static func band(now: Date, source: String = "ECCC Radar 1km") -> RelayNowcast {
        let rates: [Double] = [0, 0, 0, 0, 0, 0, 0, 0, 0.91, 13.25, 3.39, 0.75, 0.3]
        let slots = rates.enumerated().map { i, r -> String in
            let t = now.timeIntervalSince1970 - 360 + Double(i) * 360
            return #"{"time":"","epoch":\#(t),"precip_mmh":\#(r),"rain_mmh":\#(r),"snow_cmh":0}"#
        }
        return try! JSONDecoder().decode(RelayNowcast.self, from: Data(
            #"{"source":"\#(source)","slots":[\#(slots.joined(separator: ","))]}"#.utf8))
    }

    /// Saad: "isn't it raining outside right now?" at 10:09 pm, with the radar still clean over Milton
    /// (cloud at 400 ft: drizzle under the beam). So the card keeps Drizzle, Next 2 hours says the
    /// heavier rain is coming, and no "starting" heads-up goes out.
    func testDrizzleUnderTheBeamWithRadarBandComing() {
        let now = Date()
        let shown = forecast(now: now)
            .applyingRadarNowcast(Self.band(now: now))
            .agreeingNowWithNowcast(at: now)
        XCTAssertEqual(shown.current.condition, .drizzle)
        let n = shown.nowcast(at: now)
        guard case .heavier(let m) = n?.change else { return XCTFail("expected drizzle now, rain later: \(String(describing: n))") }
        XCTAssertTrue((25...50).contains(m), "\(m)")
        XCTAssertNil(RainHeadsUp.shouldNotify(n, lastNotified: nil, now: now))
    }

    func testDrizzleCardWithRainComingSaysSo() {
        let now = Date()
        var f = forecast(now: now)
        f.observation = nil
        f.current.condition = .drizzle
        f.minutely = f.minutely.enumerated().map { i, s in
            PrecipitationSlot(time: s.time, precipitation: i >= 4 && i < 6 ? 0.8 : 0, rain: i >= 4 && i < 6 ? 0.8 : 0)
        }
        let n = f.nowcast(at: now)
        guard case .heavier = n?.change else { return XCTFail("expected drizzle now, rain later: \(String(describing: n))") }
        XCTAssertTrue(n!.text.hasPrefix("Drizzle now, rain in about "))
        // Not a "starting" heads-up: it's already drizzling.
        XCTAssertNil(RainHeadsUp.shouldNotify(n, lastNotified: nil, now: now))
    }

    func testShownWetHoldsBackStartingHeadsUp() {
        let now = Date()
        let starting = Nowcast(kind: .rain, change: .starting(minutes: 50))
        XCTAssertNotNil(RainHeadsUp.shouldNotify(starting, lastNotified: nil, now: now))
        XCTAssertNil(RainHeadsUp.shouldNotify(starting, lastNotified: nil, now: now, shownWet: true))
    }
}

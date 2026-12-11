import XCTest
@testable import WeatherCore

/// 11 Dec 2026, 8:45 am in Milton: dry, all 5 rain gauges caught nothing, but the card said
/// "Light rain, 3°" and "Rain stopping in about 30 min" (Models "Rain now, 4 of 10 agree"). A minute
/// later the Stations chip flipped to "Rain, Burlington Pier +2", 23 km away on the lake.
final class DryGaugesModelMinorityTests: XCTestCase {
    static let milton = Coordinate(latitude: 43.513, longitude: -79.882)
    let now = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 900).rounded(.down) * 900)

    func milton(modelsWet: Int = 4, gauges: Int? = 5, wetKm: Double = 22) -> Forecast {
        let current = CurrentConditions(time: now, temperature: 3, feelsLike: 0, feelsLikeKind: .apparent,
                                        humidity: 91, condition: .overcast, isDay: true)
        var f = Forecast(location: Self.milton, timeZoneIdentifier: "America/Toronto", current: current,
                         hourly: [], daily: [], source: "t", fetchedAt: now)
        // The single model behind the 15-minute data: 0.2 mm now with a trace of snow, 0.1 mm next.
        f.minutely = (0..<8).map { i in
            let t = now.addingTimeInterval(Double(i) * 900)
            switch i {
            case 0: return PrecipitationSlot(time: t, precipitation: 0.2, rain: 0.19, snowfall: 0.01)
            case 1: return PrecipitationSlot(time: t, precipitation: 0.1, rain: 0.1)
            default: return PrecipitationSlot(time: t, precipitation: 0)
            }
        }
        let hour = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 3600).rounded(.down) * 3600)
        f.hourly = (0..<3).map { i in
            var h = HourlyForecast(time: hour.addingTimeInterval(Double(i) * 3600), temperature: 3, condition: .overcast)
            h.modelCount = 10
            h.modelsWet = modelsWet
            return h
        }
        var o = Observation(stationName: "5 Netatmo stations", observedAt: now, temperature: 3, distanceKm: 2)
        o.rainGauges = gauges
        o.rainLastHourMm = gauges == nil ? nil : 0
        o.noteDrizzle(station: "Burlington Pier", km: wetKm, condition: .rain, observedAt: now)
        o.noteDrizzle(station: "Hamilton Airport", km: 27, condition: .rain, observedAt: now)
        o.noteDrizzle(station: "Toronto Pearson", km: 33, condition: .rain, observedAt: now)
        f.observation = o
        return f
    }

    func testDryGaugesBeatAModelMinorityAndFarRainReports() {
        let f = milton()
        XCTAssertEqual(f.observation?.nearbyWetKm, 22)
        let slots = f.nowcastSlots(at: now)
        XCTAssertFalse(slots[0].isWet, "a trace of model snow doesn't stop the gauges from vetoing rain now")
        XCTAssertFalse(slots[1].isWet, "4 of 10 models isn't enough to keep the next slot's rain")
        XCTAssertNil(f.nowcast(at: now), "no \"Rain stopping in about 30 min\"")
        let shown = f.agreeingNowWithNowcast(at: now)
        XCTAssertFalse(shown.current.condition.isPrecipitation, "the card doesn't say Light rain or Drizzle")
        XCTAssertTrue(shown.rainReportsHere.isEmpty)
        let stations = f.nowcastChips(at: now).first { $0.source == .stations }
        XCTAssertEqual(stations?.value, "Dry")
        XCTAssertEqual(stations?.detail, "5 rain gauges")
    }

    func testWithoutGaugesTheModelAndReportsStillCount() {
        let f = milton(gauges: nil)
        XCTAssertEqual(f.nowcast(at: now)?.kind, .rain)
        XCTAssertEqual(f.rainReportsHere.first, "Burlington Pier")
        XCTAssertEqual(f.nowcastChips(at: now).first { $0.source == .stations }?.value, "Rain")
    }

    func testMostModelsWetKeepsRainDueSoon() {
        let f = milton(modelsWet: 7)
        let slots = f.nowcastSlots(at: now)
        XCTAssertFalse(slots[0].isWet, "dry gauges still say it isn't raining now")
        XCTAssertTrue(slots[1].isWet, "7 of 10 models: the rain due in 15 min stays")
    }

    func testRainReportedCloseByStillCounts() {
        let f = milton(wetKm: 8)
        XCTAssertEqual(f.rainReportsHere.count, 3)
        XCTAssertEqual(f.nowcastChips(at: now).first { $0.source == .stations }?.value, "Rain")
    }

    func testRadarEchoOverTheSpotKeepsTheRain() {
        var f = milton()
        f.radar = RadarNow(rainMmPerHour: 1.2, snowCmPerHour: 0, time: now)
        XCTAssertFalse(f.localGaugesSayDry)
        XCTAssertTrue(f.nowcastSlots(at: now)[0].isWet)
    }
}

import XCTest
@testable import WeatherCore

/// Exact dry time, the source chips under Next 2 hours, and the detail tiles' trend numbers.
final class NowcastSourcesTests: XCTestCase {
    let start = Date(timeIntervalSince1970: 1_762_956_000)

    func forecast(_ mm: [Double], temp: Double = 5) -> Forecast {
        let current = CurrentConditions(time: start, temperature: temp, feelsLike: temp, feelsLikeKind: .apparent,
                                        humidity: 70, condition: .overcast, isDay: true)
        let minutely = mm.enumerated().map { i, v in
            PrecipitationSlot(time: start.addingTimeInterval(Double(i) * 900), precipitation: v, rain: v)
        }
        return Forecast(location: Coordinate(latitude: 43.5, longitude: -79.9), timeZoneIdentifier: "America/Toronto",
                        current: current, hourly: [], daily: [], source: "test", fetchedAt: start, minutely: minutely)
    }

    func relay(_ echoes: [(minutes: Double, mmh: Double)]) -> RelayNowcast {
        RelayNowcast(generated: nil, source: "ECCC Radar 1km", step_minutes: 6, slots: (0..<20).map { i in
            let t = start.timeIntervalSince1970 + Double(i) * 360
            let mmh = echoes.first { abs($0.minutes * 60 - Double(i) * 360) < 1 }?.mmh ?? 0
            return RelayNowcast.Slot(time: "", epoch: t, precip_mmh: mmh, rain_mmh: mmh, snow_cmh: 0)
        })
    }

    func testDryHeadlineForTheWholeWindow() {
        let f = forecast(Array(repeating: 0, count: 8))
        XCTAssertEqual(f.dryHeadline(at: start), "Dry for at least the next 2 hours")
        XCTAssertNil(forecast([0, 0, 0.6, 0.6, 0, 0, 0, 0]).dryHeadline(at: start), "rain is due: the nowcast has the line")
    }

    func testDryHeadlineWhenDataEndsSooner() {
        // Five 15-minute slots from 10 minutes ago: dry until the data ends, 65 minutes from now.
        let f = forecast(Array(repeating: 0, count: 5))
        XCTAssertEqual(f.dryHeadline(at: start.addingTimeInterval(600)), "Dry for the next 1 hr 5 min")
    }

    /// The radar's 6-minute frames sharpen the start inside a wet 15-minute slot: the slot starts at
    /// :30 but the echo reaches the spot at :36, so "about 35 min" rather than 30.
    func testRadarFrameSharpensTheStart() {
        var f = forecast([0, 0, 0.6, 0.6, 0.6, 0, 0, 0])
        f.current.humidity = 95
        f = f.applyingRadarNowcast(relay([(36, 2), (42, 2), (48, 2)]), now: start)
        XCTAssertEqual(f.nowcastEvidence?.radarFirstEcho, start.addingTimeInterval(36 * 60))
        XCTAssertEqual(f.nowcastEvidence?.modelFirstWet, start.addingTimeInterval(30 * 60))
        // The 30-minute slot holds the 36- and 42-minute frames, so rain starts at 36.
        XCTAssertEqual(f.nowcast(at: start)?.change, .starting(minutes: 35))
    }

    /// 23 Dec, 11:14 pm in Milton: the blend's 15-minute data was dry, the Models chip said "Dry",
    /// yet two of the blend's models had light rain and it was drizzling.
    func testModelsChipShowsASplit() {
        func chip(wet: Int, of n: Int) -> NowcastChip? {
            var f = forecast(Array(repeating: 0, count: 8))
            var h = HourlyForecast(time: start, temperature: 5, condition: .overcast)
            h.modelCount = n
            h.modelsWet = wet
            f.hourly = [h]
            f.nowcastEvidence = NowcastEvidence()
            return f.nowcastChips(at: start.addingTimeInterval(600)).first { $0.source == .models }
        }
        XCTAssertEqual(chip(wet: 0, of: 6)?.value, "Dry")
        XCTAssertNil(chip(wet: 0, of: 6)?.detail)
        XCTAssertEqual(chip(wet: 2, of: 6)?.value, "Mostly dry")
        XCTAssertEqual(chip(wet: 2, of: 6)?.detail, "2 of 6 show rain")
        XCTAssertEqual(chip(wet: 2, of: 6)?.wet, false)
        XCTAssertEqual(chip(wet: 3, of: 6)?.value, "Light rain")
        XCTAssertEqual(chip(wet: 3, of: 6)?.wet, true)
        XCTAssertEqual(chip(wet: 1, of: 2)?.value, "Dry", "fewer than 3 models: no split shown")
    }

    func testChipsAgreeAndDisagree() {
        var f = forecast([0, 0, 0.6, 0.6, 0.6, 0, 0, 0])
        var obs = Observation(stationName: "Milton", observedAt: start, temperature: 5, distanceKm: 2)
        obs.rainGauges = 3
        obs.rainLastHourMm = 0
        f.observation = obs
        f = f.applyingRadarNowcast(relay([]), now: start)
        let chips = f.nowcastChips(at: start)
        XCTAssertEqual(chips.map(\.source), [.radar, .models, .stations])
        // Clean radar and dry gauges, but the models' 0.6 mm at :30 is too much for the dry veto:
        // the line says rain in 30 min, the models agree, radar and gauges don't.
        let radar = chips[0]
        XCTAssertEqual(radar.value, "Dry")
        XCTAssertEqual(radar.detail, "ECCC radar")
        XCTAssertEqual(chips[1].value, "Rain in 30 min")
        XCTAssertTrue(chips[1].wet)
        XCTAssertEqual(chips[2].value, "Dry")
        XCTAssertEqual(chips[2].detail, "3 rain gauges")
        let headlineWet = f.nowcast(at: start) != nil
        for chip in chips { XCTAssertEqual(chip.agrees, chip.wet == headlineWet) }
    }

    /// 13 Dec, 7:18 am in Milton: neither the radar check nor the relay answered, and the card said
    /// "Dry for at least the next 2 hours" with no Radar box. Now a grey "No reading" box says so.
    func testRadarNoReadingChip() {
        var f = forecast(Array(repeating: 0, count: 8)).applyingRadarNowcast(nil, now: start)
        XCTAssertFalse(f.nowcastChips(at: start).contains { $0.source == .radar }, "no box before both answers are in")
        let missing = Forecast.radarGaveNoReading(covered: true, checkDone: true, relayDone: true, check: nil, relayHasFrames: false)
        XCTAssertTrue(missing)
        f = f.markingRadarNoReading(missing)
        let chips = f.nowcastChips(at: start)
        XCTAssertEqual(chips.first?.source, .radar)
        XCTAssertEqual(chips.first?.value, "No reading")
        XCTAssertEqual(chips.first?.detail, "Radar didn't answer")
        XCTAssertEqual(chips.first?.agrees, false, "grey: it doesn't back the dry headline")
        XCTAssertEqual(f.dryHeadline(at: start), "Dry for at least the next 2 hours", "the headline itself is unchanged")
    }

    func testRadarNoReadingOnlyWhenBothRadarsGaveNothing() {
        let reading = RadarNow(rainMmPerHour: 0, snowCmPerHour: 0, time: start)
        XCTAssertFalse(Forecast.radarGaveNoReading(covered: false, checkDone: true, relayDone: true, check: nil, relayHasFrames: false), "outside radar cover")
        XCTAssertFalse(Forecast.radarGaveNoReading(covered: true, checkDone: false, relayDone: true, check: nil, relayHasFrames: false), "check still loading")
        XCTAssertFalse(Forecast.radarGaveNoReading(covered: true, checkDone: true, relayDone: false, check: nil, relayHasFrames: false), "relay still loading")
        XCTAssertFalse(Forecast.radarGaveNoReading(covered: true, checkDone: true, relayDone: true, check: reading, relayHasFrames: false), "the check read dry")
        XCTAssertFalse(Forecast.radarGaveNoReading(covered: true, checkDone: true, relayDone: true, check: nil, relayHasFrames: true), "the relay answered")
        // A relay answer still wins the box: "Dry · ECCC radar".
        let f = forecast(Array(repeating: 0, count: 8)).applyingRadarNowcast(relay([]), now: start).markingRadarNoReading(true)
        XCTAssertEqual(f.nowcastChips(at: start).first { $0.source == .radar }?.value, "Dry")
    }

    func testStationChipNamesDrizzle() {
        var f = forecast(Array(repeating: 0, count: 8))
        var obs = Observation(stationName: "Milton", observedAt: start, temperature: 5, distanceKm: 2)
        obs.nearbyDrizzleStation = "Toronto Pearson"
        obs.nearbyDrizzleKm = 30
        f.observation = obs
        let chip = f.nowcastChips(at: start).first { $0.source == .stations }
        XCTAssertEqual(chip?.value, "Drizzle")
        XCTAssertTrue(chip?.detail?.hasPrefix("Toronto Pearson") == true)
        XCTAssertEqual(chip?.wet, true)
    }

    func testReportChip() {
        var f = forecast(Array(repeating: 0, count: 8))
        let report = ConditionReport(kind: .drizzle, time: start.addingTimeInterval(-5 * 60), at: f.location)
        f = f.applyingReports([report], now: start)
        let chip = f.nowcastChips(at: start).first { $0.source == .reports }
        XCTAssertEqual(chip?.value, "Drizzle")
        XCTAssertEqual(chip?.detail, "You, 5 min ago")
        XCTAssertEqual(chip?.agrees, true, "the report made the current slot wet, so the headline is wet too")
    }

    func testOldCopiesWithoutEvidenceDecode() throws {
        let f = forecast([0, 0])
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(f)) as! [String: Any]
        json.removeValue(forKey: "nowcastEvidence")
        let back = try JSONDecoder().decode(Forecast.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(back.nowcastEvidence)
    }

    func testPressureLabel() {
        XCTAssertEqual(PressureTrend.label(change: 8.2, unit: .hPa), "Rising · +8 hPa in 3 hr")
        XCTAssertEqual(PressureTrend.label(change: -3.4, unit: .kPa), "Falling · -0.3 kPa in 3 hr")
        XCTAssertEqual(PressureTrend.label(change: 0.4, unit: .hPa), "Steady over 3 hr")
    }

    func testFeelsLikeNote() {
        let hours = (0..<13).map { i in
            HourlyForecast(time: start.addingTimeInterval(Double(i) * 3600), temperature: 5, feelsLike: 3 - Double(i) * 0.5, condition: .overcast)
        }
        let note = forecast([0]).feelsLikeNote(hours: hours, hourText: { _ in "7 am" })
        XCTAssertEqual(note, "Down to \(WeatherFormat.temperature(-3)) by 7 am.")
    }

    func testSeriesMarksNow() {
        var f = forecast([0])
        f.hourly = (0..<6).map { i in
            var h = HourlyForecast(time: start.addingTimeInterval(Double(i) * 3600), temperature: 5, condition: .overcast)
            h.pressure = 1000 + Double(i)
            return h
        }
        f.recentHours = (1...3).map { k in
            var h = HourlyForecast(time: start.addingTimeInterval(Double(-k) * 3600), temperature: 5, condition: .overcast)
            h.pressure = 1000 - Double(k)
            return h
        }
        let s = f.series({ $0.pressure }, back: 3, ahead: 3, at: start.addingTimeInterval(60))
        XCTAssertEqual(s?.values, [997, 998, 999, 1000, 1001, 1002])
        XCTAssertEqual(s?.nowIndex, 3)
    }
}

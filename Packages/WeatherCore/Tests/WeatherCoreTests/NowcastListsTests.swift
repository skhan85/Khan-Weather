import XCTest
@testable import WeatherCore

/// The lists behind the Models and Stations boxes under Next 2 hours, and what a "rain starting"
/// heads-up needs before it's sent. Mirrors NowcastListsTest.kt.
final class NowcastListsTests: XCTestCase {
    static let milton = Coordinate(latitude: 43.513, longitude: -79.882)
    let now = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 900).rounded(.down) * 900)

    /// 11 Dec, 8:45 am in Milton: dry gauges, 4 of 10 models wet, rain reported 22 to 33 km away.
    func milton(modelsWet: Int = 4, gauges: Int? = 5, wetKm: Double = 22) -> Forecast {
        let current = CurrentConditions(time: now, temperature: 3, feelsLike: 0, feelsLikeKind: .apparent,
                                        humidity: 91, condition: .overcast, isDay: true)
        var f = Forecast(location: Self.milton, timeZoneIdentifier: "America/Toronto", current: current,
                         hourly: [], daily: [], source: "t", fetchedAt: now)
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
        f.hourly[0].modelPrecipitation = ["gem_seamless": 0.5, "gfs_seamless": 0.1, "ecmwf_ifs025": 0]
        f.hourly[1].modelPrecipitation = ["gem_seamless": 0.3, "gfs_seamless": 0.3, "ecmwf_ifs025": 0]
        var o = Observation(stationName: "5 Netatmo stations", observedAt: now, temperature: 3, distanceKm: 2)
        o.rainGauges = gauges
        o.rainLastHourMm = gauges == nil ? nil : 0
        o.noteDrizzle(station: "Burlington Pier", km: wetKm, condition: .rain, observedAt: now)
        o.noteDrizzle(station: "Hamilton Airport", km: 27, condition: .rain, observedAt: now)
        o.noteDrizzle(station: "Toronto Pearson", km: 33, condition: .rain, observedAt: now)
        f.observation = o
        return f
    }

    func testModelListShowsEachModelAndMarksTheOnesThatDiffer() throws {
        let f = milton()
        XCTAssertNil(f.nowcast(at: now), "the line above says dry")
        let list = try XCTUnwrap(f.nowcastModelList(at: now, time: { _ in "T" }))
        XCTAssertEqual(list.summary, "2 of the 3 models below have rain or snow in the next 2 hours.")
        XCTAssertEqual(list.rows.map(\.id), ["gem_seamless", "gfs_seamless", "ecmwf_ifs025"], "wet first, wettest first")
        let gem = list.rows[0]
        XCTAssertEqual(gem.title, WeatherModel.canada.name)
        XCTAssertEqual(gem.value, "Rain now")
        XCTAssertTrue(gem.detail?.hasSuffix("over the 2 hours") == true)
        XCTAssertFalse(gem.agrees)
        XCTAssertEqual(gem.note, Forecast.differsNote)
        XCTAssertEqual(list.rows[1].value, "Rain from T", "0.1 mm in the first hour isn't wet")
        let ecmwf = list.rows[2]
        XCTAssertEqual(ecmwf.value, "Dry")
        XCTAssertTrue(ecmwf.detail?.hasPrefix("Global, 25 km grid. Trusted ") == true)
        XCTAssertTrue(ecmwf.agrees)
        XCTAssertNil(ecmwf.note)
        XCTAssertTrue(gem.detail?.hasPrefix("Local, 2.5 km grid") == true)
    }

    /// 11 Dec, 5:50 pm in Milton: all dry. Each model says how local it is and how much the app
    /// trusts it, the most trusted for rain come first, and the 15-minute forecast says it isn't
    /// one of the 10 counted above it.
    func testDryModelListShowsLocalAndTrustAndCountsTheMinutelyApart() throws {
        var f = milton()
        let dry = Dictionary(uniqueKeysWithValues: BlendRegion.at(Self.milton).models.map { ($0.rawValue, 0.0) })
        for i in f.hourly.indices { f.hourly[i].modelPrecipitation = dry }
        f.minutely = (0..<8).map { PrecipitationSlot(time: now.addingTimeInterval(Double($0) * 900), precipitation: 0) }
        f.nowcastEvidence = NowcastEvidence()
        let list = try XCTUnwrap(f.nowcastModelList(at: now, time: { _ in "T" }))
        XCTAssertEqual(list.summary, "None of the 10 models below have rain or snow in the next 2 hours.")
        XCTAssertEqual(list.rows.count, 11)
        XCTAssertEqual(list.rows[0].id, "minutely")
        XCTAssertEqual(list.rows[0].detail, "NOAA's high-res RRFS. What the Models box shows. Not one of the 10 below.")
        XCTAssertEqual(Set(list.rows[1...3].map(\.id)), ["gem_hrdps_continental", "ncep_nbm_conus", "ecmwf_ifs"],
                       "the three trusted most for rain come first")
        XCTAssertEqual(list.rows.last?.id, "ecmwf_aifs025_single", "trusted least for rain")
        let hrdps = try XCTUnwrap(list.rows.first { $0.id == "gem_hrdps_continental" })
        XCTAssertTrue(hrdps.detail?.hasPrefix("Local, 2.5 km grid. Trusted 14% for rain, ") == true, hrdps.detail ?? "")
        let locals: Set = ["gem_hrdps_continental", "ncep_nbm_conus", "gfs_hrrr", "gem_seamless", "gfs_seamless"]
        for row in list.rows.dropFirst() {
            XCTAssertEqual(row.detail?.hasPrefix("Local") == true, locals.contains(row.id), row.id)
            XCTAssertTrue(row.detail?.contains("for temperature") == true, row.id)
        }
        let shares = Forecast.modelTrust(Array(dry.keys), region: BlendRegion.at(Self.milton), coordinate: Self.milton)
        XCTAssertEqual(shares.values.map { $0.rain }.reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertEqual(shares.values.compactMap { $0.temperature }.reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertTrue(list.footnote?.hasPrefix("These are all the models the app blends here, wet ones first") == true)
    }

    func testTrustText() {
        XCTAssertEqual(Forecast.trustText((0.1429, 0.126)), "Trusted 14% for rain, 13% for temperature")
        XCTAssertEqual(Forecast.trustText((0.03, 0)), "Trusted 3% for rain, not for temperature")
        XCTAssertEqual(Forecast.trustText((0.004, nil)), "Trusted under 1% for rain")
    }

    func testStationListMarksFarRainNotCountedWhileGaugesAreDry() throws {
        let f = milton()
        let list = try XCTUnwrap(f.nowcastStationList(at: now, time: { _ in "T" }))
        XCTAssertEqual(list.summary, "All 5 rain gauges near you were dry in the last hour.")
        XCTAssertEqual(list.rows.first?.value, "Dry last hour")
        XCTAssertTrue(list.rows.first?.agrees == true)
        let reports = list.rows.filter { $0.id.hasPrefix("report-") }
        XCTAssertEqual(reports.map(\.title), ["Burlington Pier", "Hamilton Airport", "Toronto Pearson"])
        for r in reports {
            XCTAssertFalse(r.counted)
            XCTAssertFalse(r.agrees)
            XCTAssertTrue(r.note?.hasPrefix("Not counted: over") == true)
            XCTAssertTrue(r.note?.hasSuffix("and the gauges here are dry") == true)
        }
    }

    /// 25 Dec, 10:50 am in Milton: flurrying at -2°, and all 5 gauges read "Dry", marked as differing.
    func testDryGaugesDontCountBelowFreezing() throws {
        var f = milton()
        f.current.temperature = -2
        let list = try XCTUnwrap(f.nowcastStationList(at: now, time: { _ in "T" }))
        XCTAssertEqual(list.summary, "The 5 rain gauges near you can't catch snow, so they don't count below freezing.")
        let gauges = list.rows.filter { $0.id.hasPrefix("gauge-") }
        XCTAssertFalse(gauges.isEmpty)
        for g in gauges {
            XCTAssertFalse(g.counted)
            XCTAssertEqual(g.note, Forecast.gaugeSnowNote)
        }
        XCTAssertNotEqual(f.nowcastChips(at: now).first { $0.source == .stations }?.detail, "5 rain gauges")
    }

    func testRainReportedCloseByCounts() throws {
        let f = milton(wetKm: 8)
        let list = try XCTUnwrap(f.nowcastStationList(at: now, time: { _ in "T" }))
        let reports = list.rows.filter { $0.id.hasPrefix("report-") }
        XCTAssertEqual(reports.count, 3)
        XCTAssertTrue(reports.allSatisfy(\.counted))
    }

    func testEachHomeGaugeGetsItsOwnRow() throws {
        var f = milton()
        f.observation?.rainGaugeReadings = [
            GaugeReading(name: "Home station in Milton", distanceKm: 3.1, mm: 0.4, observedAt: now),
            GaugeReading(name: "Home station in Milton", distanceKm: 1.2, mm: 0, observedAt: now),
        ]
        let list = try XCTUnwrap(f.nowcastStationList(at: now, time: { _ in "T" }))
        XCTAssertEqual(list.summary, "1 of 2 rain gauges near you caught rain in the last hour.")
        let gauges = list.rows.filter { $0.id.hasPrefix("gauge-") }
        XCTAssertEqual(gauges.map(\.value).first, "Dry last hour", "nearest first")
        XCTAssertTrue(gauges[1].value.hasSuffix("last hour"))
        XCTAssertTrue(gauges[1].wet)
    }

    func testNetatmoGaugesKeepEachReading() throws {
        let json = """
        {"stations":[
          {"lat":43.5142,"lon":-79.8845,"city":"Milton","observed":\(Int(now.timeIntervalSince1970) - 120),"rain_60min":0.3,"temp_vetoed":true},
          {"lat":43.52,"lon":-79.84,"observed":\(Int(now.timeIntervalSince1970) - 240),"rain_60min":0.0,"temp_vetoed":true}
        ]}
        """
        let g = try XCTUnwrap(NetatmoRelayProvider.parseGauges(Data(json.utf8), near: Self.milton, now: now,
                                                               radiusKm: 8, maxAge: 3600))
        XCTAssertEqual(g.count, 2)
        XCTAssertEqual(g.maxMm, 0.3)
        XCTAssertEqual(g.readings.map(\.name), ["Home station in Milton", "Home station"])
        XCTAssertLessThan(g.readings[0].distanceKm, g.readings[1].distanceKm)
    }

    // MARK: Rain-starting heads-ups

    func rainSoon(modelsWet: Int, radarSource: String?, echoIn minutes: Double? = 30) -> Forecast {
        var f = milton(modelsWet: modelsWet)
        if let radarSource {
            f.nowcastEvidence = NowcastEvidence(radarSource: radarSource,
                                                radarFirstEcho: minutes.map { now.addingTimeInterval($0 * 60) })
        }
        return f
    }

    let starting = Nowcast(kind: .rain, change: .starting(minutes: 30))

    func testRadarMotionAgainstMostModelsIsNotEnough() {
        XCTAssertNil(rainSoon(modelsWet: 2, radarSource: "RainViewer").rainStartBacking(starting, now: now))
    }

    func testNationalRadarIsEnoughByItself() {
        let b = rainSoon(modelsWet: 2, radarSource: "ECCC Radar 1km").rainStartBacking(starting, now: now)
        XCTAssertEqual(b?.text, "Radar shows it coming.")
    }

    func testModelsAndRadarTogether() {
        let b = rainSoon(modelsWet: 7, radarSource: "RainViewer").rainStartBacking(starting, now: now)
        XCTAssertEqual(b?.text, "7 of 10 models agree, and radar shows it coming.")
    }

    func testWithoutRadarMostModelsAreEnough() {
        XCTAssertEqual(rainSoon(modelsWet: 7, radarSource: nil).rainStartBacking(starting, now: now)?.text,
                       "7 of 10 models agree.")
        XCTAssertNil(rainSoon(modelsWet: 3, radarSource: nil).rainStartBacking(starting, now: now))
    }

    func testRadarWithNoEchoNearTheStartIsNotEnough() {
        XCTAssertNil(rainSoon(modelsWet: 7, radarSource: "RainViewer", echoIn: nil).rainStartBacking(starting, now: now))
    }

    func testHeadsUpBodyNamesWhy() {
        let body = RainHeadsUp.body(starting, at: now, timeZone: TimeZone(identifier: "America/Toronto")!,
                                    why: "7 of 10 models agree.")
        XCTAssertTrue(body.hasPrefix("Rain starting in about 30 min, around "))
        XCTAssertTrue(body.hasSuffix(". 7 of 10 models agree."))
    }

    func testPlannedHeadsUpForRainLaterInNextTwoHours() throws {
        XCTAssertNil(RainHeadsUp.plannedSoon(starting, now: now), "within the hour it's sent right away")
        let later = Nowcast(kind: .rain, change: .starting(minutes: 90))
        let plan = try XCTUnwrap(RainHeadsUp.plannedSoon(later, now: now))
        XCTAssertEqual(plan.start, now.addingTimeInterval(90 * 60))
        XCTAssertEqual(plan.fireAt, now.addingTimeInterval(70 * 60))
    }

    func testHourlyHeadsUpsStartWhereNextTwoHoursEnds() {
        XCTAssertEqual(milton().nowcastReach(at: now), 2 * 3600)
        var f = milton()
        f.minutely = []
        XCTAssertEqual(f.nowcastReach(at: now), 0)
    }
}

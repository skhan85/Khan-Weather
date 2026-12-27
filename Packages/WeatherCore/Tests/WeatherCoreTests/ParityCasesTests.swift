import XCTest
@testable import WeatherCore

/// Runs the cases in Packages/WeatherCore/parity-cases.json, which the Android tests
/// (ParityCasesTest.kt) run too, so both apps keep giving the same answers.
final class ParityCasesTests: XCTestCase {
    private struct Cases: Decodable {
        struct Wmo: Decodable { let code: Int?; let condition: String }
        struct Text: Decodable { let text: String; let condition: String? }
        struct Feels: Decodable {
            let temperature: Double; let windKmh: Double?; let dewPoint: Double?
            let value: Double?; let kind: String?
        }
        struct Dew: Decodable { let temperature: Double; let humidity: Double; let dewPoint: Double }
        let wmoCode: [Wmo]
        let environmentCanadaText: [Text]
        let feelsLike: [Feels]
        let dewPoint: [Dew]
        struct Scale: Decodable { let kind: String; let value: Double; let band: String }
        let detailScale: [Scale]
        struct Month: Decodable { let trends: [Int]; let summary: String? }
        let monthSummary: [Month]
        struct Wellbeing: Decodable { let aqhi: Double?; let usAQI: Double?; let uvPeak: Double?; let headline: String? }
        let outdoorWellbeing: [Wellbeing]
        struct CheckLine: Decodable {
            let miss: String?; let verdict: String; let backing: [String]; let against: [String]
            let counts: Bool; let reportWet: Bool; let line: String
        }
        let reportCheckLine: [CheckLine]
        struct Winter: Decodable {
            let kind: String; let drizzleOnly: Bool?; let chance: Double?; let cm: Double?; let unit: String?
            let start: String; let end: String; let coldest: String?; let startsNow: Bool?
            let title: String; let body: String
        }
        let winterHeadsUp: [Winter]
        struct ActivityCase: Decodable {
            let kind: String; let temperature: Double; let windGusts: Double; let pop: Double
            let condition: String; let score: Int; let rating: String; let reason: String?
        }
        let activityScore: [ActivityCase]
        struct AttributionCase: Decodable {
            let stationName: String?; let distanceKm: Double?; let dataProvider: String?
            let appHigh: Double?; let modelHighs: [Double]; let unit: String
            let appPrecipMm: Double?; let modelPrecipsMm: [Double]?; let precipUnit: String?
            let elevationAdjustmentC: Double?; let elevationMeters: Double?
            let bullets: [String]
        }
        let forecastAttribution: [AttributionCase]
        struct BriefingDiffCase: Decodable {
            let yesterdayHigh: Double; let todayHigh: Double; let todayLow: Double
            let pop: Double; let expectedPrefix: String
        }
        let morningBriefingDiff: [BriefingDiffCase]
        struct CommuteCompareCase: Decodable {
            let primaryName: String; let primaryTemp: Double; let primaryPop: Double
            let compareName: String; let compareTemp: Double; let comparePop: Double
            let unit: String?; let expectedHeadline: String
        }
        let commuteCompare: [CommuteCompareCase]
        struct ThresholdCase: Decodable {
            let gust: Double; let minGust: Double
            let dewPoint: Double; let minDewPoint: Double
            let aqhi: Double; let minAqhi: Double
            let expectedKinds: [String]
        }
        let thresholdAlerts: [ThresholdCase]
        struct Spread: Decodable { let values: [Double]; let down: Double?; let up: Double? }
        let likelySpread: [Spread]
        struct Snow: Decodable {
            let snowCm: Double; let precipitationMm: Double; let totals: [Double]
            let lo: Double?; let hi: Double?; let metric: String; let inches: String
        }
        let likelySnow: [Snow]
        struct HowWeDid: Decodable {
            let day: String; let today: String; let unit: String; let line: String
            let saidHigh: Double; let saidLow: Double; let wasHigh: Double; let wasLow: Double
        }
        let howWeDid: [HowWeDid]
    }

    private func load() throws -> Cases {
        // Tests/WeatherCoreTests/ParityCasesTests.swift -> Packages/WeatherCore/parity-cases.json
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("parity-cases.json")
        return try JSONDecoder().decode(Cases.self, from: Data(contentsOf: url))
    }

    func testWmoCodes() throws {
        let cases = try load().wmoCode
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            XCTAssertEqual(WeatherCondition(wmoCode: c.code).rawValue, c.condition, "WMO code \(String(describing: c.code))")
        }
    }

    func testEnvironmentCanadaText() throws {
        for c in try load().environmentCanadaText {
            XCTAssertEqual(EnvironmentCanadaProvider.condition(fromText: c.text)?.rawValue, c.condition, "\"\(c.text)\"")
        }
    }

    func testFeelsLike() throws {
        for c in try load().feelsLike {
            let label = "t=\(c.temperature) wind=\(String(describing: c.windKmh)) dew=\(String(describing: c.dewPoint))"
            let result = FeelsLike.value(temperature: c.temperature, windKmh: c.windKmh, dewPoint: c.dewPoint)
            guard let expected = c.value else {
                XCTAssertNil(result, label)
                continue
            }
            guard let result else { return XCTFail("no value for \(label)") }
            XCTAssertEqual(result.value, expected, accuracy: 0.001, label)
            XCTAssertEqual(result.kind.rawValue, c.kind, label)
        }
    }

    func testDewPoint() throws {
        for c in try load().dewPoint {
            let d = try XCTUnwrap(FeelsLike.dewPoint(temperature: c.temperature, humidity: c.humidity))
            XCTAssertEqual(d, c.dewPoint, accuracy: 0.001, "t=\(c.temperature) rh=\(c.humidity)")
        }
    }

    func testDetailScale() throws {
        let cases = try load().detailScale
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let kind = try XCTUnwrap(DetailKind(rawValue: c.kind), c.kind)
            let i = try XCTUnwrap(DetailScale.index(kind, value: c.value), "\(c.kind) \(c.value)")
            XCTAssertEqual(DetailScale.bands(kind)[i].label, c.band, "\(c.kind) \(c.value)")
        }
    }

    func testMonthSummary() throws {
        let cases = try load().monthSummary
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            XCTAssertEqual(MonthCalendar.summary(trends: c.trends), c.summary, "\(c.trends)")
        }
    }

    func testOutdoorWellbeing() throws {
        let cases = try load().outdoorWellbeing
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            XCTAssertEqual(OutdoorWellbeing.headline(aqhi: c.aqhi, usAQI: c.usAQI, uvPeak: c.uvPeak), c.headline,
                           "aqhi \(String(describing: c.aqhi)) aqi \(String(describing: c.usAQI)) uv \(String(describing: c.uvPeak))")
        }
    }

    func testReportCheckLine() throws {
        let cases = try load().reportCheckLine
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let check = ReportCheck(miss: c.miss, verdict: try XCTUnwrap(ReportCheck.Verdict(rawValue: c.verdict)),
                                    backing: c.backing, against: c.against, counts: c.counts)
            XCTAssertEqual(check.line(reportWet: c.reportWet), c.line, "\(c.verdict) \(c.backing) \(c.against)")
        }
    }

    func testWinterHeadsUpWording() throws {
        let cases = try load().winterHeadsUp
        XCTAssertFalse(cases.isEmpty)
        let t0 = Date(timeIntervalSince1970: 1_795_000_000)
        for c in cases {
            if c.kind == "refreeze" {
                // start = when the rain ends, end = when it freezes, startsNow = the rain is over.
                XCTAssertEqual(WinterHeadsUp.refreezeTitle, c.title)
                XCTAssertEqual(WinterHeadsUp.refreezeBody(wetUntil: c.start, freezeAt: c.end, coldest: c.coldest ?? "",
                                                          rainOver: c.startsNow ?? false), c.body)
            } else if c.kind == "ice" {
                let ice = WinterHeadsUp.Ice(start: t0, end: t0, drizzleOnly: c.drizzleOnly ?? false, coldest: 0,
                                            chance: c.chance ?? 0, fireAt: nil)
                XCTAssertEqual(WinterHeadsUp.iceTitle(ice), c.title)
                XCTAssertEqual(WinterHeadsUp.iceBody(start: c.start, end: c.end, coldest: c.coldest ?? "",
                                                     startsNow: c.startsNow ?? false), c.body)
            } else {
                let snow = WinterHeadsUp.SnowTonight(centimetres: c.cm ?? 0, start: t0, end: t0, dayKey: "", fireAt: nil)
                let unit = try XCTUnwrap(PrecipitationUnit(rawValue: c.unit ?? ""))
                XCTAssertEqual(WinterHeadsUp.snowTitle(snow, unit: unit), c.title)
                XCTAssertEqual(WinterHeadsUp.snowBody(start: c.start, end: c.end), c.body)
            }
        }
    }

    func testActivityScore() throws {
        let cases = try load().activityScore
        XCTAssertFalse(cases.isEmpty)
        let t0 = Date(timeIntervalSince1970: 1_795_000_000)
        for c in cases {
            let kind = try XCTUnwrap(ActivityKind(rawValue: c.kind))
            let cond = try XCTUnwrap(WeatherCondition(rawValue: c.condition))
            var hour = HourlyForecast(time: t0, temperature: c.temperature,
                                      precipitationProbability: c.pop, condition: cond)
            hour.windGusts = c.windGusts
            let res = ActivityWindows.scoreHour(hour, kind: kind)
            XCTAssertEqual(res.score, c.score, "\(c.kind) \(c.condition)")
            XCTAssertEqual(ActivityWindows.rating(for: res.score).rawValue, c.rating)
            XCTAssertEqual(res.reason, c.reason)
        }
    }

    func testForecastAttribution() throws {
        let cases = try load().forecastAttribution
        XCTAssertFalse(cases.isEmpty)
        let t0 = Date(timeIntervalSince1970: 1_795_000_000)
        for c in cases {
            var obs: Observation? = nil
            if let name = c.stationName {
                var o = Observation(stationName: name, observedAt: t0, temperature: 18,
                                    distanceKm: c.distanceKm)
                o.dataProvider = c.dataProvider
                obs = o
            }
            let unit: TemperatureUnit = c.unit == "fahrenheit" ? .fahrenheit : .celsius
            let precipUnit: PrecipitationUnit = c.precipUnit == "inches" ? .inches : .metric
            let actual = ForecastAttribution.bullets(
                learned: nil, observation: obs, appHigh: c.appHigh,
                modelHighs: c.modelHighs, temperatureUnit: unit,
                appPrecipMm: c.appPrecipMm,
                modelPrecipsMm: c.modelPrecipsMm ?? [],
                precipitationUnit: precipUnit,
                elevationAdjustmentC: c.elevationAdjustmentC,
                elevationMeters: c.elevationMeters
            )
            XCTAssertEqual(actual, c.bullets)
        }
    }

    func testMorningBriefingDiff() throws {
        let cases = try load().morningBriefingDiff
        XCTAssertFalse(cases.isEmpty)
        let tz = TimeZone(identifier: "America/Toronto")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let now = cal.date(from: DateComponents(year: 2026, month: 5, day: 10, hour: 6, minute: 0))!
        let yesterday = cal.date(byAdding: .day, value: -1, to: now)!
        for c in cases {
            var d0 = DailyForecast(date: yesterday, high: c.yesterdayHigh, low: 8, condition: .clear)
            d0.precipitationProbability = 10
            var d1 = DailyForecast(date: now, high: c.todayHigh, low: c.todayLow, condition: .clear)
            d1.precipitationProbability = c.pop
            let cur = CurrentConditions(time: now, temperature: 12, feelsLike: 12, feelsLikeKind: .apparent, condition: .clear, isDay: true)
            let fc = Forecast(location: Coordinate(latitude: 43.65, longitude: -79.38),
                              timeZoneIdentifier: tz.identifier, current: cur, hourly: [], daily: [d0, d1],
                              source: "test", fetchedAt: now)
            let msg = try XCTUnwrap(MorningBriefing.next(fc, now: now))
            XCTAssertTrue(msg.body.hasPrefix(c.expectedPrefix), "Got: \(msg.body)")
        }
    }

    func testCommuteCompare() throws {
        let cases = try load().commuteCompare
        XCTAssertFalse(cases.isEmpty)
        let now = Date(timeIntervalSince1970: 1_778_407_200)
        let coord = Coordinate(latitude: 43.65, longitude: -79.38)
        for c in cases {
            let pCur = CurrentConditions(time: now, temperature: c.primaryTemp, feelsLike: c.primaryTemp,
                                         feelsLikeKind: .apparent, condition: .clear, isDay: true)
            let cCur = CurrentConditions(time: now, temperature: c.compareTemp, feelsLike: c.compareTemp,
                                         feelsLikeKind: .apparent, condition: .overcast, isDay: true)
            let pHr = HourlyForecast(time: now.addingTimeInterval(3600), temperature: c.primaryTemp,
                                     feelsLike: c.primaryTemp, precipitationProbability: c.primaryPop,
                                     condition: .clear, isDay: true)
            let cHr = HourlyForecast(time: now.addingTimeInterval(3600), temperature: c.compareTemp,
                                     feelsLike: c.compareTemp, precipitationProbability: c.comparePop,
                                     condition: .overcast, isDay: true)
            let pFc = Forecast(location: coord, timeZoneIdentifier: "America/Toronto", current: pCur,
                               hourly: [pHr], daily: [], source: "test", fetchedAt: now)
            let cFc = Forecast(location: coord, timeZoneIdentifier: "America/Toronto", current: cCur,
                               hourly: [cHr], daily: [], source: "test", fetchedAt: now)
            let unit: TemperatureUnit = c.unit == "fahrenheit" ? .fahrenheit : .celsius
            let summary = CommuteCompare.summarize(primaryName: c.primaryName, primary: pFc,
                                                   compareName: c.compareName, compare: cFc, now: now,
                                                   temperatureUnit: unit)
            XCTAssertEqual(summary.headline, c.expectedHeadline)
        }
    }

    func testThresholdAlerts() throws {
        let cases = try load().thresholdAlerts
        XCTAssertFalse(cases.isEmpty)
        let now = Date(timeIntervalSince1970: 1_778_407_200)
        let coord = Coordinate(latitude: 43.65, longitude: -79.38)
        for c in cases {
            let cur = CurrentConditions(time: now, temperature: 22, feelsLike: 24,
                                        feelsLikeKind: .apparent, condition: .clear, isDay: true)
            var hr = HourlyForecast(time: now.addingTimeInterval(3600), temperature: 22, feelsLike: 24,
                                    condition: .clear, isDay: true)
            hr.dewPoint = c.dewPoint
            hr.windGusts = c.gust
            let fc = Forecast(location: coord, timeZoneIdentifier: "America/Toronto", current: cur,
                              hourly: [hr], daily: [], source: "test", fetchedAt: now)
            let aq = AirQuality(time: now, aqhi: c.aqhi)
            let rules = ThresholdAlerts.Rules(gustKmh: c.minGust, dewPointC: c.minDewPoint, aqhi: c.minAqhi)
            let hits = ThresholdAlerts.evaluate(forecast: fc, airQuality: aq, rules: rules, now: now, hourText: { _ in "7 am" })
            XCTAssertEqual(hits.map(\.kind), c.expectedKinds)
        }
    }

    func testLikelySpread() throws {
        let cases = try load().likelySpread
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let s = ModelBlend.likelySpread(c.values)
            XCTAssertEqual(s?.down ?? -1, c.down ?? -1, accuracy: 0.001, "\(c.values)")
            XCTAssertEqual(s?.up ?? -1, c.up ?? -1, accuracy: 0.001, "\(c.values)")
        }
    }

    func testLikelySnow() throws {
        let cases = try load().likelySnow
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let r = ModelBlend.likelySnow(snowCm: c.snowCm, precipitationMm: c.precipitationMm, modelTotalsMm: c.totals)
            XCTAssertEqual(r?.lo ?? -1, c.lo ?? -1, accuracy: 0.001, "\(c.totals)")
            XCTAssertEqual(r?.hi ?? -1, c.hi ?? -1, accuracy: 0.001, "\(c.totals)")
            XCTAssertEqual(WeatherFormat.precipitationTotals(rainMm: nil, snowCm: c.snowCm, snowRange: r, unit: .metric), c.metric)
            XCTAssertEqual(WeatherFormat.precipitationTotals(rainMm: nil, snowCm: c.snowCm, snowRange: r, unit: .inches), c.inches)
        }
    }

    func testHowWeDid() throws {
        let cases = try load().howWeDid
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let check = AccuracyLog.AppCheck(day: c.day, saidHigh: c.saidHigh, saidLow: c.saidLow,
                                             wasHigh: c.wasHigh, wasLow: c.wasLow, station: "X")
            XCTAssertEqual(AccuracyLog.checkLine(check, today: c.today, unit: TemperatureUnit(rawValue: c.unit)!), c.line)
        }
    }
}

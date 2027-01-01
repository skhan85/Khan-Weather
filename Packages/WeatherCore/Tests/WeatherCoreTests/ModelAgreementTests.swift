import XCTest
@testable import WeatherCore

final class ModelAgreementTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_794_000_000)

    func hour(_ offset: Int, temp: Double, count: Int?, wet: Int = 0, freezing: Int = 0) -> HourlyForecast {
        var h = HourlyForecast(time: now.addingTimeInterval(Double(offset) * 3600), temperature: temp, condition: .overcast)
        h.modelCount = count
        h.modelsWet = count == nil ? nil : wet
        h.modelsFreezing = count == nil ? nil : freezing
        return h
    }

    func forecast(_ hours: [HourlyForecast], currentTemp: Double = 4) -> Forecast {
        Forecast(location: .fallback, timeZoneIdentifier: "America/Toronto",
                 current: CurrentConditions(time: now, temperature: currentTemp, feelsLike: currentTemp,
                                            feelsLikeKind: .apparent, condition: .overcast, isDay: false),
                 hourly: hours, daily: [], source: "t", fetchedAt: now)
    }

    func testWidgetNoteOnlyWhenModelsReallyDisagree() {
        var day = DailyForecast(date: now, high: 8, low: 2, condition: .overcast)
        day.modelSpread = 3.0
        XCTAssertNil(ModelAgreement.widgetNote(for: day), "ordinary winter spread says nothing")
        day.modelSpread = 5.0
        XCTAssertEqual(ModelAgreement.widgetNote(for: day), "Models disagree today")
        day.modelSpread = 3.0
        XCTAssertEqual(ModelAgreement.widgetNote(for: day, hours: [hour(1, temp: 5, count: 8, wet: 4)]),
                       "Models disagree today", "wide spread and split on rain")
    }

    func testWetNeedsHalfTheModels() {
        XCTAssertTrue(ModelAgreement.wetAgrees([hour(1, temp: 5, count: 7, wet: 4)], now: now))
        XCTAssertFalse(ModelAgreement.wetAgrees([hour(1, temp: 5, count: 7, wet: 2)], now: now))
        XCTAssertTrue(ModelAgreement.wetAgrees([hour(1, temp: 5, count: nil)], now: now), "no counts: don't block")
    }

    func testFrostWhenMostModelsFreeze() throws {
        let f = forecast([hour(3, temp: 2, count: 7, freezing: 2), hour(8, temp: 0, count: 7, freezing: 6)])
        let frost = try XCTUnwrap(ModelAgreement.frost(f, now: now))
        XCTAssertEqual(frost.agreeing, 6)
        XCTAssertEqual(frost.time, now.addingTimeInterval(8 * 3600))
        XCTAssertNil(ModelAgreement.frost(forecast([hour(8, temp: 1, count: 7, freezing: 3)]), now: now))
        XCTAssertNil(ModelAgreement.frost(forecast([hour(8, temp: 0, count: 7, freezing: 7)], currentTemp: -1), now: now),
                     "already freezing")
    }

    func wetHour(_ offset: Int, mm: Double, count: Int?, wet: Int = 0, snow: Double = 0) -> HourlyForecast {
        var h = hour(offset, temp: 3, count: count, wet: wet)
        h.precipitation = mm
        h.rain = snow > 0 ? 0 : mm
        h.snowfall = snow
        return h
    }

    func testUpcomingWetHourNeedsAgreement() throws {
        let hours = [wetHour(0, mm: 0, count: 7), wetHour(2, mm: 1, count: 7, wet: 2), wetHour(4, mm: 1.2, count: 7, wet: 5)]
        let found = try XCTUnwrap(RainHeadsUp.upcomingWetHour(hours, now: now))
        XCTAssertEqual(found.time, now.addingTimeInterval(4 * 3600))
        XCTAssertFalse(found.snow)
    }

    func testUpcomingWetHourSkipsWhenAlreadyWetOrTooFar() {
        XCTAssertNil(RainHeadsUp.upcomingWetHour([wetHour(0, mm: 2, count: 7, wet: 6), wetHour(2, mm: 2, count: 7, wet: 6)], now: now.addingTimeInterval(600)))
        XCTAssertNil(RainHeadsUp.upcomingWetHour([wetHour(8, mm: 2, count: 7, wet: 6)], now: now))
    }

    func testUpcomingSnow() throws {
        let found = try XCTUnwrap(RainHeadsUp.upcomingWetHour([wetHour(3, mm: 0.5, count: 7, wet: 6, snow: 0.8)], now: now))
        XCTAssertTrue(found.snow)
    }

    func testConfidenceDetailExplainsTempAndPrecipAgreement() throws {
        var h = hour(1, temp: 5, count: 8, wet: 4)
        h.modelLow = 4.0
        h.modelHigh = 5.5
        let detail = try XCTUnwrap(ModelAgreement.confidence(for: h, unit: .celsius))
        XCTAssertEqual(detail.temperatureLevel, .sure)
        XCTAssertEqual(detail.precipitationLevel, .unsure)
        XCTAssertEqual(detail.level, .unsure)
        XCTAssertTrue(detail.explanation.contains("1.5°C"))
        XCTAssertTrue(detail.explanation.contains("4 of 8 wet"))

        var day = DailyForecast(date: now, high: 8, low: 2, condition: .rain)
        day.modelSpread = 1.8
        var agreeHour = hour(2, temp: 6, count: 8, wet: 7)
        agreeHour.modelLow = 5.0
        agreeHour.modelHigh = 6.8
        let dayDetail = try XCTUnwrap(ModelAgreement.confidence(for: day, hours: [agreeHour], unit: .celsius))
        XCTAssertEqual(dayDetail.level, .sure)
        XCTAssertTrue(dayDetail.explanation.contains("7 of 8 models call it wet"))
    }

    func testAnomalyDetectionDownweightsOutlierAndKeepsCoreConfidence() throws {
        let temps: [WeatherModel: Double] = [
            .europeAI: 10.0,
            .europe: 10.2,
            .canada: 10.4,
            .us: 10.6,
            .germany: 10.8,
            .uk: 18.5,
        ]
        let anomaly = ModelBlend.detectAnomalies(temps)
        XCTAssertEqual(anomaly.outliers, [.uk])
        XCTAssertEqual(anomaly.coreSpread, 0.8, accuracy: 0.001)

        let blended = try XCTUnwrap(ModelBlend.blend(temps, leadHours: 6))
        XCTAssertLessThan(blended, 11.5)

        var h = hour(2, temp: blended, count: 6, wet: 0)
        h.modelLow = 10.0
        h.modelHigh = 18.5
        h.modelTemperatures = Dictionary(uniqueKeysWithValues: temps.map { ($0.key.rawValue, $0.value) })
        let detail = try XCTUnwrap(ModelAgreement.confidence(for: h, unit: .celsius))
        XCTAssertEqual(detail.uncertaintyKind, .outlier)
        XCTAssertEqual(detail.outlierModels, [WeatherModel.uk.rawValue])
        XCTAssertEqual(detail.temperatureLevel, .sure)
        XCTAssertTrue(detail.explanation.contains("1 outlier model differs"))
    }

    func testDistinguishesNormalSpreadFromGenuinelyUncertainWeather() throws {
        let broad: [WeatherModel: Double] = [
            .europeAI: 8.0,
            .europe: 10.0,
            .canada: 12.0,
            .us: 14.0,
            .germany: 16.0,
            .uk: 18.0,
        ]
        XCTAssertTrue(ModelBlend.detectAnomalies(broad).outliers.isEmpty)

        var uncertain = hour(4, temp: 13.0, count: 6, wet: 3)
        uncertain.modelLow = 8.0
        uncertain.modelHigh = 18.0
        uncertain.modelTemperatures = Dictionary(uniqueKeysWithValues: broad.map { ($0.key.rawValue, $0.value) })
        let uDetail = try XCTUnwrap(ModelAgreement.confidence(for: uncertain, unit: .celsius))
        XCTAssertEqual(uDetail.uncertaintyKind, .genuinelyUncertain)
        XCTAssertTrue(uDetail.explanation.hasPrefix("Genuinely uncertain:"))

        var normal = hour(4, temp: 11.5, count: 8, wet: 7)
        normal.modelLow = 10.0
        normal.modelHigh = 13.5
        let nDetail = try XCTUnwrap(ModelAgreement.confidence(for: normal, unit: .celsius))
        XCTAssertEqual(nDetail.uncertaintyKind, .normalSpread)
    }
}

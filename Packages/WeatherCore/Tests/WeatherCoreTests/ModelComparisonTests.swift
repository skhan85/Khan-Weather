import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import WeatherCore

final class ModelComparisonTests: XCTestCase {
    func testParsesSuffixedModels() throws {
        let json = #"""
        {"daily":{"time":[1794546000,1794632400],
          "weather_code_best_match":[3,61],"temperature_2m_max_best_match":[3.2,6.1],"temperature_2m_min_best_match":[-0.4,1.0],
          "rain_sum_best_match":[0,4.2],"showers_sum_best_match":[0,0.3],"snowfall_sum_best_match":[0,0],
          "weather_code_gem_seamless":[3,63],"temperature_2m_max_gem_seamless":[2.9,5.5],"temperature_2m_min_gem_seamless":[-1.0,0.8],
          "rain_sum_gem_seamless":[0,6],"showers_sum_gem_seamless":[null,null],"snowfall_sum_gem_seamless":[0,0],
          "weather_code_gfs_seamless":[2,61],"temperature_2m_max_gfs_seamless":[4.0,7.9],"temperature_2m_min_gfs_seamless":[0.1,2.0],
          "weather_code_ecmwf_ifs025":[3,null],"temperature_2m_max_ecmwf_ifs025":[3.5,null],"temperature_2m_min_ecmwf_ifs025":[0.0,null],
          "weather_code_icon_seamless":[3,61],"temperature_2m_max_icon_seamless":[3.1,6.4],"temperature_2m_min_icon_seamless":[-0.2,1.1]}}
        """#
        let first: [WeatherModel: Double] = [.canada: 0.15, .europe: 0.20, .germany: 0.30]
        let region = BlendRegion(id: "test", name: "Test", boxes: [], useBlend: true,
                                 models: [.canada, .us, .europe, .germany], byDay: Array(repeating: first, count: 6))
        let days = try ModelComparisonProvider.parse(Data(json.utf8), region: region)
        XCTAssertEqual(days.filter { $0.model != .blend }.count, 9, "ECMWF's missing second day is dropped")
        let blend = days.filter { $0.model == .blend }
        XCTAssertEqual(blend.count, 2)
        // Day 1 (the test region's weights): GEM 0.15, ECMWF 0.20, ICON 0.30, GFS 0.
        let weighted: Double = 2.9 * 0.15 + 3.5 * 0.20 + 3.1 * 0.30
        let expected: Double = weighted / 0.65
        XCTAssertEqual(try XCTUnwrap(blend[0].high), expected, accuracy: 0.001)
        let gemDay2 = try XCTUnwrap(days.first { $0.model == .canada && $0.date.timeIntervalSince1970 == 1794632400 })
        XCTAssertEqual(gemDay2.high, 5.5)
        XCTAssertEqual(gemDay2.rainMm, 6)
        XCTAssertEqual(gemDay2.condition, .rain)
        let best = try XCTUnwrap(days.first { $0.model == .bestMatch && $0.date.timeIntervalSince1970 == 1794632400 })
        XCTAssertEqual(best.rainMm ?? 0, 4.5, accuracy: 0.001)
    }

    func testFallsBackToCoreModelsWhenOneIsRefused() async throws {
        let json = #"{"daily":{"time":[1794546000],"temperature_2m_max_gem_seamless":[2.9],"temperature_2m_min_gem_seamless":[-1.0]}}"#
        let provider = ModelComparisonProvider(loader: { request in
            let refused = request.url!.query!.contains("gfs_hrrr")
            return (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: refused ? 400 : 200,
                                                     httpVersion: nil, headerFields: nil)!)
        }, cache: ModelDayCache())
        let days = try await provider.days(at: .fallback)
        XCTAssertEqual(days.map(\.model), [.canada, .blend])
    }

    /// Counts the requests a test loader answers.
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func add() { lock.lock(); n += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    static let oneDay = #"{"daily":{"time":[1794546000],"temperature_2m_max_gem_seamless":[2.9],"temperature_2m_min_gem_seamless":[-1.0]}}"#

    func testATimeoutIsNotAskedAgainWithFewerModels() async {
        let calls = Calls()
        let provider = ModelComparisonProvider(loader: { _ in
            calls.add()
            throw URLError(.timedOut)
        }, cache: ModelDayCache())
        do {
            _ = try await provider.days(at: .fallback)
            XCTFail("a timeout should fail")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
        XCTAssertEqual(calls.count, 1, "one wait, not two")
    }

    func testARateLimitOrServerErrorIsNotAskedAgain() async {
        for status in [429, 503] {
            let calls = Calls()
            let provider = ModelComparisonProvider(loader: { request in
                calls.add()
                return (Data(), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }, cache: ModelDayCache())
            _ = try? await provider.days(at: .fallback)
            XCTAssertEqual(calls.count, 1, "HTTP \(status)")
        }
    }

    func testTheGridReusesTheComparisonForHalfAnHour() async throws {
        let calls = Calls()
        let clock = Calls()   // minutes since the first request
        let start = Date(timeIntervalSince1970: 1_794_546_000)
        let provider = ModelComparisonProvider(loader: { request in
            calls.add()
            return (Data(Self.oneDay.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, cache: ModelDayCache(), now: { start.addingTimeInterval(Double(clock.count) * 60) })
        let first = try await provider.days(at: .fallback)
        for _ in 0..<29 { clock.add() }
        let again = try await provider.days(at: .fallback)
        XCTAssertEqual(first, again)
        XCTAssertEqual(calls.count, 1, "29 minutes later the screen reuses the answer")
        clock.add()
        _ = try await provider.days(at: .fallback)
        XCTAssertEqual(calls.count, 2, "after 30 minutes it asks again")
    }

    func testAFailureIsNotKept() async throws {
        let calls = Calls()
        let provider = ModelComparisonProvider(loader: { request in
            calls.add()
            if calls.count == 1 { throw URLError(.notConnectedToInternet) }
            return (Data(Self.oneDay.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, cache: ModelDayCache())
        _ = try? await provider.days(at: .fallback)
        let days = try await provider.days(at: .fallback)
        XCTAssertFalse(days.isEmpty, "a retry after a failure asks again")
    }

    func testFailureReasonsSayWhatWentWrong() {
        XCTAssertEqual(ModelComparisonProvider.failureReason(URLError(.timedOut)),
                       "Open-Meteo, the model service, didn't answer in time. Try again in a minute.")
        XCTAssertEqual(ModelComparisonProvider.failureReason(URLError(.cannotFindHost)),
                       "Your phone couldn't look up Open-Meteo's address. A DNS filter or a network problem may be blocking it.")
        XCTAssertEqual(ModelComparisonProvider.failureReason(URLError(.notConnectedToInternet)),
                       "Your phone couldn't reach Open-Meteo, the model service. Check your connection and try again.")
        XCTAssertEqual(ModelComparisonProvider.failureReason(ForecastError.httpStatus(429)),
                       "Open-Meteo is limiting requests from your network right now (error 429). Try again in a minute.")
        XCTAssertEqual(ModelComparisonProvider.failureReason(ForecastError.httpStatus(502)),
                       "Open-Meteo, the model service, had a problem (error 502). Try again in a minute.")
        XCTAssertEqual(ModelComparisonProvider.failureReason(ForecastError.httpStatus(400)),
                       "Open-Meteo turned the request away (error 400).")
    }

    func testTheBlendIsUsedWhereItBeatBestMatch() {
        XCTAssertEqual(WeatherModel.usedForTemperatures(at: Coordinate(latitude: 43.52, longitude: -79.88)), .blend)
        // Scored at airports worldwide, the blend beat best match in every region.
        XCTAssertEqual(WeatherModel.usedForTemperatures(at: Coordinate(latitude: 51.5, longitude: -0.12)), .blend)
        XCTAssertEqual(WeatherModel.usedForTemperatures(at: Coordinate(latitude: 24.86, longitude: 67.0)), .blend)
    }
}

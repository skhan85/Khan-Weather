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
}

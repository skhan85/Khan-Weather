import XCTest
@testable import WeatherCore

final class TravelWeatherTests: XCTestCase {
    func testFormattingHelpers() {
        XCTAssertEqual(TravelFormatting.durationText(1906), "32m")
        XCTAssertEqual(TravelFormatting.durationText(15682), "4h 21m")
        XCTAssertNil(TravelFormatting.delayText(90))
        XCTAssertEqual(TravelFormatting.delayText(1100), "+18m traffic")
        XCTAssertGreaterThan(TravelFormatting.hazardRank("severe"), TravelFormatting.hazardRank("caution"))
    }

    func testDecodeTravelReport() throws {
        let json = """
        {
          "generated": 1700000000.0,
          "provider": "Google Routes",
          "summary": {
            "distance_km": 450.4,
            "duration_s": 15682,
            "static_duration_s": 15537,
            "traffic_delay_s": 145,
            "worst_hazard_level": "clear",
            "headline": "Clear roads along route",
            "incident_count": 0
          },
          "polyline": [[43.6532, -79.3832], [45.4215, -75.6972]],
          "waypoints": [
            {
              "index": 0,
              "name": "Toronto",
              "lat": 43.6532,
              "lon": -79.3832,
              "distance_km": 0.0,
              "eta_epoch": 1700000000.0,
              "weather": {
                "time_epoch": 1700000000.0,
                "temperature_c": -0.4,
                "precip_mm": 0.0,
                "wind_kmh": 15.0,
                "wind_gusts_kmh": 28.0,
                "weather_code": 2
              },
              "hazard_level": "clear",
              "hazard_tags": []
            }
          ],
          "incidents": [],
          "depart_options": [
            {
              "offset_hours": 0,
              "depart_epoch": 1700000000.0,
              "duration_s": 15682,
              "hazard_level": "clear",
              "hazard_tags": []
            }
          ]
        }
        """.data(using: .utf8)!

        let report = try JSONDecoder().decode(TravelWeatherReport.self, from: json)
        XCTAssertEqual(report.provider, "Google Routes")
        XCTAssertEqual(report.summary.distance_km, 450.4, accuracy: 0.01)
        XCTAssertEqual(report.waypoints.first?.name, "Toronto")
        XCTAssertEqual(report.depart_options.count, 1)
    }

    func testHazardSummaryAndDepartureComparisons() throws {
        let json = """
        {
          "summary": {"distance_km": 100, "duration_s": 3600, "static_duration_s": 3000, "traffic_delay_s": 600, "worst_hazard_level": "moderate", "headline": "Snow", "incident_count": 0},
          "polyline": [],
          "waypoints": [
            {"index": 0, "name": "Milton", "lat": 43.5, "lon": -79.8, "distance_km": 0, "eta_epoch": 1700000000, "hazard_level": "moderate", "hazard_tags": ["snow", "gusts"]}
          ],
          "incidents": [],
          "depart_options": [
            {"offset_hours": 0, "depart_epoch": 1700000000, "duration_s": 3600, "hazard_level": "moderate", "hazard_tags": ["snow"]},
            {"offset_hours": 2, "depart_epoch": 1700007200, "duration_s": 3000, "hazard_level": "clear", "hazard_tags": []}
          ]
        }
        """.data(using: .utf8)!
        let report = try JSONDecoder().decode(TravelWeatherReport.self, from: json)
        XCTAssertEqual(report.routeHazardSummary(), "Gusts, snow near Milton")
        let comps = report.departureComparisons()
        XCTAssertEqual(comps.count, 1)
        XCTAssertEqual(comps[0].arrivalDeltaMinutes, -10)
        XCTAssertTrue(comps[0].summary.contains("10m faster"))
        XCTAssertTrue(comps[0].summary.contains("lower hazard (clear)"))
    }
}

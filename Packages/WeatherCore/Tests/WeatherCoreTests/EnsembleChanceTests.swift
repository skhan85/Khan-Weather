import XCTest
@testable import WeatherCore

/// The hourly chance of rain mixes in the share of ensemble runs that are wet
/// (ModelBlend.ensembleChanceModels), except in Europe, and the days keep today's recipe.
final class EnsembleChanceTests: XCTestCase {
    let milton = Coordinate(latitude: 43.51, longitude: -79.88)
    let london = Coordinate(latitude: 51.51, longitude: -0.13)
    let lahore = Coordinate(latitude: 31.55, longitude: 74.34)

    func testRegionsAndURL() {
        XCTAssertTrue(OpenMeteoProvider.usesEnsembleChance(milton))
        XCTAssertTrue(OpenMeteoProvider.usesEnsembleChance(lahore))
        XCTAssertFalse(OpenMeteoProvider.usesEnsembleChance(london), "Europe scored worse with ensembles")
        let url = OpenMeteoProvider().ensembleChanceURL(for: milton).absoluteString
        XCTAssertTrue(url.hasPrefix("https://ensemble-api.open-meteo.com/v1/ensemble?"))
        XCTAssertTrue(url.contains("icon_seamless"))
        XCTAssertTrue(url.contains("hourly=precipitation"))
    }

    func testWeightsByLead() {
        XCTAssertEqual(ModelBlend.ensembleChanceWeight(leadHours: 3), 0.7)
        XCTAssertEqual(ModelBlend.ensembleChanceWeight(leadHours: 60), 0.8)
        XCTAssertEqual(ModelBlend.ensembleChanceWeight(leadHours: 100), 0.9)
        XCTAssertEqual(ModelBlend.ensembleChance(20, share: 100, weight: 0.7), 76)
        XCTAssertEqual(ModelBlend.ensembleChance(nil, share: 40, weight: 0.7), 40)
    }

    func testParsesWetShareAcrossEnsembles() throws {
        // Hour 0: icon 2 of 4 runs wet, ukmo 0 of 2, ifs 2 of 2 -> (50 + 0 + 100) / 3 = 50.
        // gem missing: 3 of 4 ensembles is enough.
        let json = """
        {"hourly": {"time": [1795000000, 1795003600],
          "precipitation_icon_seamless": [0.5, 0.0], "precipitation_member01_icon_seamless": [0.3, 0.0],
          "precipitation_member02_icon_seamless": [0.0, 0.0], "precipitation_member03_icon_seamless": [0.1, null],
          "precipitation_ukmo_global_ensemble_20km": [0.0, 0.0], "precipitation_member01_ukmo_global_ensemble_20km": [0.1, 0.0],
          "precipitation_ecmwf_ifs025": [1.0, 0.0], "precipitation_member01_ecmwf_ifs025": [0.2, 0.0],
          "temperature_2m_icon_seamless": [5.0, 5.0]}}
        """
        let shares = try XCTUnwrap(OpenMeteoProvider.parseEnsembleShares(Data(json.utf8)))
        XCTAssertEqual(try XCTUnwrap(shares[1795000000]), 50, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(shares[1795003600]), 0, accuracy: 0.001)
    }

    func testHoursTakeTheEnsembleChanceDaysDoNot() throws {
        let t0 = 1795046400   // a UTC midnight
        let now = Date(timeIntervalSince1970: TimeInterval(t0))
        let hours = (0..<24).map { i -> HourlyForecast in
            var h = HourlyForecast(time: now.addingTimeInterval(Double(i) * 3600), temperature: 5,
                                   precipitationProbability: 20, condition: .overcast)
            h.ensembleWetShare = 100
            h.ensembleWeight = 0.7
            return h
        }
        let f = Forecast(location: milton, timeZoneIdentifier: "UTC",
                         current: CurrentConditions(time: now, temperature: 5, feelsLike: 5, feelsLikeKind: .apparent,
                                                    condition: .overcast, isDay: true),
                         hourly: hours,
                         daily: [DailyForecast(date: now, high: 6, low: 4, precipitationProbability: 20, condition: .overcast)],
                         source: "test", fetchedAt: now).calibratingEnsemblePop()
        XCTAssertEqual(f.hourly[0].precipitationProbability, 76)
        XCTAssertNil(f.hourly[0].ensembleWetShare, "used once, so a second pass can't mix it in again")
        XCTAssertEqual(f.daily[0].precipitationProbability, 20, "the day keeps today's recipe")
        XCTAssertEqual(f.calibratingEnsemblePop().hourly[0].precipitationProbability, 76)
    }
}

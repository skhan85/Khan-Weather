import XCTest
@testable import WeatherCore

/// More ways to tell it's drizzling or raining lightly when the radar shows nothing (27 Nov 2026,
/// Milton: drizzle all morning while the card said "Overcast").
final class LightRainTests: XCTestCase {
    static let milton = Coordinate(latitude: 43.513, longitude: -79.882)

    func forecast(temperature: Double, humidity: Double?) -> Forecast {
        let now = Date()
        let current = CurrentConditions(time: now, temperature: temperature, feelsLike: temperature, feelsLikeKind: .apparent,
                                        humidity: humidity, condition: .overcast, isDay: false)
        var f = Forecast(location: Self.milton, timeZoneIdentifier: "America/Toronto", current: current,
                         hourly: [], daily: [], source: "t", fetchedAt: now)
        let start = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 900).rounded(.down) * 900)
        f.minutely = (0..<8).map { PrecipitationSlot(time: start.addingTimeInterval(Double($0) * 900), precipitation: 0) }
        return f
    }

    /// The hour holding now, with `wet` of `count` models raining.
    func modelsWet(_ f: inout Forecast, _ wet: Int, of count: Int = 10) {
        var h = HourlyForecast(time: f.current.time.addingTimeInterval(-900), temperature: f.current.temperature, condition: .overcast)
        h.modelCount = count
        h.modelsWet = wet
        f.hourly = [h]
    }

    func testTwoNearbyRainReportsUnderADryRadarMeanDrizzle() {
        let now = Date()
        var f = forecast(temperature: 5, humidity: 92)
        modelsWet(&f, 6)
        var o = Observation(stationName: "3 Netatmo stations", observedAt: now, temperature: 5, distanceKm: 2)
        o.noteDrizzle(station: "Hamilton Airport", km: 26, condition: .rain, observedAt: now)
        f.observation = o
        // One report is enough in air this damp (Milton, 27 Nov, 8:50 pm: only Pearson, 30 km).
        XCTAssertEqual(f.agreeingNowWithNowcast(at: now).current.condition, .drizzle)

        f.observation?.noteDrizzle(station: "Toronto Pearson", km: 30, condition: .rain, observedAt: now)
        f.observation?.noteDrizzle(station: "Toronto Pearson", km: 30, condition: .rain, observedAt: now)
        XCTAssertEqual(f.observation?.nearbyWetStations?.count, 2, "the same station counts once")
        let shown = f.agreeingNowWithNowcast(at: now)
        XCTAssertEqual(shown.current.condition, .drizzle)
        XCTAssertEqual(shown.nowcast(at: now)?.kind, .rain, "Next 2 hours agrees with the card")
        XCTAssertTrue(shown.skySource?.contains("Hamilton Airport") == true)

        // Drier air here: their rain isn't falling here.
        f.current.humidity = 84
        XCTAssertEqual(f.agreeingNowWithNowcast(at: now).current.condition, .overcast)

        // Snow reports don't count (the radar sees snow), nor do old ones.
        var snow = Observation(stationName: "x", observedAt: now, temperature: 0, distanceKm: 2)
        snow.noteDrizzle(station: "A", km: 20, condition: .snow, observedAt: now)
        snow.noteDrizzle(station: "B", km: 20, condition: .rain, observedAt: now.addingTimeInterval(-7200))
        XCTAssertNil(snow.nearbyWetStations)
    }

    func testMostModelsWetNowInDampAirMeansDrizzle() {
        let now = Date()
        var f = forecast(temperature: 6, humidity: 93)
        var h = HourlyForecast(time: now.addingTimeInterval(-900), temperature: 6, condition: .overcast)
        h.modelCount = 6
        h.modelsWet = 4
        f.hourly = [h]
        let shown = f.agreeingNowWithNowcast(at: now)
        XCTAssertEqual(shown.current.condition, .drizzle)
        XCTAssertEqual(shown.nowcast(at: now)?.kind, .rain, "Next 2 hours agrees with the card")

        // Only a third of them wet, or drier air, or near freezing: left alone.
        f.hourly[0].modelsWet = 2
        XCTAssertEqual(f.agreeingNowWithNowcast(at: now), f)
        f.hourly[0].modelsWet = 4
        f.current.humidity = 85
        XCTAssertEqual(f.agreeingNowWithNowcast(at: now), f)
        f.current.humidity = 93
        f.current.temperature = 0.5
        XCTAssertEqual(f.agreeingNowWithNowcast(at: now), f)
        // A radar showing rain is handled by the radar, not this.
        f.current.temperature = 6
        f.radar = RadarNow(rainMmPerHour: 1, snowCmPerHour: 0, time: now)
        XCTAssertEqual(f.drizzlingRadarCantSee(slots: []), f)
    }

    func testLightEchoCountsInSaturatedAir() {
        let now = Date()
        let light = RadarNow(rainMmPerHour: 0.3, snowCmPerHour: 0, time: now)
        // Damp air: a 0.3 mm/h echo is drizzle reaching the ground.
        let damp = forecast(temperature: 6, humidity: 95).applyingRadar(light)
        XCTAssertEqual(damp.current.condition, .drizzle)
        XCTAssertEqual(damp.nowcast(at: now)?.kind, .rain)
        // Drier air: the same echo is treated as virga or clutter, as before.
        let dry = forecast(temperature: 6, humidity: 80).applyingRadar(light)
        XCTAssertEqual(dry.current.condition, .overcast)
        XCTAssertNil(dry.radar)
    }

    func testMETARNotesRainAtOtherAirports() throws {
        let json = #"""
        [{"icaoId":"KLGA","name":"New York/La Guardia Arpt, NY, US","lat":40.7794,"lon":-73.8803,"obsTime":1794578460,
          "temp":8.9,"dewp":8.1,"wdir":300,"wspd":12,"visib":"10+","wxString":"BR","cover":"OVC"},
         {"icaoId":"KJFK","name":"New York/JF Kennedy Intl, NY, US","lat":40.6392,"lon":-73.7639,"obsTime":1794578460,
          "temp":9.4,"dewp":8.2,"wdir":"VRB","wspd":3,"visib":6,"wxString":"-RA","cover":"OVC"},
         {"icaoId":"KEWR","name":"Newark Liberty Intl, NJ, US","lat":40.6925,"lon":-74.1687,"obsTime":1794578460,
          "temp":9.0,"dewp":8.0,"wdir":200,"wspd":5,"visib":5,"wxString":"-DZ BR","cover":"OVC"}]
        """#
        let nyc = Coordinate(latitude: 40.75, longitude: -73.9)
        let now = Date(timeIntervalSince1970: 1794578460 + 600)
        let o = try XCTUnwrap(METARProvider.parse(Data(json.utf8), near: nyc, now: now, maxDistanceKm: 40, maxAge: 10800))
        XCTAssertEqual(o.stationName, "New York/La Guardia Arpt")
        XCTAssertEqual(o.nearbyWetStations?.count, 2)
        XCTAssertNotNil(o.nearbyDrizzleStation)
    }

    /// 27 Nov, 7:48 pm in Mississauga: Pearson (9 km) said light rain, 92% here, radar dry, drizzling.
    func testNearbyStationRainInSaturatedAirSurvivesADryRadar() {
        let now = Date()
        var f = forecast(temperature: 4, humidity: 92)
        var o = Observation(stationName: "3 Netatmo stations", observedAt: now, temperature: 4, distanceKm: 3)
        o.condition = .rain
        o.conditionText = "Light Rain"
        o.skyStationName = "Toronto Pearson Int'l Airport"
        o.skyDistanceKm = 9
        f.observation = o
        f.current.condition = .rain
        let dryRadar = RadarNow(rainMmPerHour: 0, snowCmPerHour: 0, time: now)
        let shown = f.applyingRadar(dryRadar).agreeingNowWithNowcast(at: now)
        XCTAssertEqual(shown.current.condition, .drizzle)
        XCTAssertTrue(shown.skySource?.contains("Toronto Pearson") == true)
        XCTAssertEqual(shown.nowcast(at: now)?.kind, .rain, "Next 2 hours agrees with the card")

        // Drier air, or a station too far away: the dry radar wins as before.
        var drier = f
        drier.current.humidity = 86
        XCTAssertEqual(drier.applyingRadar(dryRadar).current.condition, .overcast)
        var far = f
        far.observation?.skyDistanceKm = 30
        XCTAssertEqual(far.applyingRadar(dryRadar).current.condition, .overcast)
    }

    func testMiltonStyleLightRainAt86HumidityCounts() {
        let now = Date()
        let moderateLight = RadarNow(rainMmPerHour: 0.7, snowCmPerHour: 0, time: now)
        XCTAssertEqual(forecast(temperature: 7, humidity: 86).applyingRadar(moderateLight).current.condition, .rain)

        var f = forecast(temperature: 7, humidity: 86)
        modelsWet(&f, 6)
        var o = Observation(stationName: "3 Netatmo stations", observedAt: now, temperature: 7, distanceKm: 3)
        o.noteDrizzle(station: "Hamilton Airport", km: 34, condition: .rain, observedAt: now)
        o.noteDrizzle(station: "Waterloo Airport", km: 37, condition: .rain, observedAt: now)
        f.observation = o
        // Two nearby airports reporting rain + 86% RH -> drizzle even when radar is dry, and light 0.3 mm/h echo counts.
        XCTAssertEqual(f.agreeingNowWithNowcast(at: now).current.condition, .drizzle)
        XCTAssertEqual(f.applyingRadar(RadarNow(rainMmPerHour: 0.3, snowCmPerHour: 0, time: now)).current.condition, .drizzle)
    }

    /// A clean ECCC radar used to wipe the models' light rain from Next 2 hours whatever the ground
    /// said (Dec 2026 change). It still does in dry air, but not with damp air or a wet station.
    func testCleanECCCRadarDoesNotVetoDrizzleTheGroundReports() {
        func dryRelay(from start: Date) -> RelayNowcast {
            let slots = (0..<20).map { i -> String in
                #"{"time":"","epoch":\#(start.timeIntervalSince1970 + Double(i) * 360),"precip_mmh":0,"rain_mmh":0,"snow_cmh":0}"#
            }
            return try! JSONDecoder().decode(RelayNowcast.self, from: Data(
                #"{"source":"ECCC Radar 1km","slots":[\#(slots.joined(separator: ","))]}"#.utf8))
        }
        let now = Date()
        var f = forecast(temperature: 6, humidity: 80)
        f.minutely = f.minutely.map { PrecipitationSlot(time: $0.time, precipitation: 0.1, rain: 0.1, snowfall: 0) }
        let relay = dryRelay(from: f.minutely[0].time)
        // Dry air, nothing wet nearby: the clean radar wins.
        XCTAssertEqual(f.applyingRadarNowcast(relay).minutely[0].precipitation, 0)
        // Damp air: drizzle falls below the beam, so the models' light rain stays.
        var damp = f
        damp.current.humidity = 95
        XCTAssertEqual(damp.applyingRadarNowcast(relay).minutely[0].precipitation, 0.1, accuracy: 0.001)
        // A nearby station reporting rain keeps it too.
        var wet = f
        var o = Observation(stationName: "x", observedAt: now, temperature: 6, distanceKm: 2)
        o.noteDrizzle(station: "Hamilton Airport", km: 26, condition: .drizzle, observedAt: now)
        wet.observation = o
        XCTAssertEqual(wet.applyingRadarNowcast(relay).minutely[0].precipitation, 0.1, accuracy: 0.001)
    }

    /// 11 Dec, 9:05 am in Milton: Burlington Pier (24 km) and two more stations reported rain, 4 of
    /// 10 models had rain now, home gauges dry, and the card said "Drizzle". It wasn't raining.
    func testFarStationRainNeedsMostModels() {
        let now = Date()
        var f = forecast(temperature: 3, humidity: 90)
        var o = Observation(stationName: "3 home weather stations", observedAt: now, temperature: 3, distanceKm: 3)
        o.noteDrizzle(station: "Burlington Pier", km: 24, condition: .rain, observedAt: now)
        o.noteDrizzle(station: "Hamilton RBG", km: 25, condition: .rain, observedAt: now)
        o.noteDrizzle(station: "Hamilton Airport", km: 30, condition: .rain, observedAt: now)
        f.observation = o
        modelsWet(&f, 4)
        let shown = f.agreeingNowWithNowcast(at: now)
        XCTAssertEqual(shown.current.condition, .overcast)
        XCTAssertNil(shown.nowcast(at: now), "Next 2 hours doesn't say rain is stopping under a dry card")
        modelsWet(&f, 6)
        XCTAssertEqual(f.agreeingNowWithNowcast(at: now).current.condition, .drizzle)
    }

    /// 11 Dec, 7:03 am in Milton: RainViewer's radar motion said light rain in 10 min, the models and
    /// all rain gauges were dry, and the card said "Drizzle" (damp air, 90%). It wasn't drizzling.
    func testRadarMotionAloneDoesNotMakeDrizzle() {
        let now = Date()
        var f = forecast(temperature: 3, humidity: 90)
        f.minutely[1] = PrecipitationSlot(time: f.minutely[1].time, precipitation: 0.1, rain: 0.1, snowfall: 0)
        f.nowcastEvidence = NowcastEvidence(radarSource: "RainViewer radar motion",
                                            radarFirstEcho: now.addingTimeInterval(600))
        XCTAssertEqual(f.agreeingNowWithNowcast(at: now).current.condition, .overcast)
        // Xweather's minutely forecast is no better at it.
        f.nowcastEvidence?.radarSource = "Xweather Minutely"
        XCTAssertEqual(f.agreeingNowWithNowcast(at: now).current.condition, .overcast)
        // Next 2 hours still says the rain is coming, and the card doesn't contradict it.
        XCTAssertEqual(f.agreeingNowWithNowcast(at: now).nowcast(at: now)?.kind, .rain)

        // Environment Canada's own radar extrapolation backs it (27 Nov rule kept).
        f.nowcastEvidence?.radarSource = "ECCC Radar 1km"
        XCTAssertEqual(f.agreeingNowWithNowcast(at: now).current.condition, .drizzle)
        // So do the models' own 15-minute data.
        f.nowcastEvidence = NowcastEvidence(modelFirstWet: f.minutely[1].time, modelKind: .rain,
                                            radarSource: "RainViewer radar motion", radarFirstEcho: now.addingTimeInterval(600))
        XCTAssertEqual(f.agreeingNowWithNowcast(at: now).current.condition, .drizzle)
        // No radar at all (widget without the relay): the slots are the models' own.
        f.nowcastEvidence = nil
        XCTAssertEqual(f.agreeingNowWithNowcast(at: now).current.condition, .drizzle)
    }
    /// 1 Jan 2027, 3:11 pm in Milton: Campbellville (8 km) reported rain, 7 of 10 models had rain now,
    /// Next 2 hours said "Rain starting in about 5 min", home stations read 87%, and the card said
    /// "Overcast". Airports all around reported light rain at 80-85%.
    func testCloseStationRainWithRainDueCountsAt87Humidity() {
        let now = Date()
        var f = forecast(temperature: 4, humidity: 87)
        modelsWet(&f, 7)
        var o = Observation(stationName: "3 home weather stations", observedAt: now, temperature: 4, distanceKm: 4)
        o.noteDrizzle(station: "Campbellville", km: 8, condition: .rain, observedAt: now)
        f.observation = o
        // No rain due within the hour: one report still needs 90%.
        XCTAssertEqual(f.agreeingNowWithNowcast(at: now).current.condition, .overcast)

        f.minutely[1] = PrecipitationSlot(time: f.minutely[1].time, precipitation: 0.15, rain: 0.15, snowfall: 0)
        let shown = f.agreeingNowWithNowcast(at: now)
        XCTAssertEqual(shown.current.condition, .drizzle)
        XCTAssertTrue(shown.skySource?.contains("Campbellville") == true)
        let next = shown.nowcast(at: now)
        XCTAssertEqual(next?.kind, .rain)
        if case .starting = next?.change { XCTFail("Next 2 hours mustn't say rain is starting under a wet card") }

        // The same report from 24 km away isn't enough at 87%.
        var far = f
        var fo = Observation(stationName: "3 home weather stations", observedAt: now, temperature: 4, distanceKm: 4)
        fo.noteDrizzle(station: "Burlington Pier", km: 24, condition: .rain, observedAt: now)
        far.observation = fo
        XCTAssertEqual(far.agreeingNowWithNowcast(at: now).current.condition, .overcast)
    }
    /// 1 Jan 2027, 3:11 pm in Milton: no radar reading, models' rain from 3:16, and it stayed dry. The
    /// line said "Rain starting in about 5 min" and "Dry until about 3:16 PM".
    func testModelOnlyStartGivesNoCountdown() {
        let now = Date()
        var f = forecast(temperature: 4, humidity: 87)
        f.minutely[1] = PrecipitationSlot(time: f.minutely[1].time, precipitation: 0.15, rain: 0.15, snowfall: 0)
        f.nowcastEvidence = NowcastEvidence(modelFirstWet: f.minutely[1].time, modelKind: .rain)
        let n = f.nowcast(at: now)
        XCTAssertEqual(n?.text, "Rain possible within the hour")
        XCTAssertEqual(n?.shortText, "Rain possible")
        XCTAssertNil(n?.minutesUntilChange, "no \"Dry until about\" clock line")
        XCTAssertNil(RainCountdown.from(n, now: now))
        XCTAssertFalse(RainHeadsUp.body(n!, at: now, timeZone: .current).contains("around"))

        // Later than an hour: no timed heads-up planned either.
        var later = f
        later.minutely[1] = PrecipitationSlot(time: f.minutely[1].time, precipitation: 0, rain: 0, snowfall: 0)
        later.minutely[6] = PrecipitationSlot(time: f.minutely[6].time, precipitation: 0.15, rain: 0.15, snowfall: 0)
        XCTAssertEqual(later.nowcast(at: now)?.text, "Rain possible in the next 2 hours")
        XCTAssertNil(RainHeadsUp.plannedSoon(later.nowcast(at: now), now: now))

        // Radar showing it coming keeps the countdown.
        f.nowcastEvidence?.radarSource = "ECCC Radar 1km"
        f.nowcastEvidence?.radarFirstEcho = f.minutely[1].time
        XCTAssertTrue(f.nowcast(at: now)?.text.hasPrefix("Rain starting in about") == true)
        XCTAssertNotNil(f.nowcast(at: now)?.minutesUntilChange)
    }
    /// 1 Jan 2027, 5:52 pm in Milton: card "Rain" at 1° (raining), models' 15-minute data all snow,
    /// Next 2 hours "Snow stopping in about 1 hr 55 min".
    func testNextTwoHoursTakesTheCardsRainOrSnow() {
        let now = Date()
        var f = forecast(temperature: 1, humidity: 93)
        f.current.condition = .rain
        f.minutely = f.minutely.map { PrecipitationSlot(time: $0.time, precipitation: 0.1, rain: 0, snowfall: 0.14) }
        modelsWet(&f, 10)
        XCTAssertEqual(f.nowcastSlots(at: now).first?.kind, .rain)
        XCTAssertEqual(f.nowcast(at: now)?.kind, .rain)
        f.current.condition = .snow
        XCTAssertEqual(f.nowcast(at: now)?.kind, .snow)

        // A real changeover stays: the blend has rain this hour and snow the next.
        f.current.condition = .rain
        var h0 = HourlyForecast(time: now.addingTimeInterval(-900), temperature: 1, condition: .rain)
        h0.rain = 0.5
        var h1 = HourlyForecast(time: now.addingTimeInterval(2700), temperature: -1, condition: .snow)
        h1.snowfall = 0.7
        f.hourly = [h0, h1]
        let slots = f.nowcastSlots(at: now)
        XCTAssertEqual(slots.first?.kind, .rain)
        XCTAssertEqual(slots.last?.kind, .snow)
    }
}

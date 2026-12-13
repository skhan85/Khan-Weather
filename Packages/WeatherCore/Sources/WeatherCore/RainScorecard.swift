import Foundation

/// Keeps score of Next 2 hours at the user's own location. Each refresh notes the call the card made
/// (rain due or dry) and what was seen on the ground: the nearby home rain gauges, the radar and the
/// user's own reports. Two hours later each call is graded against what came after it.
///
/// Asked for on 13 Dec after 7:18 am in Milton: the card said "Dry for at least the next 2 hours",
/// the radar showed rain over the town and five home gauges caught nothing, and there was no way to
/// tell afterwards how often the card is right here. Same as Android `RainScorecard`.
public struct RainScorecard: Codable, Equatable, Sendable {
    /// What Next 2 hours said at one moment.
    public struct Call: Codable, Equatable, Sendable {
        public var time: Date
        public var latitude: Double
        public var longitude: Double
        /// Rain or snow due within two hours (the card's line), else dry.
        public var wet: Bool

        public init(time: Date, latitude: Double, longitude: Double, wet: Bool) {
            self.time = time
            self.latitude = latitude
            self.longitude = longitude
            self.wet = wet
        }
    }

    /// What the ground and the radar showed at one refresh.
    public struct Sample: Codable, Equatable, Sendable {
        public var time: Date
        public var latitude: Double
        public var longitude: Double
        /// Most rain any nearby home gauge caught in the last hour (mm), and how many gauges reported.
        public var gaugeMm: Double?
        public var gauges: Int?
        /// The radar showed rain or snow over the spot now (nil: no radar answer).
        public var radarWet: Bool?
        /// The user's own report in effect and when they made it.
        public var reportWet: Bool?
        public var reportTime: Date?

        public init(time: Date, latitude: Double, longitude: Double, gaugeMm: Double? = nil, gauges: Int? = nil,
                    radarWet: Bool? = nil, reportWet: Bool? = nil, reportTime: Date? = nil) {
            self.time = time
            self.latitude = latitude
            self.longitude = longitude
            self.gaugeMm = gaugeMm
            self.gauges = gauges
            self.radarWet = radarWet
            self.reportWet = reportWet
            self.reportTime = reportTime
        }
    }

    public enum Verdict: String, Codable, Sendable {
        case right, missedRain, falseAlarm, unclear
    }

    /// One graded call and why.
    public struct Graded: Equatable, Sendable {
        public let call: Call
        public let verdict: Verdict
        /// "Your report said rain", "Gauges caught 0.4 mm", "Gauges caught nothing".
        public let reason: String?
        /// The ground stayed dry while the radar showed rain over the spot.
        public let radarOnly: Bool
    }

    public struct Summary: Equatable, Sendable {
        public var right = 0
        public var missedRain = 0
        public var falseAlarm = 0
        public var unclear = 0
        /// Calls where the ground stayed dry but the radar showed rain.
        public var radarOnly = 0
        /// Calls with a clear answer.
        public var checked: Int { right + missedRain + falseAlarm }
    }

    public var calls: [Call] = []
    public var samples: [Sample] = []

    public init(calls: [Call] = [], samples: [Sample] = []) {
        self.calls = calls
        self.samples = samples
    }

    public static let keepDays = 14
    /// A new call is noted at most this often, unless the card changes its mind.
    public static let callGap: TimeInterval = 30 * 60
    /// A new sample is noted at most this often, unless a report changes.
    public static let sampleGap: TimeInterval = 10 * 60
    /// The span a call speaks for.
    public static let window: TimeInterval = 2 * 3600
    /// Samples count for a call only this close to where it was made.
    public static let nearKm: Double = 3
    /// A gauge catching this much in an hour (mm) means it rained.
    public static let wetGaugeMm: Double = 0.2
    /// Station readings older than this when sampled don't count.
    public static let gaugeMaxAge: TimeInterval = 30 * 60

    /// Notes what the card says now and what the ground and radar show, from the forecast on screen.
    public mutating func record(_ forecast: Forecast, now: Date = Date()) {
        let lat = forecast.location.latitude, lon = forecast.location.longitude
        let wetDue = forecast.nowcast(at: now) != nil
        if wetDue || forecast.dryHeadline(at: now) != nil {
            let last = calls.last
            let moved = last.map { Self.km($0.latitude, $0.longitude, lat, lon) > Self.nearKm } ?? true
            if last == nil || moved || last!.wet != wetDue || now.timeIntervalSince(last!.time) >= Self.callGap {
                calls.append(Call(time: now, latitude: lat, longitude: lon, wet: wetDue))
            }
        }
        let sample = Self.sample(forecast, now: now)
        let lastSample = samples.last
        let reportChanged = lastSample.map { $0.reportTime != sample.reportTime || $0.reportWet != sample.reportWet } ?? true
        if lastSample == nil || reportChanged || now.timeIntervalSince(lastSample!.time) >= Self.sampleGap {
            samples.append(sample)
        }
        let cutoff = now.addingTimeInterval(-Double(Self.keepDays) * 86_400)
        calls.removeAll { $0.time < cutoff }
        samples.removeAll { $0.time < cutoff }
    }

    static func sample(_ f: Forecast, now: Date) -> Sample {
        var s = Sample(time: now, latitude: f.location.latitude, longitude: f.location.longitude)
        if let o = f.observation, let n = o.rainGauges, n > 0, let mm = o.rainLastHourMm,
           now.timeIntervalSince(o.observedAt) <= Self.gaugeMaxAge {
            s.gaugeMm = mm
            s.gauges = n
        }
        let ev = f.nowcastEvidence
        if f.radar?.isPrecipitating == true {
            s.radarWet = true
        } else if let echo = ev?.radarFirstEcho, echo <= now.addingTimeInterval(6 * 60) {
            s.radarWet = true
        } else if ev?.radarSource != nil {
            s.radarWet = false
        }
        if ev?.reportMine == true, let wet = ev?.reportWet {
            s.reportWet = wet
            s.reportTime = ev?.reportTime
        }
        return s
    }

    /// The call's grade once its two hours (and a little after, for the gauges) are over; nil before.
    public func grade(_ call: Call, now: Date = Date()) -> Graded? {
        let end = call.time.addingTimeInterval(Self.window)
        guard now >= end.addingTimeInterval(15 * 60) else { return nil }
        let near = samples.filter { Self.km($0.latitude, $0.longitude, call.latitude, call.longitude) <= Self.nearKm }
        // The user's own reports made after the call and within its two hours.
        var reports: [Date: Bool] = [:]
        for s in near {
            if let t = s.reportTime, let wet = s.reportWet, t > call.time, t <= end { reports[t] = wet }
        }
        let reportWet = reports.values.contains(true)
        let reportDry = reports.values.contains(false)
        // A gauge's last hour, read 45 min to 2 h 15 min after the call, sits mostly inside its two hours.
        let gaugeReads = near.filter {
            $0.gaugeMm != nil && $0.time >= call.time.addingTimeInterval(45 * 60) && $0.time <= end.addingTimeInterval(15 * 60)
        }
        let wettest = gaugeReads.compactMap(\.gaugeMm).max()
        let gaugeWet = (wettest ?? 0) >= Self.wetGaugeMm
        let gaugeDry = !gaugeWet && gaugeReads.contains { ($0.gauges ?? 0) >= 2 && ($0.gaugeMm ?? 1) == 0 }
        let radarWet = near.contains { $0.time > call.time && $0.time <= end && $0.radarWet == true }

        let groundWet = reportWet || (gaugeWet && !reportDry)
        let groundDry = !groundWet && (reportDry || gaugeDry)
        let reason: String? = groundWet
            ? (reportWet ? "Your report said rain" : "Gauges caught \(WeatherFormat.precipitationAmount(wettest ?? 0))")
            : groundDry ? (reportDry ? "Your report said dry" : "Gauges caught nothing") : nil
        let verdict: Verdict
        if groundWet {
            verdict = call.wet ? .right : .missedRain
        } else if groundDry {
            verdict = call.wet ? .falseAlarm : .right
        } else {
            verdict = .unclear
        }
        return Graded(call: call, verdict: verdict, reason: reason, radarOnly: groundDry && radarWet)
    }

    /// Every call that can be graded, newest first.
    public func graded(now: Date = Date()) -> [Graded] {
        calls.reversed().compactMap { grade($0, now: now) }
    }

    public func summary(now: Date = Date()) -> Summary {
        var s = Summary()
        for g in graded(now: now) {
            switch g.verdict {
            case .right: s.right += 1
            case .missedRain: s.missedRain += 1
            case .falseAlarm: s.falseAlarm += 1
            case .unclear: s.unclear += 1
            }
            if g.radarOnly { s.radarOnly += 1 }
        }
        return s
    }

    static func km(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        EnvironmentCanadaProvider.distanceKm(Coordinate(latitude: lat1, longitude: lon1), Coordinate(latitude: lat2, longitude: lon2))
    }
}

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What someone standing outside says the sky is doing. 27 Nov, 7:48 pm in Mississauga the card
/// said "Overcast" while it drizzled: radar beams pass over drizzle, and stations are kilometres
/// away. A person at the spot is the best sensor there is, so a fresh report beats every guess.
public enum ReportKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case clear, partlyCloudy, cloudy, fog
    case drizzle, rain, heavyRain, thunderstorm
    case flurries, snow, rainAndSnow, freezingRain

    public var id: String { rawValue }

    /// Button label: what the person sees outside.
    public func label(isDay: Bool = true) -> String {
        switch self {
        case .clear: return isDay ? "Sunny" : "Clear"
        case .partlyCloudy: return "Some clouds"
        case .cloudy: return "Cloudy"
        case .fog: return "Foggy"
        case .drizzle: return "Drizzle"
        case .rain: return "Raining"
        case .heavyRain: return "Pouring"
        case .thunderstorm: return "Thunder"
        case .flurries: return "Flurries"
        case .snow: return "Snowing"
        case .rainAndSnow: return "Rain and snow"
        case .freezingRain: return "Freezing rain"
        }
    }

    public var condition: WeatherCondition {
        switch self {
        case .clear: return .clear
        case .partlyCloudy: return .partlyCloudy
        case .cloudy: return .overcast
        case .fog: return .fog
        case .drizzle: return .drizzle
        case .rain, .heavyRain: return .rain
        case .thunderstorm: return .thunderstorm
        case .flurries, .snow: return .snow
        case .rainAndSnow: return .rain
        case .freezingRain: return .freezingRain
        }
    }

    /// The Now card's words for it.
    public var conditionText: String {
        switch self {
        case .clear: return "Clear"
        case .partlyCloudy: return "Partly cloudy"
        case .cloudy: return "Cloudy"
        case .fog: return "Fog"
        case .drizzle: return "Drizzle"
        case .rain: return "Rain"
        case .heavyRain: return "Heavy rain"
        case .thunderstorm: return "Thunderstorm"
        case .flurries: return "Flurries"
        case .snow: return "Snow"
        case .rainAndSnow: return "Rain and snow"
        case .freezingRain: return "Freezing rain"
        }
    }

    /// Something is falling (or a storm): the learner counts these hours as wet.
    public var isWet: Bool {
        switch self {
        case .clear, .partlyCloudy, .cloudy, .fog: return false
        default: return true
        }
    }

    /// The current 15-minute slot, so Next 2 hours agrees with the card: rain in mm and snow in
    /// cm per 15 minutes, picked to land in the chart's band for that word (drizzle under 0.5 mm/h,
    /// light rain, heavy rain from 7.6 mm/h, light snow).
    var slot: (rain: Double, snow: Double) {
        switch self {
        case .clear, .partlyCloudy, .cloudy, .fog: return (0, 0)
        case .drizzle: return (0.1, 0)
        case .rain: return (0.4, 0)
        case .heavyRain: return (2.5, 0)
        case .thunderstorm: return (1.5, 0)
        case .flurries: return (0, 0.1)
        case .snow: return (0, 0.12)
        case .rainAndSnow: return (0.15, 0.15)
        case .freezingRain: return (0.3, 0)
        }
    }

    /// The report that means what the Now card showed, so the relay can tell a "that's wrong"
    /// report from one that agrees (nil when the card's condition isn't known).
    public init?(shown c: WeatherCondition) {
        switch c {
        case .clear, .mainlyClear: self = .clear
        case .partlyCloudy: self = .partlyCloudy
        case .mostlyCloudy, .overcast: self = .cloudy
        case .fog: self = .fog
        case .drizzle: self = .drizzle
        case .freezingDrizzle, .freezingRain: self = .freezingRain
        case .rain, .rainShowers: self = .rain
        case .snow, .snowGrains, .snowShowers: self = .snow
        case .thunderstorm, .thunderstormHail: self = .thunderstorm
        case .unknown: return nil
        }
    }

    /// The order the buttons appear in: dry first, then rain, then winter.
    public static let shown: [ReportKind] = [.clear, .partlyCloudy, .cloudy, .fog,
                                              .drizzle, .rain, .heavyRain, .thunderstorm,
                                              .flurries, .snow, .rainAndSnow, .freezingRain]
}

/// What the relay found when it looked again at a report that disagreed with the Now card
/// (tools/learn/recheck.py): fresh radar, nearby stations and the models at the spot.
public struct ReportCheck: Codable, Equatable, Sendable {
    public enum Verdict: String, Codable, Sendable {
        /// The relay is still looking.
        case pending
        case backsReport = "backs_report"
        case backsForecast = "backs_forecast"
        case unclear
    }
    /// "rain" (wet against dry), "type" (snow against rain) or "sky" (sunny against cloudy, fog).
    public var miss: String?
    public var verdict: Verdict
    /// What backed the report, or went against it: "radar", a station's name, "most models".
    public var backing: [String]
    public var against: [String]
    /// The report counts for the forecast (and on other phones): the relay's weighing, from the
    /// second look, the reporter's track record and other reports nearby.
    public var counts: Bool

    public init(miss: String? = nil, verdict: Verdict, backing: [String] = [], against: [String] = [],
                counts: Bool = true) {
        self.miss = miss
        self.verdict = verdict
        self.backing = backing
        self.against = against
        self.counts = counts
    }

    /// The Now card's line under "Sky from your report". `reportWet`: the report says rain or snow.
    public func line(reportWet: Bool) -> String {
        func join(_ names: [String]) -> String {
            guard let last = names.last else { return "" }
            return names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last
        }
        let learns = miss == "rain" ? " Logged as a miss so the rain forecast here learns from it."
                                    : " Logged as a miss."
        let tail = counts ? learns : " Your report stays on your phone until someone nearby reports the same."
        switch verdict {
        case .pending:
            return "Checking your report against radar and nearby stations…"
        case .backsReport where !backing.isEmpty:
            return "Checked again: \(join(backing)) \(backing.count == 1 ? "backs" : "back") your report." + learns
        case .backsForecast where !against.isEmpty:
            let one = against.count == 1
            let says: String
            if miss == "rain" {
                says = reportWet ? (one ? "reads dry here" : "read dry here")
                                 : (one ? "still shows rain here" : "still show rain here")
            } else {
                says = one ? "agrees with the forecast" : "agree with the forecast"
            }
            return "Checked again: \(join(against)) \(says)." + tail
        default:
            return "Checked again: nothing nearby could confirm it or rule it out." + tail
        }
    }
}

/// One report: what, when and where. `id` lets the app tell its own reports in the relay's list.
public struct ConditionReport: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: ReportKind
    public var time: Date
    public var latitude: Double
    public var longitude: Double
    /// True for a report made on this phone.
    public var mine: Bool
    /// What the Now card showed before the report, sent so the relay can check a disagreement.
    public var shown: ReportKind?
    /// The relay's second look (this phone's own report, or one from the relay's list).
    public var check: ReportCheck?
    /// From the relay: this report doesn't carry enough weight to count (one person, and radar,
    /// stations and models all said otherwise). Other phones don't apply it.
    public var doubt: Bool?

    public init(id: String = UUID().uuidString, kind: ReportKind, time: Date = Date(),
                at c: Coordinate, mine: Bool = true, shown: ReportKind? = nil,
                check: ReportCheck? = nil, doubt: Bool? = nil) {
        self.id = id
        self.kind = kind
        self.time = time
        self.latitude = c.latitude
        self.longitude = c.longitude
        self.mine = mine
        self.shown = shown
        self.check = check
        self.doubt = doubt
    }

    /// The report disagrees with what the card showed, so the relay looks again.
    public var isMiss: Bool { shown != nil && shown != kind }

    public var coordinate: Coordinate { Coordinate(latitude: latitude, longitude: longitude) }

    /// A report holds for 45 minutes within 8 km of where it was made, whoever made it: the
    /// widget gets this phone's reports back from the relay without knowing they're its own, so
    /// one rule keeps the widget and the app saying the same.
    public static let maxAge: TimeInterval = 45 * 60
    public static let maxKm: Double = 8

    public func applies(at c: Coordinate, now: Date = Date()) -> Bool {
        // Someone else's report that the relay doesn't believe: one bad tap mustn't change
        // everyone's card. This phone's own report always shows here.
        if !mine && doubt == true { return false }
        let age = now.timeIntervalSince(time)
        return age >= -300 && age <= Self.maxAge && EnvironmentCanadaProvider.distanceKm(coordinate, c) <= Self.maxKm
    }
}

public extension Forecast {
    /// The newest report that holds here, or nil.
    func activeReport(_ reports: [ConditionReport], now: Date = Date()) -> ConditionReport? {
        reports.filter { $0.applies(at: location, now: now) }.max { $0.time < $1.time }
    }

    /// Runs last, after radar and the nowcast: a fresh report from someone at the spot sets the
    /// sky, the Now card's words, the first hour (via `current`) and the current 15-minute slot of
    /// Next 2 hours, so every screen and the widget say the same. Temperature is untouched.
    func applyingReports(_ reports: [ConditionReport], now: Date = Date()) -> Forecast {
        guard let report = activeReport(reports, now: now) else { return self }
        var copy = self
        copy.current.condition = report.kind.condition
        copy.observation?.conditionText = report.kind.conditionText
        if !report.kind.isWet || report.kind == .thunderstorm { copy.radar = nil }
        var evidence = copy.nowcastEvidence ?? NowcastEvidence()
        evidence.reportText = report.kind.conditionText
        evidence.reportTime = report.time
        evidence.reportMine = report.mine
        evidence.reportWet = report.kind.isWet
        evidence.reportCheck = report.mine ? report.check?.line(reportWet: report.kind.isWet) : nil
        copy.nowcastEvidence = evidence
        let minutes = max(0, Int((now.timeIntervalSince(report.time) / 60).rounded()))
        let ago = minutes < 1 ? "just now" : "\(minutes) min ago"
        if report.mine {
            copy.skySource = "your report, \(ago)"
        } else {
            let km = EnvironmentCanadaProvider.distanceKm(report.coordinate, location)
            let away = km < 1 ? "nearby" : "\(WeatherFormat.roughDistance(km)) away"
            copy.skySource = "someone's report \(away), \(ago)"
        }
        // The 15-minute slot holding now follows the report, so Next 2 hours doesn't say "dry"
        // under a "Raining" card (or rain under a "Cloudy" one).
        if let i = copy.minutely.firstIndex(where: { $0.time <= now && $0.time.addingTimeInterval(900) > now }) {
            let s = report.kind.slot
            let old = copy.minutely[i]
            let keep = report.kind.isWet && old.isWet && old.kind == PrecipitationSlot.kind(rain: s.rain, snowfall: s.snow)
            if !keep {
                copy.minutely[i] = PrecipitationSlot(time: old.time, precipitation: s.rain + s.snow * 0.7,
                                                     rain: s.rain, snowfall: s.snow)
            }
        }
        return copy
    }
}

/// Reports made on this phone, kept for an hour. The widget can't read the app's storage (no app
/// group), so it gets the same reports back from the relay.
public enum ConditionReportStore {
    private static let key = "conditionReports"
    static let keep: TimeInterval = 3600

    public static func mine(now: Date = Date()) -> [ConditionReport] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let all = try? JSONDecoder().decode([ConditionReport].self, from: data) else { return [] }
        return all.filter { now.timeIntervalSince($0.time) < keep }
    }

    public static func add(_ r: ConditionReport) {
        save(mine() + [r])
    }

    /// Undo: forgets this phone's reports near `c`, and returns their ids so the relay can drop them.
    @discardableResult
    public static func removeMine(near c: Coordinate) -> [String] {
        let all = mine()
        let gone = all.filter { EnvironmentCanadaProvider.distanceKm($0.coordinate, c) <= ConditionReport.maxKm }
        save(all.filter { r in !gone.contains { $0.id == r.id } })
        return gone.map(\.id)
    }

    /// Keeps the relay's second look on this phone's report.
    public static func setCheck(_ check: ReportCheck?, id: String) {
        save(mine().map { r in
            var r = r
            if r.id == id { r.check = check }
            return r
        })
    }

    private static func save(_ list: [ConditionReport]) {
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// This phone's reports plus the relay's, without counting this phone's twice. When the relay's
    /// copy of this phone's report has a finished second look and this phone's doesn't yet, the
    /// relay's look is kept.
    public static func merged(mine: [ConditionReport], relay: [ConditionReport]) -> [ConditionReport] {
        mine.map { r in
            guard r.check == nil || r.check?.verdict == .pending,
                  let theirs = relay.first(where: { $0.id == r.id })?.check, theirs.verdict != .pending else { return r }
            var r = r
            r.check = theirs
            return r
        } + relay.filter { r in !mine.contains { $0.id == r.id } }
    }
}

/// An id this phone makes once and sends with its reports, so the relay can keep each reporter's
/// track record (it keeps only a short hash of it). Nothing else about the phone is sent.
public enum ReporterID {
    private static let key = "reporterID"
    public static var current: String {
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }
}

/// A report as the relay sends it, in GET /v1/reports and the bundle's reports part.
struct ReportWire: Decodable {
    struct CheckWire: Decodable {
        let miss: String?
        let verdict: String
        let backing: [String]?
        let against: [String]?
    }
    let id: String
    let kind: String
    let t: Double
    let lat: Double
    let lon: Double
    let counts: Bool?
    let doubt: Bool?
    let check: CheckWire?

    var report: ConditionReport? {
        guard let kind = ReportKind(rawValue: kind) else { return nil }
        let c = check.flatMap { w in ReportCheck.Verdict(rawValue: w.verdict).map {
            ReportCheck(miss: w.miss, verdict: $0, backing: w.backing ?? [], against: w.against ?? [],
                        counts: counts ?? true)
        } }
        return ConditionReport(id: id, kind: kind, time: Date(timeIntervalSince1970: t),
                               at: Coordinate(latitude: lat, longitude: lon), mine: false, check: c, doubt: doubt)
    }
}

/// The relay's side: POST /v1/report sends one, GET /v1/reports lists the last hour's within 15 km.
public extension RelayExtrasProvider {
    private struct Wire: Codable {
        let id: String
        let kind: String
        let t: Double
        let lat: Double
        let lon: Double
        let shown: String?
        let by: String?
    }

    enum SendResult: Sendable, Equatable {
        case failed, sent
        /// The relay is looking again at the spot; ask `check(for:near:)` in a few seconds.
        case checking
    }

    func send(_ r: ConditionReport) async -> SendResult {
        var req = URLRequest(url: reportsHost.appendingPathComponent("v1/report"), timeoutInterval: 8)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONEncoder().encode(Wire(id: r.id, kind: r.kind.rawValue, t: r.time.timeIntervalSince1970,
                                                      lat: (r.latitude * 1000).rounded() / 1000,
                                                      lon: (r.longitude * 1000).rounded() / 1000,
                                                      shown: r.shown?.rawValue, by: ReporterID.current))
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return .failed }
        struct Answer: Decodable { let recheck: String? }
        return (try? JSONDecoder().decode(Answer.self, from: data))?.recheck == "pending" ? .checking : .sent
    }

    /// The relay's second look at report `id`, once it's in the relay's list near `c`.
    func check(for id: String, near c: Coordinate) async -> ReportCheck? {
        await reports(near: c).first { $0.id == id }?.check
    }

    /// Undo on the relay too, so a mistaken tap doesn't stay on family phones or in the learner.
    func withdraw(ids: [String]) async {
        for id in ids {
            var req = URLRequest(url: reportsHost.appendingPathComponent("v1/report"), timeoutInterval: 6)
            req.httpMethod = "DELETE"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONEncoder().encode(["id": id])
            _ = try? await URLSession.shared.data(for: req)
        }
    }

    func reports(near c: Coordinate) async -> [ConditionReport] {
        var parts = URLComponents(url: reportsHost.appendingPathComponent("v1/reports"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "lat", value: String(format: "%.3f", c.latitude)),
            URLQueryItem(name: "lon", value: String(format: "%.3f", c.longitude)),
        ]
        struct R: Decodable { let reports: [ReportWire] }
        guard let url = parts.url,
              let (data, resp) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 5)),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(R.self, from: data) else { return [] }
        return decoded.reports.compactMap(\.report)
    }
}

import Foundation

/// Khan Weather's own temperature forecast: a weighted average of several models.
///
/// The weights depend on where you are (BlendRegion): each part of the world has its own set,
/// fitted on hourly readings at its airports (tools/score_regions.py), with a worldwide set for
/// everywhere else. Each row is one forecast day; hours in between are interpolated so the curve
/// doesn't jump. A model with no value for an hour (out of range or out of its area, like HRRR
/// outside North America) is skipped and the others share its weight.
/// The first weights (Pearson and Hamilton only, tools/score_models.py, score_leads.py,
/// score_forward.py) are kept in tools/score_regions.py as the "milton" baseline it scores against.
public enum ModelBlend {

    /// How many hours ahead a live station reading re-weights the models.
    static let liveWeightHours: Double = 6
    /// Added to each model's squared error (°C²) before inverting it. A single reading wobbles by
    /// a degree or so, so a model 0.3° off gets about 1.6× the weight of one 1.5° off, not 5×.
    static let errorSoftening: Double = 2

    /// A local station reading that re-weights the first hours of the blend.
    public struct Anchor: Equatable, Sendable {
        public var temperature: Double
        public var time: Date
        public var isHomeStation: Bool
        public init(temperature: Double, time: Date, isHomeStation: Bool = false) {
            self.temperature = temperature
            self.time = time
            self.isHomeStation = isHomeStation
        }
    }

    /// The weight of `model` at `leadHours` from now, in `region`.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _regional: [String: [WeatherModel: Double]] = [:]
    nonisolated(unsafe) private static var _regionalDay1: [String: [WeatherModel: Double]] = [:]
    nonisolated(unsafe) private static var _regionalDay3: [String: [WeatherModel: Double]] = [:]
    nonisolated(unsafe) private static var _diurnalBias: [String: [Double]] = [:]
    nonisolated(unsafe) private static var _learned: [String: LearnedCorrections] = [:]
    nonisolated(unsafe) private static var _targetElevation: [String: Double] = [:]
    nonisolated(unsafe) private static var _diskLoaded = false

    private struct PersistedState: Codable {
        var regional: [String: [String: Double]] = [:]
        var regionalDay1: [String: [String: Double]] = [:]
        var regionalDay3: [String: [String: Double]] = [:]
        var diurnalBias: [String: [Double]] = [:]
        var learned: [String: LearnedCorrections] = [:]
        var targetElevation: [String: Double] = [:]
    }

    private static var diskCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("model-blend-state.json")
    }

    /// Loads persisted elevation, regional weights, diurnal biases, and learned corrections once on startup
    /// so cold-start `baseForecast` already has the spot's DEM elevation before the relay responds.
    public static func loadCachedState() {
        lock.lock()
        let already = _diskLoaded
        _diskLoaded = true
        lock.unlock()
        guard !already, let url = diskCacheURL, let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data) else { return }
        lock.lock()
        for (k, v) in state.regional where _regional[k] == nil {
            let parsed = parseWeights(v)
            if !parsed.isEmpty { _regional[k] = parsed }
        }
        for (k, v) in state.regionalDay1 where _regionalDay1[k] == nil {
            let parsed = parseWeights(v)
            if !parsed.isEmpty { _regionalDay1[k] = parsed }
        }
        for (k, v) in state.regionalDay3 where _regionalDay3[k] == nil {
            let parsed = parseWeights(v)
            if !parsed.isEmpty { _regionalDay3[k] = parsed }
        }
        for (k, v) in state.diurnalBias where _diurnalBias[k] == nil && v.count == 8 {
            _diurnalBias[k] = v
        }
        for (k, v) in state.learned where _learned[k] == nil {
            _learned[k] = v
        }
        for (k, v) in state.targetElevation where _targetElevation[k] == nil && v.isFinite {
            _targetElevation[k] = v
        }
        lock.unlock()
    }

    /// Persists the current ModelBlend caches to disk asynchronously.
    public static func saveCachedState() {
        guard let url = diskCacheURL else { return }
        func encodeMap(_ m: [String: [WeatherModel: Double]]) -> [String: [String: Double]] {
            m.mapValues { inner in
                Dictionary(uniqueKeysWithValues: inner.compactMap { model, w in
                    modelKeyMap.first(where: { $0.value == model }).map { ($0.key, w) }
                })
            }
        }
        lock.lock()
        let state = PersistedState(
            regional: encodeMap(_regional),
            regionalDay1: encodeMap(_regionalDay1),
            regionalDay3: encodeMap(_regionalDay3),
            diurnalBias: _diurnalBias,
            learned: _learned,
            targetElevation: _targetElevation
        )
        lock.unlock()
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private static let synopticModels: Set<WeatherModel> = [
        .europeAI, .europe, .germany, .canada, .us, .uk,
    ]

    private static let modelKeyMap: [String: WeatherModel] = [
        "europeAI": .europeAI, "europe": .europe, "germany": .germany,
        "canada": .canada, "us": .us, "uk": .uk,
        "canadaHighRes": .canadaHighRes, "usHighRes": .usHighRes,
        "usBlend": .usBlend, "europeHighRes": .europeHighRes,
        "france": .france, "netherlands": .netherlands, "denmark": .denmark,
        "norway": .norway, "japan": .japan, "swiss": .swiss,
        "usAI": .usAI, "china": .china, "japanGlobal": .japanGlobal,
    ]

    static func gridKey(_ coordinate: Coordinate) -> String {
        let lat = Int((coordinate.latitude * 2).rounded())
        let lon = Int((coordinate.longitude * 2).rounded())
        return "\(lat),\(lon)"
    }

    static func spotKey(_ coordinate: Coordinate) -> String {
        let lat = Int((coordinate.latitude * 10).rounded())
        let lon = Int((coordinate.longitude * 10).rounded())
        return "\(lat),\(lon)"
    }

    private static func parseWeights(_ raw: [String: Double]) -> [WeatherModel: Double] {
        var parsed: [WeatherModel: Double] = [:]
        for (k, v) in raw where v > 0 { if let m = modelKeyMap[k] { parsed[m] = v } }
        return parsed
    }

    public static func setRegionalWeights(_ raw: [String: Double],
                                          day1: [String: Double]? = nil,
                                          day3: [String: Double]? = nil,
                                          for coordinate: Coordinate? = nil) {
        let parsed = parseWeights(raw)
        guard !parsed.isEmpty else { return }
        let p1 = day1.map(parseWeights)
        let p3 = day3.map(parseWeights)
        let key = coordinate.map(gridKey) ?? "default"
        lock.lock()
        _regional[key] = parsed
        if let p1, !p1.isEmpty { _regionalDay1[key] = p1 }
        if let p3, !p3.isEmpty { _regionalDay3[key] = p3 }
        lock.unlock()
    }

    /// Registers the true ground elevation (m) for a spot so model-grid DEM offsets can be removed.
    public static func setTargetElevation(_ meters: Double, for coordinate: Coordinate) {
        guard meters.isFinite else { return }
        let key = spotKey(coordinate)
        lock.lock(); _targetElevation[key] = meters; lock.unlock()
    }

    public static func targetElevation(for coordinate: Coordinate) -> Double? {
        lock.lock(); defer { lock.unlock() }
        return _targetElevation[spotKey(coordinate)]
    }

    /// Lapse-rate adjustment (°C) from Open-Meteo's elevation to the spot's. Always 0: Open-Meteo
    /// already downscales every model to its 90 m terrain height at the spot, and scored at 45
    /// airports worldwide (tools/score_precip_type.py, Dec 2025-Jul 2026) its elevation was within
    /// 13 m of each airport's true one, under the 30 m where a correction would start. So a
    /// correction could only add the error of whatever other elevation it was given. Kept (with
    /// `setTargetElevation`) so the relay's elevation can be scored again later.
    static func elevationAdjustment(modelElevation: Double?,
                                    coordinate: Coordinate?,
                                    windSpeed: Double? = nil,
                                    isDay: Bool? = nil) -> Double {
        0
    }

    /// Registers a 3-hour UTC diurnal bias curve (8 bins covering 00..21Z; positive = models run warm).
    public static func setDiurnalBias(_ bias3h: [Double], for coordinate: Coordinate? = nil) {
        guard bias3h.count == 8, bias3h.allSatisfy(\.isFinite) else { return }
        let key = coordinate.map(spotKey) ?? "default"
        lock.lock(); _diurnalBias[key] = bias3h; lock.unlock()
    }

    /// Registers what the relay learned at this place (`RelayExtrasProvider.learned`). A proven
    /// temperature correction takes the place of the relay's diurnal bias for the spot: both are
    /// measured against the same uncorrected blend, so using both would correct twice.
    public static func setLearned(_ learned: LearnedCorrections, for coordinate: Coordinate) {
        lock.lock(); _learned[spotKey(coordinate)] = learned; lock.unlock()
    }

    public static func learned(for coordinate: Coordinate) -> LearnedCorrections? {
        lock.lock(); defer { lock.unlock() }
        return _learned[spotKey(coordinate)]
    }

    /// The learned multiplier on the chance of rain here, 1 when nothing is proven.
    static func learnedPopFactor(for coordinate: Coordinate) -> Double {
        guard let r = learned(for: coordinate)?.rain, r.enabled, let f = r.pop_factor, f.isFinite else { return 1 }
        return min(max(f, 0.5), 1.6)
    }

    /// Bounds on a model's learned weight multiplier (tools/learn/learner.py MODEL_RANGE).
    static let learnedModelRange: ClosedRange<Double> = 0.4...2.5

    /// How much of a model's next-day multiplier applies at `leadHours`; the rest is its days 2-5
    /// one. All next-day to 18 h, all days 2-5 from 30 h (learner.py band_share).
    static func learnedBandShare(leadHours: Double) -> Double {
        max(0, min(1, (30 - leadHours) / 12))
    }

    /// The learned multiplier on `model`'s temperature weight here, from its track record against
    /// this place's stations (LearnedCorrections.Models); 1 when nothing is proven.
    static func learnedModelFactor(_ model: WeatherModel, leadHours: Double, coordinate: Coordinate) -> Double {
        guard let m = learned(for: coordinate)?.models, m.enabled,
              let key = modelKeyMap.first(where: { $0.value == model })?.key else { return 1 }
        func clamp(_ v: Double?) -> Double {
            guard let v, v.isFinite else { return 1 }
            return min(max(v, learnedModelRange.lowerBound), learnedModelRange.upperBound)
        }
        let s = learnedBandShare(leadHours: leadHours)
        return s * clamp(m.short?[key]) + (1 - s) * clamp(m.long?[key])
    }

    /// The share of models calling rain this hour, each counted by how often its rain calls were
    /// right here (LearnedCorrections.Models.rain); nil when nothing is proven or under 3 models.
    /// Fitted on the next 48 hours, so used there only.
    static func learnedWetShare(_ precipitation: [WeatherModel: Double], leadHours: Double,
                                coordinate: Coordinate?) -> Double? {
        guard leadHours <= 48, let coordinate, let m = learned(for: coordinate)?.models,
              m.rain_enabled == true, let factors = m.rain, !factors.isEmpty,
              precipitation.count >= 3 else { return nil }
        var num = 0.0, den = 0.0
        for (model, mm) in precipitation {
            let key = modelKeyMap.first(where: { $0.value == model })?.key
            var f = key.flatMap { factors[$0] } ?? 1
            if !f.isFinite { f = 1 }
            f = min(max(f, learnedModelRange.lowerBound), learnedModelRange.upperBound)
            num += f * (mm >= wetHourMm ? 1 : 0)
            den += f
        }
        return den > 0 ? num / den : nil
    }

    /// An hour counts as clear and calm under this much cloud (%) and wind (km/h): where a valley or
    /// a field can run colder than the models (learner.py CALM_CLOUD, CALM_WIND).
    static let calmCloud: Double = 30
    static let calmWind: Double = 10

    static func isCalm(cloudCover: Double?, windSpeed: Double?) -> Bool? {
        guard let c = cloudCover, let w = windSpeed else { return nil }
        return c < calmCloud && w < calmWind
    }

    static func liveShare(leadHours: Double,
                          observedTemperature: Double?,
                          currentModelTemps: [WeatherModel: Double]?) -> Double {
        guard observedTemperature != nil, let currentModelTemps, !currentModelTemps.isEmpty,
              leadHours >= -1, leadHours <= liveWeightHours else { return 0 }
        return max(0, min(1, 1 - max(leadHours, 0) / liveWeightHours))
    }

    /// Smoothly interpolated local diurnal bias (°C to subtract from model temperatures) at `epoch`,
    /// attenuated under windy/overcast regimes where clear-sky radiative biases wash out. Where this
    /// place has proven calm/other sets, `regimeCloud` (the blend's cloud cover) and `windSpeed` pick
    /// the set for the hour instead, and no attenuation is needed.
    static func diurnalBias(at epoch: Double,
                            leadHours: Double,
                            coordinate: Coordinate? = nil,
                            cloudCover: Double? = nil,
                            windSpeed: Double? = nil,
                            regimeCloud: Double? = nil) -> Double {
        lock.lock()
        let learnedTemp = coordinate.flatMap { _learned[spotKey($0)]?.temperature }
        var learnedBins = learnedTemp?.provenBins
        var regimeChosen = false
        if let sets = learnedTemp?.provenRegimes, let calm = isCalm(cloudCover: regimeCloud, windSpeed: windSpeed) {
            learnedBins = calm ? sets.calm : sets.other
            regimeChosen = true
        }
        let bins = learnedBins ?? coordinate.flatMap { _diurnalBias[spotKey($0)] } ?? _diurnalBias["default"]
        lock.unlock()
        guard let bins, bins.count == 8 else { return 0 }
        let secOfDay = ((epoch.truncatingRemainder(dividingBy: 86400)) + 86400).truncatingRemainder(dividingBy: 86400)
        let pos = (secOfDay / 3600.0 - 1.5) / 3.0
        let lo = Int(floor(pos))
        let frac = pos - Double(lo)
        let i0 = ((lo % 8) + 8) % 8
        let i1 = (i0 + 1) % 8
        let raw = bins[i0] * (1 - frac) + bins[i1] * frac
        let leadScale = leadHours <= 120 ? 1.0 : max(0.6, 1.0 - 0.4 * (leadHours - 120) / 96)
        let windyOrOvercast = (windSpeed ?? 0) >= 22.0 || ((cloudCover ?? 0) >= 85.0 && (windSpeed ?? 0) >= 12.0)
        let regimeScale = windyOrOvercast && !regimeChosen ? 0.5 : 1.0
        return raw * leadScale * regimeScale
    }

    /// The weight from the region's table at `leadHours`: the short-range bands for the next 12
    /// hours (straight lines between their centres, then into day 0 at hour 12), the day rows after.
    static func tablePrior(_ model: WeatherModel, leadHours: Double, region: BlendRegion) -> Double {
        let sr = region.shortRange
        let centres = BlendRegion.shortRangeCentres
        guard sr.count == centres.count, !region.byDay.isEmpty, leadHours < 12 else {
            return interpolatedPrior(model, leadHours: leadHours, byDay: region.byDay)
        }
        let xs = centres + [12]
        let ys = sr.map { $0[model] ?? 0 } + [region.byDay[0][model] ?? 0]
        if leadHours <= xs[0] { return ys[0] }
        for k in 1..<xs.count where leadHours <= xs[k] {
            let f = (leadHours - xs[k - 1]) / (xs[k] - xs[k - 1])
            return ys[k - 1] * (1 - f) + ys[k] * f
        }
        return ys[ys.count - 1]
    }

    private static func interpolatedPrior(_ model: WeatherModel, leadHours: Double, byDay: [[WeatherModel: Double]]) -> Double {
        let x = min(max((leadHours - 12) / 24, 0), Double(byDay.count - 1))
        let i = Int(x), j = min(i + 1, byDay.count - 1), f = x - Double(i)
        return (byDay[i][model] ?? 0) * (1 - f) + (byDay[j][model] ?? 0) * f
    }

    /// `learned`: also apply the model's learned track-record multiplier here (temperatures only:
    /// that's what it was measured on).
    static func weight(_ model: WeatherModel, leadHours: Double, region: BlendRegion = .home,
                       coordinate: Coordinate? = nil, learned: Bool = false) -> Double {
        let w = baseWeight(model, leadHours: leadHours, region: region, coordinate: coordinate)
        guard learned, let coordinate else { return w }
        return w * learnedModelFactor(model, leadHours: leadHours, coordinate: coordinate)
    }

    private static func baseWeight(_ model: WeatherModel, leadHours: Double, region: BlendRegion,
                                   coordinate: Coordinate?) -> Double {
        let byDay = region.byDay
        guard !byDay.isEmpty else { return 1 }
        let prior = tablePrior(model, leadHours: leadHours, region: region)
        let gk = coordinate.map(gridKey)
        lock.lock()
        let regBase = gk.flatMap { _regional[$0] } ?? _regional["default"]
        let regD1 = gk.flatMap { _regionalDay1[$0] } ?? _regionalDay1["default"]
        let regD3 = gk.flatMap { _regionalDay3[$0] } ?? _regionalDay3["default"]
        lock.unlock()
        let regMap: [WeatherModel: Double]?
        if let regD1, let regD3 {
            let t = min(1.0, max(0.0, (leadHours - 24.0) / 48.0))
            var merged: [WeatherModel: Double] = [:]
            for m in Set(regD1.keys).union(regD3.keys) {
                let w1 = regD1[m] ?? (regD3[m] ?? 0)
                let w3 = regD3[m] ?? 0
                let v = w1 * (1 - t) + w3 * t
                if v > 0 { merged[m] = v }
            }
            regMap = merged.isEmpty ? regBase : merged
        } else {
            regMap = regD1 != nil && leadHours <= 36 ? regD1 : regBase
        }
        if let regMap {
            let hasNonSynoptic = regMap.keys.contains { !synopticModels.contains($0) }
            let eligible = hasNonSynoptic ? Set(region.models) : synopticModels.intersection(region.models)
            let regTotal = regMap.reduce(0.0) { acc, kv in
                acc + (eligible.contains(kv.key) ? kv.value : 0)
            }
            if regTotal > 0 {
                if let reg = regMap[model], eligible.contains(model) {
                    return 0.5 * prior + 0.5 * (reg / regTotal)
                }
                return 0.5 * prior
            }
        }
        return prior
    }

    /// Weighted average of the models that have a value; nil if none do. If only models weighted
    /// zero at this range have a value (say only GEM came back today), their plain average is used.
    /// For lead hours 0...6, when a live PWS temperature and current model temperatures are supplied,
    /// combines the static `byDay` prior with an inverse-squared-error weight against the PWS.
    /// Weight multiplier applied to a model flagged as a statistical outlier when >= 4 models are present.
    static let outlierPenalty: Double = 0.1

    public struct AnomalyResult<K: Hashable & Sendable>: Equatable, Sendable {
        public var outliers: Set<K>
        public var median: Double
        public var coreSpread: Double
        public init(outliers: Set<K>, median: Double, coreSpread: Double) {
            self.outliers = outliers
            self.median = median
            self.coreSpread = coreSpread
        }
    }

    private static func sortedMedian(_ sorted: [Double]) -> Double {
        let n = sorted.count
        if n == 0 { return 0 }
        return n % 2 == 1 ? sorted[n / 2] : (sorted[n / 2 - 1] + sorted[n / 2]) * 0.5
    }

    /// Detects per-model temperature anomalies using median + MAD when at least 4 models are present
    /// and at least 3 core models remain outside the outlier set.
    public static func detectAnomalies<K: Hashable>(_ values: [K: Double]) -> AnomalyResult<K> {
        guard !values.isEmpty else { return AnomalyResult(outliers: [], median: 0, coreSpread: 0) }
        let sorted = values.values.sorted()
        let median = sortedMedian(sorted)
        let fullSpread = max(0, sorted.last! - sorted.first!)
        guard values.count >= 4 else {
            return AnomalyResult(outliers: [], median: median, coreSpread: fullSpread)
        }
        let absDevs = values.mapValues { abs($0 - median) }
        let mad = sortedMedian(absDevs.values.sorted())
        let scale = max(mad * 1.4826, 1.0)
        let threshold = max(4.0, 3.0 * scale)
        let candidates = Set(absDevs.filter { $0.value >= threshold }.keys)
        guard !candidates.isEmpty, values.count - candidates.count >= 3 else {
            return AnomalyResult(outliers: [], median: median, coreSpread: fullSpread)
        }
        let core = values.filter { !candidates.contains($0.key) }.values
        let coreSpread = max(0, (core.max() ?? median) - (core.min() ?? median))
        return AnomalyResult(outliers: candidates, median: median, coreSpread: coreSpread)
    }

    /// `learned`: weight models by their proven track record here too (temperatures).
    public static func blend(_ values: [WeatherModel: Double],
                             leadHours: Double,
                             region: BlendRegion = .home,
                             observedTemperature: Double? = nil,
                             currentModelTemps: [WeatherModel: Double]? = nil,
                             coordinate: Coordinate? = nil,
                             learned: Bool = false) -> Double? {
        let present = values.filter { region.models.contains($0.key) }
        guard !present.isEmpty else { return nil }
        let outliers = detectAnomalies(present).outliers

        let liveShare = liveShare(leadHours: leadHours,
                                  observedTemperature: observedTemperature,
                                  currentModelTemps: currentModelTemps)

        var errorWeights: [WeatherModel: Double] = [:]
        if liveShare > 0, let obs = observedTemperature, let currentModelTemps {
            var invTotal = 0.0
            for model in present.keys {
                let priorFloor = max(weight(model, leadHours: leadHours, region: region, coordinate: coordinate,
                                            learned: learned), 0.04)
                if let nowTemp = currentModelTemps[model] {
                    let err = abs(nowTemp - obs)
                    let invSq = priorFloor / (err * err + errorSoftening)
                    errorWeights[model] = invSq
                    invTotal += invSq
                }
            }
            if invTotal > 0 {
                for (m, w) in errorWeights { errorWeights[m] = w / invTotal }
            }
        }

        var sum = 0.0, total = 0.0
        for (model, value) in present {
            let prior = weight(model, leadHours: leadHours, region: region, coordinate: coordinate, learned: learned)
            let baseW: Double
            if liveShare > 0, let dyn = errorWeights[model] {
                baseW = prior * (1 - liveShare) + dyn * liveShare
            } else {
                baseW = prior
            }
            let w = outliers.contains(model) ? baseW * outlierPenalty : baseW
            sum += value * w
            total += w
        }
        if total > 0 { return sum / total }
        return present.values.reduce(0, +) / Double(present.count)
    }

    /// Precipitation & rain/snow skill weights: prioritize high-res & physics NWP over AI/coarse models.
    static func precipitationWeight(_ model: WeatherModel) -> Double {
        switch model {
        case .canadaHighRes, .usBlend, .europeHighRes, .swiss: return 0.18
        case .usHighRes: return 0.16
        case .europe, .japan: return 0.14
        case .germany, .france, .netherlands, .denmark, .norway, .japanGlobal: return 0.12
        case .canada, .china: return 0.10
        case .us, .uk, .bestMatch: return 0.08
        case .europeAI, .usAI: return 0.04
        case .blend: return 0
        }
    }

    /// Weighted ensemble precipitation/snowfall mean across blend models using precipitation weights.
    static func blendedPrecipitation(_ values: [WeatherModel: Double],
                                     leadHours: Double,
                                     region: BlendRegion = .home,
                                     coordinate: Coordinate? = nil) -> Double? {
        let present = values.filter { region.models.contains($0.key) }
        guard present.count >= 3 else { return nil }
        var sum = 0.0, total = 0.0
        for (model, value) in present {
            let w = precipitationWeight(model)
            sum += max(0, value) * w
            total += w
        }
        let mean = total > 0
            ? sum / total
            : present.values.map { max(0, $0) }.reduce(0, +) / Double(present.count)
        guard precipNudgeRegions.contains(region.id) else { return mean }
        let wetValues = present.values.map { max(0.0, $0) }.filter { $0 >= wetHourMm }.sorted(by: >)
        if present.count >= 4, wetValues.count >= 2, mean >= 0.1 {
            let top2Mean = (wetValues[0] + wetValues[1]) * 0.5
            return 0.7 * mean + 0.3 * top2Mean
        }
        return mean
    }

    /// Regions where the hourly rain amount is nudged 30% toward the two wettest models. Scored at
    /// 45 airports worldwide against whether the airport reported precipitation that hour
    /// (tools/score_precip_type.py, Dec 2025-Mar 2026 and Jul 2026, today and tomorrow): there the
    /// blend calls too few wet hours, and the nudge raised the critical success index (CSI) in every
    /// one, e.g. Eastern North America 0.335 to 0.383, Europe 0.372 to 0.404. In the Middle East and
    /// South Asia, Australia/NZ and elsewhere, where the blend already calls too many, it lowered it.
    static let precipNudgeRegions: Set<String> = ["na_east", "na_west", "europe_alps", "europe", "east_asia"]

    // MARK: Daily high and low

    /// Added to the warmest blended hour for the daily high. The real high falls between hours,
    /// and `phaseHighLift` already lifts toward the blended per-model peak; `app-scores.md`
    /// (18 place-evenings against local stations) showed `0.9` on top of `phaseHighLift` left a
    /// `+0.88°` warm bias on tomorrow's high, so `0.3` keeps the between-hour peak without overshooting.
    public static let highAllowance: Double = 0.3
    /// Taken off the coldest blended hour for the low: the real low falls between hours. It was 0.5
    /// (the coldest hourly reading sat 0.37-0.66° above the recorded low at six Ontario stations, and
    /// tools/score_highlow.py found 0.5 best for the blend alone worldwide). The app as shipped (blend
    /// plus learner, Google, MOS and stations) ran colder: on the app forecast log, Dec 12-30 2026,
    /// tools/score_app_fixes.py found tomorrow's low 0.47° below the recorded daily low and tonight's
    /// low 0.67° below the coldest hourly reading. 0.2 cut the error against both (recorded
    /// 1.31° -> 1.27°, hourly 1.18° -> 1.08°), and held on the second half of the month when fitted
    /// on the first. Ontario and Florida lows ran coldest; Oregon, London and Lahore were near zero.
    public static let lowAllowance: Double = 0.2
    /// Regions whose hourly sky (clear / partly cloudy / cloudy) comes from the blend's cloud cover
    /// instead of best-match's weather code. Scored at 70 airports (tools/score_sky.py, Jan/Apr/Jul/Oct
    /// 2026, METAR cloud reports): the blend called the sky class right more often only in South
    /// Asia and the Middle East (64% -> 68%, better at 8 of 9 airports every lead day, Lahore 54% -> 60%).
    /// Everywhere else best-match did as well or better, so it keeps its sky.
    public static let skyBlendRegions: Set<String> = ["sw_asia"]

    /// Ensembles behind the hourly chance of rain (Open-Meteo Ensemble API ids). Each runs its model
    /// 20-50 times with small changes; the share of runs with a wet hour is a direct chance of rain.
    /// tools/score_ensembles.py scored 23 snapshots at 70 airports (Nov 28-Dec 12 2026) against
    /// METAR rain reports: these four scored best (picked on the other regions, each region held
    /// out), and mixing their mean share into the app's hourly chance cut the Brier score 4-7% at
    /// every lead in 6 of 7 regions. Europe got worse at every lead, so it keeps today's chance.
    public static let ensembleChanceModels = ["icon_seamless", "ukmo_global_ensemble_20km", "ecmwf_ifs025", "gem_global"]
    public static let ensembleChanceSkipRegions: Set<String> = ["europe"]
    /// Hours of ensemble data asked for (the scored range).
    public static let ensembleChanceHours = 120

    /// How much of the hourly chance comes from the ensembles at `leadHours` (fitted held out by region).
    public static func ensembleChanceWeight(leadHours: Double) -> Double {
        leadHours < 48 ? 0.7 : leadHours < 72 ? 0.8 : 0.9
    }

    /// The hourly chance with the ensembles' wet share (0-100) mixed in.
    public static func ensembleChance(_ chance: Double?, share: Double, weight: Double) -> Double {
        guard let chance else { return share.rounded() }
        return (weight * share + (1 - weight) * chance).rounded()
    }

    /// The sky for a blended cloud cover (%), with the class edges the scorer used:
    /// under 30 % clear, 30-69 % partly cloudy, 70 % and over cloudy.
    public static func skyCondition(cloudCover c: Double) -> WeatherCondition {
        switch c {
        case ..<15: return .clear
        case ..<30: return .mainlyClear
        case ..<70: return .partlyCloudy
        case ..<88: return .mostlyCloudy
        default: return .overcast
        }
    }

    /// Weight and horizon for blending Google Weather hourly temperatures over the regional NWP blend.
    public static let googleWeight: Double = 0.15
    public static let googleHorizonHours: Double = 48
    /// Distance-tapered weight and horizon for DWD MOSMIX calibrated WMO station forecasts (< 25 km).
    public static let mosmixWeight: Double = 0.12
    public static let mosmixHorizonHours: Double = 72

    // MARK: Rain or snow

    /// A model hour counts as wet for its rain-or-snow call from this much (mm).
    static let typeWetMm: Double = 0.05

    /// Rain or snow this hour, from the blend's models: snow when at least half of the wet
    /// models call snow (a model calls snow when its snowfall, as water at cm × 0.7, is at least
    /// half its precipitation); with no wet model, snow at or below 1 °C. A blend at 3° or warmer
    /// is always rain and at -2° or colder always snow.
    ///
    /// Scored against what the Toronto Pearson and Hamilton airport observers reported in about
    /// 2,000 rain and snow hours (Nov 2025-Apr 2026, tools/score_ptype.py), this was right 97% of
    /// the time today and 95% two days out, against 95% and 90% for Open-Meteo's single
    /// best-match model, which the app used before.
    /// Stull (2011) wet-bulb temperature (°C) from air temperature and relative humidity (%).
    public static func wetBulbCelsius(temperature t: Double, humidity rh: Double?) -> Double {
        guard let rh, rh.isFinite, t.isFinite else { return t }
        let clamped = min(100.0, max(1.0, rh))
        return t * atan(0.151977 * sqrt(clamped + 8.313659))
            + atan(t + clamped)
            - atan(clamped - 1.676331)
            + 0.00391838 * pow(clamped, 1.5) * atan(0.023101 * clamped)
            - 4.686035
    }

    /// Stull (2011) wet-bulb temperature (°C) from air temperature and dew point.
    static func wetBulbCelsius(temperature t: Double, dewPoint td: Double?) -> Double {
        guard let td, td.isFinite, t.isFinite else { return t }
        let a = 17.625, b = 243.04
        let rh = min(100.0, max(1.0, 100.0 * exp(a * td / (b + td) - a * t / (b + t))))
        return wetBulbCelsius(temperature: t, humidity: rh)
    }

    /// The wet-bulb temperature at or above which it's rain, and at or below which it's snow,
    /// whatever the models say; in between the wet models vote. Scored at 45 airports worldwide on
    /// 21,000 hours an airport reported rain or snow (tools/score_precip_type.py): wet-bulb with
    /// +1.5/-1.5 was right 97.8% of the time today and 97.1% tomorrow, against 97.6% and 96.8% for
    /// the air temperature with +3/-2 used before, and 97.6% / 96.8% for wet-bulb with +3/-2.
    static let phaseRainAbove: Double = 1.5
    static let phaseSnowBelow: Double = -1.5

    /// Weighted snow share among wet models (0...1), or nil when no model is wet.
    static func precipitationSnowShare(temperature: Double,
                                       precipitation: [WeatherModel: Double],
                                       snowfall: [WeatherModel: Double],
                                       dewPoint: Double? = nil) -> Double? {
        let effectiveT = wetBulbCelsius(temperature: temperature, dewPoint: dewPoint)
        if effectiveT >= phaseRainAbove { return 0 }
        if effectiveT <= phaseSnowBelow { return 1 }
        var wetWeight = 0.0, snowWeight = 0.0
        for (m, p) in precipitation where p >= typeWetMm {
            guard let s = snowfall[m] else { continue }
            let w = max(0.01, precipitationWeight(m))
            wetWeight += w
            if s / 0.7 >= 0.5 * p { snowWeight += w }
        }
        guard wetWeight > 0 else { return nil }
        return snowWeight / wetWeight
    }

    public static func precipitationType(temperature: Double,
                                         precipitation: [WeatherModel: Double],
                                         snowfall: [WeatherModel: Double],
                                         dewPoint: Double? = nil) -> PrecipitationKind {
        let effectiveT = wetBulbCelsius(temperature: temperature, dewPoint: dewPoint)
        if effectiveT >= phaseRainAbove { return .rain }
        if effectiveT <= phaseSnowBelow { return .snow }
        if let share = precipitationSnowShare(temperature: temperature, precipitation: precipitation,
                                              snowfall: snowfall, dewPoint: dewPoint) {
            if share >= 0.7 { return .snow }
            if share <= 0.3 { return .rain }
            return .mixed
        }
        return effectiveT <= 1 ? .snow : .rain
    }

    // MARK: Chance of rain

    /// A model hour counts as wet from this much precipitation (mm).
    static let wetHourMm: Double = 0.2
    /// A model day counts as wet from this much (mm), as at ECCC's "measurable" day.
    static let wetDayMm: Double = 0.5
    /// Fewest models for their share to count.
    static let minModelsForChance = 4

    /// Open-Meteo's hourly chance averaged with the share of blend models that are wet that hour.
    ///
    /// Scored over Nov 2025-Oct 2026 against the hourly gauges at Hamilton RBG and Guelph
    /// (tools/score_precip.py, 17,000 hours per lead day), the half-and-half mix had a lower
    /// Brier score than Open-Meteo's chance at every lead: 4% better today, 12% on days 3-4.
    /// `learnedShare` (0...1, `learnedWetShare`) takes the place of the plain share where proven.
    public static func hourlyChance(openMeteo: Double?, wet: Int, of count: Int, learnedShare: Double? = nil) -> Double? {
        guard count >= minModelsForChance else { return openMeteo }
        let share = 100 * (learnedShare ?? Double(wet) / Double(count))
        guard let openMeteo else { return share.rounded() }
        return (0.5 * openMeteo + 0.5 * share).rounded()
    }

    /// Open-Meteo's chance for the day mixed with the share of models whose day total is wet.
    ///
    /// Scored on 1,445 days at five ECCC stations around Milton (tools/score_precip.py), Open-Meteo's
    /// daily chance runs far too low (days it gave 20-30% were wet half the time). Mixing in the
    /// models' share cut the Brier score by about 30% today and tomorrow (best with 3/4 share) and
    /// 15-20% on days 3-6 (best half and half).
    /// How far the models' values (each model's own high, say) reach below and above their middle
    /// one, leaving out the single highest and lowest when there are 6 or more (one outlier model
    /// shouldn't make every day look unsure). nil with fewer than 4 models.
    public static func likelySpread(_ values: [Double]) -> (down: Double, up: Double)? {
        guard values.count >= 4 else { return nil }
        let v = values.sorted()
        let mid = v.count % 2 == 1 ? v[v.count / 2] : (v[v.count / 2 - 1] + v[v.count / 2]) / 2
        let kept = v.count >= 6 ? Array(v.dropFirst().dropLast()) : v
        return (max(0, mid - kept.first!), max(0, kept.last! - mid))
    }

    /// The likely snow (cm) for a day the app shows `snowCm` on, from each model's total water
    /// (mm) over the same hours, `precipitationMm` being the blend's: each model's total turned
    /// into snow at the day's own snow-to-water ratio, the outermost two dropped when there are 6
    /// or more. nil under 1 cm, with fewer than 4 models, or when the ends round to within 2 cm.
    public static func likelySnow(snowCm: Double, precipitationMm: Double,
                                  modelTotalsMm: [Double]) -> (lo: Double, hi: Double)? {
        guard snowCm >= 1, precipitationMm > 0, modelTotalsMm.count >= 4 else { return nil }
        let ratio = snowCm / precipitationMm
        let v = modelTotalsMm.map { $0 * ratio }.sorted()
        let kept = v.count >= 6 ? Array(v.dropFirst().dropLast()) : v
        let lo = min(snowCm, kept.first!), hi = max(snowCm, kept.last!)
        guard Int(hi.rounded()) - max(0, Int(lo.rounded())) >= 2 else { return nil }
        return (max(0, lo), hi)
    }

    public static func dailyChance(openMeteo: Double?, wet: Int, of count: Int, dayIndex: Int) -> Double? {
        guard count >= minModelsForChance else { return openMeteo }
        let share = 100 * Double(wet) / Double(count)
        guard let openMeteo else { return share.rounded() }
        let w = dayIndex <= 1 ? 0.75 : 0.5
        return ((1 - w) * openMeteo + w * share).rounded()
    }
}

/// What the relay learned about the forecast at one place (GET /v1/learned, tools/learn/learner.py):
/// the blend's own error there, by 3-hour block of the day, and how often it really rains when the
/// chance says it might. A correction is `enabled` only once it has beaten the plain forecast on the
/// last 14 days, each day corrected with what was known before it.
public struct LearnedCorrections: Codable, Equatable, Sendable {
    public struct Temperature: Codable, Equatable, Sendable {
        public var enabled: Bool
        /// °C to subtract, 8 blocks of 3 hours from 00 UTC (positive = forecast runs warm here).
        public var bias_3h: [Double]?
        public var mae_raw: Double?
        public var mae_learned: Double?
        public var checked_days: Int?
        public var truth: String?

        /// Calm, clear hours' own set and the other hours' set, used instead of `bias_3h` when proven.
        public var calm_enabled: Bool?
        public var bias_3h_calm: [Double]?
        public var bias_3h_other: [Double]?
        public var mae_single: Double?
        public var mae_calm_split: Double?

        var provenBins: [Double]? {
            guard enabled, let b = bias_3h, Self.valid(b) else { return nil }
            return b
        }

        var provenRegimes: (calm: [Double], other: [Double])? {
            guard enabled, calm_enabled == true, let c = bias_3h_calm, let o = bias_3h_other,
                  Self.valid(c), Self.valid(o) else { return nil }
            return (c, o)
        }

        static func valid(_ b: [Double]) -> Bool { b.count == 8 && b.allSatisfy { $0.isFinite && abs($0) <= 3 } }
    }
    /// Each model's track record here: multipliers on its temperature weight for the next day
    /// (`short`) and days 2-5 (`long`), and on its vote in the share of models calling rain (`rain`),
    /// keyed by the blend's model names ("canadaHighRes", ...). Used only when `enabled` / `rain_enabled`.
    public struct Models: Codable, Equatable, Sendable {
        public var enabled: Bool
        public var short: [String: Double]?
        public var long: [String: Double]?
        public var mae_raw: Double?
        public var mae_learned: Double?
        public var rain_enabled: Bool?
        public var rain: [String: Double]?
        public var brier_raw: Double?
        public var brier_learned: Double?

        public init(enabled: Bool, short: [String: Double]? = nil, long: [String: Double]? = nil,
                    mae_raw: Double? = nil, mae_learned: Double? = nil, rain_enabled: Bool? = nil,
                    rain: [String: Double]? = nil) {
            self.enabled = enabled; self.short = short; self.long = long
            self.mae_raw = mae_raw; self.mae_learned = mae_learned
            self.rain_enabled = rain_enabled; self.rain = rain
        }
    }
    public struct Rain: Codable, Equatable, Sendable {
        public struct Timing: Codable, Equatable, Sendable {
            public var best_shift_h: Int?
            public var note: String?
        }
        public var enabled: Bool
        public var pop_factor: Double?
        public var brier_raw: Double?
        public var brier_learned: Double?
        public var wet_hours: Int?
        public var timing: Timing?
        public var truth: String?
    }
    public var status: String?
    public var days: Int?
    public var temperature: Temperature?
    public var rain: Rain?
    public var models: Models?

    public init(status: String? = nil, days: Int? = nil, temperature: Temperature? = nil, rain: Rain? = nil,
                models: Models? = nil) {
        self.status = status; self.days = days; self.temperature = temperature; self.rain = rain
        self.models = models
    }

    /// One or two plain sentences for the compare screen, e.g. "Learned here over 21 days: forecasts
    /// ran warm overnight, now corrected (checked error 1.4° → 1.1°)."
    public var summary: String {
        let d = days ?? 0
        var parts: [String] = []
        if let t = temperature, t.enabled, let raw = t.mae_raw, let new = t.mae_learned, let bins = t.bias_3h {
            let worst = bins.max { abs($0) < abs($1) } ?? 0
            let way = worst > 0 ? "warm" : "cold"
            let k = UnitSettings.current.temperature == .fahrenheit ? 1.8 : 1.0   // a difference, not a reading
            parts.append(String(format: "temperatures here ran up to %.1f° %@ at some hours, now corrected (checked error %.1f° → %.1f°)",
                                abs(worst) * k, way, raw * k, new * k))
        }
        if let t = temperature, t.provenRegimes != nil {
            parts.append("clear, calm nights get their own correction")
        }
        if let m = models, m.enabled, let raw = m.mae_raw, let new = m.mae_learned {
            let k = UnitSettings.current.temperature == .fahrenheit ? 1.8 : 1.0
            parts.append(String(format: "models that have been closer here count for more (checked error %.1f° → %.1f°)",
                                raw * k, new * k))
        }
        if let m = models, m.rain_enabled == true {
            parts.append("models whose rain calls were right here more often count for more in the chance of rain")
        }
        if let r = rain, r.enabled, let f = r.pop_factor {
            parts.append(f < 1 ? "rain came less often than the chance said, so chances here are scaled down"
                               : "rain came more often than the chance said, so chances here are scaled up")
        }
        if let shift = rain?.timing?.best_shift_h, shift != 0 {
            let dir = shift > 0 ? "later" : "earlier"
            parts.append("rain here tends to arrive ~\(abs(shift)) h \(dir) than forecast")
        }
        if parts.isEmpty {
            return d < 10 ? "Learning this place: \(d) of 10 days so far. Nothing is corrected until it proves itself."
                          : "Checked over \(d) days here: no correction has proven itself yet, so the forecast is left as is."
        }
        return "Learned here over \(d) days: " + parts.joined(separator: "; ") + "."
    }
}

extension WeatherCondition {
    /// A plain sky (no rain, snow, fog or storm), which `ModelBlend.skyCondition` may restate.
    var isDrySky: Bool {
        switch self {
        case .clear, .mainlyClear, .partlyCloudy, .mostlyCloudy, .overcast: return true
        default: return false
        }
    }
}

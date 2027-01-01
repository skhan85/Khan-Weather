import SwiftUI
import WeatherCore

/// Best 2-hour daytime windows for Run/Bike, Walk, and Patio from `ActivityWindows`.
struct ActivityWindowsView: View {
    let windows: [ActivityWindow]
    let timeZone: TimeZone
    var onSelect: (ActivityWindow) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 8) {
            ForEach(windows) { w in
                Button {
                    onSelect(w)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Text(w.kind.label)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer(minLength: 2)
                            Text(w.rating.label)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(ratingColor(w.rating))
                        }
                        Text("\(TimeText.hour(w.start, timeZone))–\(TimeText.hour(w.end, timeZone))")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text(w.note)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func ratingColor(_ rating: ActivityRating) -> Color {
        switch rating {
        case .great: return .green
        case .fair: return .yellow
        case .poor: return .orange
        }
    }
}

struct ActivityWindowsDetailSheet: View {
    @State var selectedKind: ActivityKind
    let windows: [ActivityWindow]
    let forecast: Forecast
    let airQuality: AirQuality?
    @Environment(\.dismiss) private var dismiss

    private var activeWindow: ActivityWindow? {
        windows.first { $0.kind == selectedKind } ?? windows.first
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Activity", selection: $selectedKind) {
                        ForEach(ActivityKind.allCases, id: \.self) { kind in
                            Text(kind.label).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    if let w = activeWindow {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(TimeText.hour(w.start, forecast.timeZone))–\(TimeText.hour(w.end, forecast.timeZone))")
                                    .font(.title3.weight(.bold))
                                Text(w.note)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(w.rating.label)
                                    .font(.headline.weight(.bold))
                                    .foregroundStyle(ratingColor(w.rating))
                                Text("\(w.score)/100")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section("How it's rated") {
                    Text("Each daytime hour (6 am–10 pm) starts at 100 and subtracts penalties for rain/snow, wind gusts, feels-like temperature, high UV, and air quality.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("Great: 75–100  ·  Fair: 45–74  ·  Poor: 0–44")
                        .font(.footnote.weight(.semibold))
                }

                Section("Hourly breakdown") {
                    let hours = forecast.hoursStartingNow(count: 16)
                    ForEach(hours) { h in
                        let scored = ActivityWindows.scoreHour(h, kind: selectedKind, airQuality: airQuality)
                        let r = ActivityWindows.rating(for: scored.score)
                        HStack {
                            Text(TimeText.hour(h.time, forecast.timeZone))
                                .font(.subheadline.weight(.semibold))
                                .frame(width: 54, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Feels \(WeatherFormat.temperature(h.feelsLike ?? h.temperature)) · Wind \(WeatherFormat.wind(h.windGusts ?? h.windSpeed ?? 0))")
                                    .font(.caption)
                                if let reason = scored.reason {
                                    Text(reason)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text("\(r.label) (\(scored.score))")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ratingColor(r))
                        }
                    }
                }
            }
            .navigationTitle("Best windows")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func ratingColor(_ rating: ActivityRating) -> Color {
        switch rating {
        case .great: return .green
        case .fair: return .yellow
        case .poor: return .orange
        }
    }
}

/// Morning, afternoon, evening and overnight: icon, temperature, feels-like and chance of rain.
/// Built from the same hours as the hourly curve (`Forecast.dayParts`).
struct DayPartsView: View {
    let parts: [DayPart]

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            ForEach(parts) { part in
                VStack(spacing: 4) {
                    Text(part.kind.label)
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    IconBadge(condition: part.condition, isDay: part.isDay, size: 38)
                    Text(WeatherFormat.temperature(part.temperature))
                        .font(.title2.weight(.bold))
                    if let feels = part.feelsLike {
                        Text("Feels \(WeatherFormat.temperature(feels))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    PrecipChance(probability: part.precipitationProbability, kind: part.precipitationKind,
                                 font: .caption2.weight(.semibold), showsIcon: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityElement(children: .combine)
            }
        }
        .foregroundStyle(.white)
        .padding(.vertical, 4)
    }
}

/// The sun's path from sunrise to sunset, with the sun where it is now.
struct SunArcView: View {
    let sunrise: Date
    let sunset: Date
    let timeZone: TimeZone
    /// Fixed time for previews; nil follows the clock.
    var now: Date? = nil

    var body: some View {
        if let now {
            content(now)
        } else {
            TimelineView(.periodic(from: .now, by: 60)) { context in content(context.date) }
        }
    }

    private func progress(_ date: Date) -> Double {
        let span = sunset.timeIntervalSince(sunrise)
        guard span > 0 else { return 0 }
        return min(max(date.timeIntervalSince(sunrise) / span, 0), 1)
    }

    private func caption(_ date: Date) -> String {
        if date < sunrise { return "Sunrise in \(Self.duration(sunrise.timeIntervalSince(date)))" }
        if date < sunset { return "Sunset in \(Self.duration(sunset.timeIntervalSince(date)))" }
        return "The sun has set"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let mins = max(Int(seconds / 60), 1)
        if mins < 60 { return "\(mins) min" }
        return mins % 60 == 0 ? "\(mins / 60) hr" : "\(mins / 60) hr \(mins % 60) min"
    }

    private func content(_ date: Date) -> some View {
        let t = progress(date)
        let up = date >= sunrise && date < sunset
        return VStack(spacing: 6) {
            Canvas { ctx, size in
                let base = size.height - 8
                let w = size.width - 24
                let h = base - 14
                func point(_ p: Double) -> CGPoint {
                    CGPoint(x: 12 + p * w, y: base - sin(p * .pi) * h)
                }
                var arc = Path()
                arc.move(to: point(0))
                for i in 1...60 { arc.addLine(to: point(Double(i) / 60)) }
                ctx.stroke(arc, with: .color(.white.opacity(0.45)),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [3, 5]))
                if t > 0 {
                    var done = Path()
                    done.move(to: point(0))
                    let steps = max(Int(t * 60), 1)
                    for i in 1...steps { done.addLine(to: point(t * Double(i) / Double(steps))) }
                    ctx.stroke(done, with: .color(Brand.gold), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                }
                var horizon = Path()
                horizon.move(to: CGPoint(x: 0, y: base))
                horizon.addLine(to: CGPoint(x: size.width, y: base))
                ctx.stroke(horizon, with: .color(.white.opacity(0.5)), lineWidth: 1)
                let sun = point(t)
                let r: CGFloat = 9
                let disc = Path(ellipseIn: CGRect(x: sun.x - r, y: sun.y - r, width: 2 * r, height: 2 * r))
                if up {
                    ctx.fill(Path(ellipseIn: CGRect(x: sun.x - 2 * r, y: sun.y - 2 * r, width: 4 * r, height: 4 * r)),
                             with: .color(Brand.gold.opacity(0.25)))
                    ctx.fill(disc, with: .color(Brand.gold))
                } else {
                    ctx.fill(disc, with: .color(.white.opacity(0.35)))
                }
            }
            .frame(height: 86)
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Label("Sunrise", systemImage: "sunrise.fill")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white.opacity(0.82))
                    Text(TimeText.time(sunrise, timeZone)).font(.body.weight(.semibold))
                }
                Spacer(minLength: 6)
                Text(caption(date))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Brand.gold)
                    .multilineTextAlignment(.center)
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 1) {
                    Label("Sunset", systemImage: "sunset.fill")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white.opacity(0.82))
                    Text(TimeText.time(sunset, timeZone)).font(.body.weight(.semibold))
                }
            }
        }
        .foregroundStyle(.white)
        .padding(10)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Next two hours in 15-minute bars, under the same "Rain starting in about 20 min" line the
/// Now card and the notification use (both read `Forecast.nowcastSlots`).
struct NextTwoHoursView: View {
    /// nil when it stays dry; `dryText` then has the line.
    let nowcast: Nowcast?
    let slots: [PrecipitationSlot]
    var dryText: String? = nil
    /// What radar, the models, stations and reports each say.
    var chips: [NowcastChip] = []
    /// The lists behind the Models and Stations boxes, opened with a tap.
    var modelList: NowcastSourceList? = nil
    var stationList: NowcastSourceList? = nil
    var timeZone: TimeZone = .current
    /// Fixed time for previews.
    var now: Date = Date()
    @State private var openList: NowcastSourceList?

    private func list(for source: NowcastChip.Source) -> NowcastSourceList? {
        switch source {
        case .models: return modelList
        case .stations: return stationList
        default: return nil
        }
    }

    private var headline: String { nowcast?.text ?? dryText ?? "Dry for at least the next 2 hours" }

    /// The clock time of the change: "Dry until about 10:45 am", "Ends around 11:10 am".
    private var clockLine: String? {
        guard let nowcast, let m = nowcast.minutesUntilChange else { return nil }
        let t = TimeText.time(now.addingTimeInterval(Double(m) * 60), timeZone)
        switch nowcast.change {
        case .starting: return "Dry until about \(t)"
        case .stopping:
            // A dry break with more to come: "Dry from about 6:15 PM to 7:15 PM".
            if let back = nowcast.resumesInMinutes {
                return "Dry from about \(t) to \(TimeText.time(now.addingTimeInterval(Double(back) * 60), timeZone))"
            }
            return "\(nowcast.kind.noun) ends around \(t), then dry"
        case .heavier: return "Heavier rain from about \(t)"
        case .continuing, .now: return nil
        }
    }

    /// mm per 15 minutes at which a bar is full height (about 4 mm/h, heavy rain).
    private static let full = 1.0

    private func height(_ s: PrecipitationSlot) -> CGFloat {
        guard s.isWet else { return 3 }
        let amount = max(s.precipitation, s.snowfall)
        // Square root so drizzle still shows and a downpour doesn't flatten everything else.
        return 10 + 50 * CGFloat(min(sqrt(amount / Self.full), 1))
    }

    private func color(_ s: PrecipitationSlot) -> Color {
        guard s.isWet else { return .white.opacity(0.3) }
        switch s.kind {
        case .snow: return .white
        case .mixed: return Color(red: 0.78, green: 0.72, blue: 1)
        case .rain: return Color(red: 0.45, green: 0.75, blue: 1)
        }
    }

    @State private var expanded = false

    /// Dry, and every source that has a say agrees: one tappable line instead of the boxes, so the
    /// card doesn't fill the first screen just to say "Dry" (Saad, 2026-12-27).
    private var compact: Bool { nowcast == nil && chips.allSatisfy(\.agrees) && !expanded }

    private var agreeText: String {
        switch chips.count {
        case 0: return ""
        case 1: return "\(chips[0].source.rawValue) agrees"
        case 2: return "\(chips[0].source.rawValue) and \(chips[1].source.rawValue.lowercased()) agree"
        default: return "All \(chips.count) sources agree"
        }
    }

    var body: some View {
        if compact {
            compactLine
        } else {
            fullCard
        }
    }

    private var compactLine: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { expanded = true }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Brand.gold)
                VStack(alignment: .leading, spacing: 1) {
                    Text(headline)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    if !agreeText.isEmpty {
                        Text(agreeText)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                Spacer(minLength: 4)
                if !chips.isEmpty {
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .foregroundStyle(.white)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(chips.isEmpty)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([headline, agreeText] + chips.map { "\($0.source.rawValue): \($0.value)" }).joined(separator: ". "))
        .accessibilityHint(chips.isEmpty ? "" : "Shows what each source says")
    }

    private var fullCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline).font(.headline)
                    if let clockLine {
                        Text(clockLine)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }
            } icon: {
                let symbol = nowcast == nil ? "checkmark.circle.fill" : nowcast?.kind == .snow ? "cloud.snow.fill"
                    : nowcast?.kind == .mixed ? "cloud.sleet.fill" : "cloud.rain.fill"
                Image(systemName: symbol)
                    .foregroundStyle(Brand.gold)
            }
            if !chips.isEmpty {
                SourceChips(chips: chips, opens: { list(for: $0) != nil }) { openList = list(for: $0) }
            }
            if nowcast != nil { bars }
        }
        .foregroundStyle(.white)
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([headline, clockLine].compactMap { $0 } + chips.map { "\($0.source.rawValue): \($0.value)" }).joined(separator: ". "))
        .accessibilityActions {
            if let modelList { Button("Show each model") { openList = modelList } }
            if let stationList { Button("Show each station") { openList = stationList } }
        }
        .sheet(item: $openList) { NowcastSourceSheet(list: $0) }
    }

    @ViewBuilder private var bars: some View {
            let midTime = slots.count > 4 ? slots[slots.count / 2].time : Date().addingTimeInterval(3600)
            let endTime = slots.last?.time.addingTimeInterval(900) ?? Date().addingTimeInterval(7200)
            let tickLabel: (Date) -> String = { d in
                let f = DateFormatter()
                f.timeZone = TimeZone.current
                f.locale = Locale(identifier: "en_US_POSIX")
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = TimeZone.current
                f.dateFormat = cal.component(.minute, from: d) == 0 ? "h a" : "h:mm a"
                return f.string(from: d).lowercased()
            }
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .trailing, spacing: 0) {
                    Text("Heavy")
                    Spacer()
                    Text("Moderate")
                    Spacer()
                    Text("Light")
                    Spacer().frame(height: 12)
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.62))
                .frame(width: 48, height: 92)

                ZStack(alignment: .bottom) {
                    VStack(spacing: 0) {
                        Rectangle().fill(.white.opacity(0.14)).frame(height: 0.75)
                        Spacer()
                        Rectangle().fill(.white.opacity(0.14)).frame(height: 0.75)
                        Spacer()
                        Rectangle().fill(.white.opacity(0.14)).frame(height: 0.75)
                        Spacer()
                        Rectangle().fill(.white.opacity(0.24)).frame(height: 1)
                    }
                    .frame(height: 92)

                    HStack(alignment: .bottom, spacing: 5) {
                        ForEach(slots, id: \.time) { s in
                            let h: CGFloat = s.isWet
                                ? 14 + 74 * CGFloat(s.intensity)
                                : 3
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(color(s))
                                .frame(maxWidth: .infinity)
                                .frame(height: h)
                        }
                    }
                    .frame(height: 92, alignment: .bottom)
                }
            }
            HStack {
                Text("Now")
                Spacer()
                Text(tickLabel(midTime))
                Spacer()
                Text(tickLabel(endTime))
            }
            .padding(.leading, 56)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white.opacity(0.84))
            HStack(spacing: 14) {
                HStack(spacing: 5) {
                    Capsule().fill(Color(red: 0.45, green: 0.75, blue: 1.0)).frame(width: 14, height: 6)
                    Text("Rain")
                }
                HStack(spacing: 5) {
                    Capsule().fill(.white).frame(width: 14, height: 6)
                    Text("Snow")
                }
                HStack(spacing: 5) {
                    Capsule().fill(Color(red: 0.78, green: 0.72, blue: 1.0)).frame(width: 14, height: 6)
                    Text("Mixed")
                }
            }
            .padding(.leading, 56)
            .padding(.top, 2)
            .font(.caption2)
            .foregroundStyle(.white.opacity(0.75))
    }
}

/// Small boxes under Next 2 hours: what radar, the models, stations and family reports each say.
/// A gold dot marks the ones that agree with the line above; the others are dimmed.
struct SourceChips: View {
    let chips: [NowcastChip]
    /// Whether a box has a list behind it (Models, Stations); those get a chevron and open on tap.
    var opens: (NowcastChip.Source) -> Bool = { _ in false }
    var onTap: (NowcastChip.Source) -> Void = { _ in }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8, alignment: .top)], alignment: .leading, spacing: 8) {
            ForEach(chips) { chip in
                if opens(chip.source) {
                    Button { onTap(chip.source) } label: { box(chip, chevron: true) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(chip.source.rawValue): \(chip.value)")
                        .accessibilityHint("Shows each \(chip.source == .models ? "model" : "station")")
                } else {
                    box(chip, chevron: false)
                        .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func box(_ chip: NowcastChip, chevron: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Circle()
                    .fill(chip.agrees ? Brand.gold : Color.white.opacity(0.35))
                    .frame(width: 6, height: 6)
                Text(chip.source.rawValue)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.75))
                if chevron {
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            Text(chip.value)
                .font(.subheadline.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if let detail = chip.detail {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Color.white.opacity(chip.agrees ? 0.10 : 0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(chip.agrees ? Brand.gold.opacity(0.45) : Color.white.opacity(0.12), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .opacity(chip.agrees ? 1 : 0.8)
    }
}

/// The list behind the Models or Stations box: each model's call for the next 2 hours, or each
/// rain gauge and station report, with the ones that differ or don't count marked.
struct NowcastSourceSheet: View {
    let list: NowcastSourceList
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(list.summary)
                        .font(.headline)
                    VStack(spacing: 0) {
                        ForEach(Array(list.rows.enumerated()), id: \.element.id) { index, row in
                            if index > 0 { Divider().overlay(Color.white.opacity(0.12)) }
                            rowView(row)
                        }
                    }
                    .padding(.horizontal, 12)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    if let footnote = list.footnote {
                        Text(footnote)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                .padding(16)
            }
            .foregroundStyle(.white)
            .background(Color(red: 0.06, green: 0.08, blue: 0.13).ignoresSafeArea())
            .navigationTitle(list.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .environment(\.colorScheme, .dark)
        .presentationDetents([.medium, .large])
    }

    private func rowView(_ row: NowcastSourceRow) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(row.agrees ? Brand.gold : Color.white.opacity(0.35))
                .frame(width: 7, height: 7)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(row.title)
                        .font(.body.weight(.semibold))
                    Spacer(minLength: 8)
                    Text(row.value)
                        .font(.body.weight(.bold))
                        .foregroundStyle(row.wet ? Color(red: 0.55, green: 0.8, blue: 1) : .white)
                        .multilineTextAlignment(.trailing)
                }
                if let detail = row.detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.75))
                }
                if let note = row.note {
                    Text(note)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(row.counted ? Brand.gold.opacity(0.9) : .white.opacity(0.6))
                }
            }
        }
        .padding(.vertical, 10)
        .opacity(row.counted ? 1 : 0.6)
        .accessibilityElement(children: .combine)
    }
}

/// Tonight's moon under the sun arc: phase icon, name, how much is lit and the next full moon.
struct MoonRow: View {
    let date: Date
    let timeZone: TimeZone

    var body: some View {
        let moon = MoonPhase(date: date)
        let full = moon.nextFullMoon(after: date)
        HStack(spacing: 10) {
            Image(systemName: moon.symbolName)
                .font(.title2)
                .foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 1) {
                Text(moon.name).font(.body.weight(.semibold))
                Text("\(Int((moon.illumination * 100).rounded()))% lit")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.82))
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text("Full moon").font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.82))
                Text(full.formatted(Date.FormatStyle(timeZone: timeZone).weekday(.abbreviated).month(.abbreviated).day()))
                    .font(.body.weight(.semibold))
            }
        }
        .foregroundStyle(.white)
        .padding(10)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}


// MARK: - Weekend Forecast Screen (Weather Network style)

struct WeekendView: View {
    let forecast: Forecast
    @State private var tab: Int = 0
    @State private var expandedDayID: Date? = nil

    private struct PartSummary: Identifiable {
        let id: String
        let label: String
        let condition: WeatherCondition
        let isDay: Bool
        let temp: Double
        let feelsLike: Double
        let pop: Double
        let precipMm: Double
        let isSnow: Bool
    }

    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = forecast.timeZone
        return c
    }

    /// Groups Fri (6), Sat (7), Sun (1) into [thisWeekend, nextWeekend].
    private var weekends: [[DailyForecast]] {
        let days = forecast.displayDaily()
        var buckets: [[DailyForecast]] = []
        var current: [DailyForecast] = []
        for d in days {
            let wd = cal.component(.weekday, from: d.date)
            if wd == 6 || wd == 7 || wd == 1 {
                if wd == 6 && !current.isEmpty {
                    buckets.append(current)
                    current = []
                }
                current.append(d)
                if wd == 1 {
                    buckets.append(current)
                    current = []
                }
            } else if !current.isEmpty {
                buckets.append(current)
                current = []
            }
        }
        if !current.isEmpty { buckets.append(current) }
        return buckets
    }

    private var activeDays: [DailyForecast] {
        guard !weekends.isEmpty else { return [] }
        return tab < weekends.count ? weekends[tab] : []
    }

    private func dayName(_ date: Date) -> String {
        let f = DateFormatter()
        f.timeZone = forecast.timeZone
        f.dateFormat = "EEE"
        return f.string(from: date)
    }

    private func monthDay(_ date: Date) -> String {
        let f = DateFormatter()
        f.timeZone = forecast.timeZone
        f.dateFormat = "MMM d"
        return f.string(from: date)
    }

    private func summaryText(for days: [DailyForecast]) -> String {
        guard !days.isEmpty else {
            return "Next weekend is just beyond the current 14-day forecast window."
        }
        let parts = days.map { d -> String in
            let name = dayName(d.date)
            let cond = d.condition.description.lowercased()
            let hi = WeatherFormat.temperature(d.high)
            let pop = Int((d.precipitationProbability ?? 0).rounded())
            if d.condition.isPrecipitation || pop >= 50 {
                return "\(name) looks wet (\(cond), high \(hi), \(pop)% chance)"
            }
            return "\(name) brings \(cond) skies near \(hi)"
        }
        if parts.count == 1 { return parts[0] + "." }
        if parts.count == 2 { return parts[0] + ", while " + parts[1] + "." }
        return parts[0] + ". " + parts[1] + ", and " + parts[2] + "."
    }

    private func parts(for day: DailyForecast) -> [PartSummary] {
        let hrs = forecast.hours(on: day)
        guard !hrs.isEmpty else { return [] }
        let slices: [(String, ClosedRange<Int>, Bool)] = [
            ("Morn", 6...11, true),
            ("Aft", 12...17, true),
            ("Eve", 18...23, false),
            ("Night", 0...5, false)
        ]
        return slices.compactMap { label, range, isDay in
            let sub = hrs.filter { range.contains(cal.component(.hour, from: $0.time)) }
            guard !sub.isEmpty else { return nil }
            let temps = sub.map(\.temperature)
            let feels = sub.map { $0.feelsLike ?? $0.temperature }
            let temp = isDay ? (temps.max() ?? temps[0]) : (temps.min() ?? temps[0])
            let feel = isDay ? (feels.max() ?? feels[0]) : (feels.min() ?? feels[0])
            let pop = sub.compactMap(\.precipitationProbability).max() ?? 0
            let rainSum = sub.reduce(0.0) { $0 + ($1.rain ?? 0) }
            let snowSum = sub.reduce(0.0) { $0 + ($1.snowfall ?? 0) }
            let precipSum = max(sub.reduce(0.0) { $0 + ($1.precipitation ?? 0) }, rainSum + snowSum * 0.7)
            let isSnow = snowSum > rainSum && snowSum >= 0.1
            // Pick wettest / most notable condition in the slice
            var cond = sub.first(where: { $0.condition.isWetOrStorm })?.condition ?? sub[sub.count / 2].condition
            if !cond.isWetOrStorm && pop >= 50 {
                cond = isSnow ? .snow : .rain
            }
            return PartSummary(id: label, label: label, condition: cond, isDay: isDay,
                               temp: temp, feelsLike: feel, pop: pop, precipMm: precipSum, isSnow: isSnow)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                // Segmented toggle: This weekend | Next weekend
                HStack(spacing: 4) {
                    ForEach([(0, "This weekend"), (1, "Next weekend")], id: \.0) { idx, title in
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                tab = idx
                                expandedDayID = weekends.indices.contains(idx) ? weekends[idx].first?.date : nil
                            }
                        } label: {
                            Text(title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(tab == idx ? Brand.gold : .white.opacity(0.85))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(
                                    Capsule().fill(tab == idx ? .white.opacity(0.16) : .clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .background(Capsule().fill(.ultraThinMaterial))
                .background(Capsule().fill(.black.opacity(0.22)))

                // Weekend summary card
                Text(summaryText(for: activeDays))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .weekendGlass(cornerRadius: 16)

                // Weekend day cards
                if !activeDays.isEmpty {
                    VStack(spacing: 10) {
                        HStack {
                            SkySectionHeader(title: "Weekend forecast", systemImage: "calendar")
                            Spacer()
                        }
                        .padding(.bottom, 2)

                        ForEach(activeDays) { day in
                            let isExpanded = (expandedDayID ?? activeDays.first?.date) == day.date
                            let dayParts = parts(for: day)
                            let totalMm = (day.rainSum ?? 0) + (day.snowfallSum ?? 0)
                            let pop = Int((day.precipitationProbability ?? 0).rounded())

                            VStack(spacing: 0) {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        expandedDayID = isExpanded ? Date.distantPast : day.date
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(dayName(day.date))
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.white)
                                            Text(monthDay(day.date))
                                                .font(.caption)
                                                .foregroundStyle(.white.opacity(0.68))
                                        }
                                        .frame(width: 54, alignment: .leading)

                                        IconBadge(condition: day.condition, isDay: true, size: 32)
                                        Text(WeatherFormat.temperature(day.high))
                                            .font(.title3.weight(.semibold))
                                            .foregroundStyle(.white)
                                        Text(WeatherFormat.temperature(day.low))
                                            .font(.subheadline)
                                            .foregroundStyle(.white.opacity(0.68))

                                        Spacer()

                                        VStack(alignment: .trailing, spacing: 2) {
                                            if pop >= 20 {
                                                Text("\(pop)%")
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(Color(red: 0.45, green: 0.80, blue: 1.0))
                                            }
                                            if totalMm >= 0.5 {
                                                Text(String(format: "%.0f mm", totalMm))
                                                    .font(.caption2)
                                                    .foregroundStyle(.white.opacity(0.75))
                                            }
                                        }
                                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.white.opacity(0.55))
                                    }
                                    .padding(12)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if isExpanded {
                                    if !dayParts.isEmpty {
                                        let maxMm = max(dayParts.map(\.precipMm).max() ?? 1.0, 2.0)
                                        HStack(spacing: 1) {
                                            ForEach(dayParts) { part in
                                                let fillFrac = min(1.0, part.precipMm / maxMm)
                                                VStack(spacing: 6) {
                                                    Text(part.label)
                                                        .font(.caption.weight(.medium))
                                                        .foregroundStyle(.white.opacity(0.75))
                                                    IconBadge(condition: part.condition, isDay: part.isDay, size: 32)
                                                    Text(WeatherFormat.temperature(part.temp))
                                                        .font(.title3.weight(.bold))
                                                        .foregroundStyle(.white)
                                                    Text("Feels \(WeatherFormat.temperature(part.feelsLike))")
                                                        .font(.caption2)
                                                        .foregroundStyle(.white.opacity(0.68))
                                                    if part.pop >= 15 {
                                                        Text("\(Int(part.pop.rounded()))%")
                                                            .font(.caption2.weight(.semibold))
                                                            .foregroundStyle(Color(red: 0.45, green: 0.80, blue: 1.0))
                                                    } else {
                                                        Text("–").font(.caption2).foregroundStyle(.white.opacity(0.4))
                                                    }
                                                    Text(part.precipMm >= 0.1 ? String(format: "%.1f mm", part.precipMm) : "–")
                                                        .font(.system(size: 10))
                                                        .foregroundStyle(.white.opacity(0.75))
                                                    ZStack(alignment: .bottom) {
                                                        Color.clear.frame(height: 22)
                                                        if part.precipMm >= 0.1 {
                                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                                .fill((part.isSnow ? Color.white : Color(red: 0.35, green: 0.72, blue: 1.0)).opacity(0.45))
                                                                .frame(height: max(5, 22 * CGFloat(fillFrac)))
                                                        }
                                                    }
                                                }
                                                .frame(maxWidth: .infinity)
                                                .padding(.top, 10)
                                                .background(part.isDay ? .white.opacity(0.05) : .black.opacity(0.14))
                                            }
                                        }
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .padding([.horizontal, .bottom], 8)
                                    } else {
                                        Text("\(day.condition.description) · High \(WeatherFormat.temperature(day.high)), Low \(WeatherFormat.temperature(day.low))")
                                            .font(.caption)
                                            .foregroundStyle(.white.opacity(0.75))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding([.horizontal, .bottom], 12)
                                    }
                                }
                            }
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.06)))
                        }
                    }
                    .padding(14)
                    .weekendGlass(cornerRadius: 18)
                }
            }
            .padding(16)
        }
        // Same sky and glass as the main screen and the day pages.
        .skyBackground(forecast.current.condition, isDay: forecast.current.isDay)
        .navigationTitle("Weekend")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if expandedDayID == nil { expandedDayID = activeDays.first?.date }
        }
    }
}


private extension View {
    /// The main screen's glass panel (`glassRow`) for views outside a List.
    func weekendGlass(cornerRadius: CGFloat) -> some View {
        background {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(Color.black.opacity(0.22))
            }
        }
    }
}

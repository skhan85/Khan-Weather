import Charts
import SwiftUI
import WeatherCore

extension DetailKind: Identifiable {
    public var id: String { rawValue }
}

/// Colour for a scale row's tone: green fine, yellow mild, orange take care, red serious, purple extreme.
enum ScaleTone {
    static func color(_ tone: Int) -> Color {
        switch tone {
        case ..<1: return Color(red: 0.35, green: 0.80, blue: 0.45)
        case 1: return Color(red: 0.98, green: 0.82, blue: 0.25)
        case 2: return Color(red: 1.00, green: 0.60, blue: 0.20)
        case 3: return Color(red: 0.95, green: 0.32, blue: 0.32)
        default: return Color(red: 0.72, green: 0.47, blue: 0.97)
        }
    }
}

/// The page a detail tile opens: the tile's number and note, the next 24 hours on a chart, a few
/// facts and the scale the number is judged on. Same as Android `DetailPageDialog`.
struct DetailPageSheet: View {
    let forecast: Forecast
    let kind: DetailKind
    let title: String
    let value: String
    let systemImage: String
    let note: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let tz = forecast.timeZone
        let page = forecast.detailPage(kind, hourText: { TimeText.hour($0, tz) }, timeText: { TimeText.time($0, tz) })
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    hero(page)
                    if let chart = page.chart {
                        card(chart.title) { DetailChartView(kind: kind, chart: chart, timeZone: tz) }
                    }
                    if !page.facts.isEmpty {
                        card(nil) { facts(page.facts) }
                    }
                    if !page.scale.isEmpty {
                        card(DetailScale.title(kind)) { scale(page) }
                    }
                }
                .padding(16)
            }
            .background(Color(red: 0.06, green: 0.08, blue: 0.13).ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .environment(\.colorScheme, .dark)
        .presentationDetents([.large])
    }

    private func hero(_ page: DetailPage) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: systemImage)
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 34))
                .foregroundStyle(Brand.gold)
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                if let i = page.currentBand {
                    Text(page.scale[i].label)
                        .font(.headline)
                        .foregroundStyle(ScaleTone.color(page.scale[i].tone))
                }
                if !note.isEmpty {
                    Text(note)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func card<Content: View>(_ heading: String?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let heading {
                Text(heading.uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.6))
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func facts(_ facts: [DetailFact]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(facts.enumerated()), id: \.offset) { i, fact in
                if i > 0 { Divider().overlay(Color.white.opacity(0.12)) }
                HStack(alignment: .firstTextBaseline) {
                    Text(fact.label).foregroundStyle(.white.opacity(0.75))
                    Spacer(minLength: 12)
                    Text(fact.value).fontWeight(.semibold).multilineTextAlignment(.trailing)
                }
                .font(.subheadline)
                .padding(.vertical, 8)
            }
        }
    }

    private func scale(_ page: DetailPage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(page.scale.enumerated()), id: \.offset) { i, band in
                let isNow = i == page.currentBand
                HStack(spacing: 10) {
                    Circle().fill(ScaleTone.color(band.tone)).frame(width: 10, height: 10)
                    Text(band.label).fontWeight(isNow ? .bold : .regular)
                    Spacer(minLength: 8)
                    Text(DetailScale.rangeText(kind, band))
                        .foregroundStyle(.white.opacity(isNow ? 0.95 : 0.65))
                }
                .font(.subheadline)
                .padding(.vertical, 4)
                .padding(.horizontal, 8)
                .background(isNow ? Color.white.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(isNow ? .isSelected : [])
            }
            if let footnote = page.footnote {
                Text(footnote)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
        }
    }
}

/// The detail page's chart: a gold line over a soft fill (bars for rain), gusts as a dashed line,
/// a dot at now, hour labels every 6 hours in the place's time zone and the low and high on the right.
struct DetailChartView: View {
    let kind: DetailKind
    let chart: DetailChart
    let timeZone: TimeZone

    private var low: Double { min(chart.values.min() ?? 0, chart.secondary?.min() ?? .infinity) }
    private var high: Double { max(chart.values.max() ?? 0, chart.secondary?.max() ?? -.infinity) }

    /// "−8°", "13", "1021" with the unit dropped, since the page's number shows it.
    private func short(_ v: Double) -> String {
        let text = DetailScale.valueText(kind, v)
        guard kind != .feelsLike, kind != .humidity, let space = text.lastIndex(of: " ") else { return text }
        return String(text[..<space])
    }

    private var ticks: [Double] { stride(from: 0, to: chart.values.count, by: 6).map(Double.init) }

    var body: some View {
        let lo = chart.bars ? 0 : low
        let hi = max(high, lo + (chart.bars ? 1 : 0.5))
        let pad = (hi - lo) * 0.12
        VStack(alignment: .leading, spacing: 6) {
            Chart {
                ForEach(Array(chart.values.enumerated()), id: \.offset) { i, v in
                    if chart.bars {
                        BarMark(x: .value("Hour", Double(i)), y: .value("Value", v), width: .fixed(7))
                            .foregroundStyle(Color(red: 0.45, green: 0.75, blue: 1.0))
                            .cornerRadius(2)
                    } else {
                        AreaMark(x: .value("Hour", Double(i)), yStart: .value("Base", lo - pad), yEnd: .value("Value", v))
                            .interpolationMethod(.monotone)
                            .foregroundStyle(LinearGradient(colors: [Brand.gold.opacity(0.32), Brand.gold.opacity(0)],
                                                            startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("Hour", Double(i)), y: .value("Value", v), series: .value("Line", "main"))
                            .interpolationMethod(.monotone)
                            .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .foregroundStyle(Brand.gold)
                    }
                }
                if let gusts = chart.secondary {
                    ForEach(Array(gusts.enumerated()), id: \.offset) { i, g in
                        LineMark(x: .value("Hour", Double(i)), y: .value("Value", g), series: .value("Line", "gusts"))
                            .interpolationMethod(.monotone)
                            .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 3]))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
                if !chart.bars, chart.values.indices.contains(chart.nowIndex) {
                    PointMark(x: .value("Hour", Double(chart.nowIndex)), y: .value("Value", chart.values[chart.nowIndex]))
                        .symbolSize(50)
                        .foregroundStyle(.white)
                }
            }
            .chartXScale(domain: -0.5 ... Double(chart.values.count) - 0.5)
            .chartYScale(domain: (lo - pad) ... (hi + pad))
            .chartXAxis {
                AxisMarks(values: ticks) { value in
                    AxisGridLine().foregroundStyle(.white.opacity(0.12))
                    if let x = value.as(Double.self), case let i = Int(x.rounded()), chart.times.indices.contains(i) {
                        AxisValueLabel {
                            Text(i == chart.nowIndex ? "Now" : TimeText.hour(chart.times[i], timeZone))
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: [lo, hi]) { value in
                    AxisGridLine().foregroundStyle(.white.opacity(0.12))
                    if let v = value.as(Double.self) {
                        AxisValueLabel { Text(short(v)).foregroundStyle(.white.opacity(0.7)) }
                    }
                }
            }
            .frame(height: 170)
            .accessibilityLabel("\(chart.title): from \(short(low)) to \(short(high))")
            if let label = chart.secondaryLabel, chart.secondary != nil {
                HStack(spacing: 14) {
                    legend(color: Brand.gold, dashed: false, text: "Wind")
                    legend(color: .white.opacity(0.6), dashed: true, text: label)
                }
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))
            }
        }
    }

    private func legend(color: Color, dashed: Bool, text: String) -> some View {
        HStack(spacing: 5) {
            Capsule()
                .stroke(color, style: StrokeStyle(lineWidth: 2, dash: dashed ? [4, 3] : []))
                .frame(width: 16, height: 2)
            Text(text)
        }
    }
}

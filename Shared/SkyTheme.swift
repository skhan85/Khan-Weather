import SwiftUI
import WeatherCore

/// The sky behind the forecast: a gradient that follows the weather and whether it's day or night.
/// Colours stay dark enough at the top for white text, so the screen is readable in bright sun too.
struct SkyBackground: View {
    var condition: WeatherCondition = .partlyCloudy
    var isDay: Bool = true

    var body: some View {
        let sky = Sky(condition: condition, isDay: isDay)
        ZStack {
            LinearGradient(colors: [sky.top, sky.bottom], startPoint: .top, endPoint: .bottom)
            switch sky.decoration {
            case .sunGlow:
                RadialGradient(colors: [Color(red: 1, green: 0.93, blue: 0.7).opacity(0.45), .clear],
                               center: UnitPoint(x: 0.85, y: 0.02), startRadius: 0, endRadius: 320)
            case .stars:
                StarField()
            case .haze:
                LinearGradient(colors: [.clear, .white.opacity(0.12)], startPoint: .top, endPoint: .bottom)
            case .plain:
                EmptyView()
            }
        }
        .animation(.easeInOut(duration: 0.8), value: sky)
    }
}

/// Colour pair and extra layer for one kind of sky.
struct Sky: Equatable {
    enum Decoration: Equatable { case plain, sunGlow, stars, haze }

    let top: Color
    let bottom: Color
    let decoration: Decoration

    init(condition: WeatherCondition, isDay: Bool) {
        func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r, green: g, blue: b) }
        let v: (Color, Color, Decoration)
        switch (Self.group(condition), isDay) {
        case (.clear, true):
            v = (rgb(0.16, 0.45, 0.86), rgb(0.40, 0.68, 0.96), .sunGlow)
        case (.partly, true):
            v = (rgb(0.24, 0.47, 0.78), rgb(0.52, 0.68, 0.88), .plain)
        case (.grey, true):
            v = (rgb(0.36, 0.42, 0.50), rgb(0.56, 0.61, 0.68), .haze)
        case (.wet, true):
            v = (rgb(0.24, 0.32, 0.43), rgb(0.42, 0.50, 0.60), .plain)
        case (.snow, true):
            v = (rgb(0.38, 0.48, 0.62), rgb(0.62, 0.70, 0.80), .haze)
        case (.storm, true):
            v = (rgb(0.18, 0.18, 0.30), rgb(0.34, 0.34, 0.46), .plain)
        case (.clear, false):
            v = (rgb(0.03, 0.06, 0.18), rgb(0.12, 0.19, 0.38), .stars)
        case (.partly, false):
            v = (rgb(0.06, 0.09, 0.20), rgb(0.18, 0.23, 0.36), .stars)
        case (.grey, false), (.snow, false):
            v = (rgb(0.10, 0.12, 0.18), rgb(0.23, 0.26, 0.33), .plain)
        case (.wet, false), (.storm, false):
            v = (rgb(0.07, 0.09, 0.15), rgb(0.17, 0.20, 0.28), .plain)
        }
        top = v.0
        bottom = v.1
        decoration = v.2
    }

    private enum Group { case clear, partly, grey, wet, snow, storm }

    private static func group(_ c: WeatherCondition) -> Group {
        switch c {
        case .clear: return .clear
        case .mainlyClear, .partlyCloudy: return .partly
        case .overcast, .mostlyCloudy, .fog, .unknown: return .grey
        case .drizzle, .rain, .rainShowers, .freezingDrizzle, .freezingRain: return .wet
        case .snow, .snowGrains, .snowShowers: return .snow
        case .thunderstorm, .thunderstormHail: return .storm
        }
    }
}

/// A few faint, fixed stars in the top half of a clear night sky.
private struct StarField: View {
    var body: some View {
        Canvas { context, size in
            var seed: UInt64 = 0x9E3779B97F4A7C15
            func next() -> Double {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return Double(seed >> 33) / Double(1 << 31)
            }
            for _ in 0..<60 {
                let x = next() * size.width
                let y = next() * size.height * 0.5
                let r = 0.6 + next() * 1.1
                let alpha = 0.25 + next() * 0.5
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r * 2, height: r * 2)),
                             with: .color(.white.opacity(alpha)))
            }
        }
        .allowsHitTesting(false)
    }
}

/// Colours for temperatures, cold violet through warm red. Takes °C.
enum TemperatureColor {
    private static let stops: [(Double, (Double, Double, Double))] = [
        (-25, (0.62, 0.50, 1.00)),
        (-10, (0.38, 0.62, 1.00)),
        (0, (0.36, 0.86, 0.96)),
        (10, (0.46, 0.88, 0.52)),
        (20, (1.00, 0.84, 0.30)),
        (30, (1.00, 0.56, 0.24)),
        (40, (0.96, 0.30, 0.30)),
    ]

    static func color(_ celsius: Double) -> Color {
        let t = min(max(celsius, stops.first!.0), stops.last!.0)
        for i in 1..<stops.count where t <= stops[i].0 {
            let (t0, c0) = stops[i - 1]
            let (t1, c1) = stops[i]
            let f = (t - t0) / (t1 - t0)
            return Color(red: c0.0 + (c1.0 - c0.0) * f,
                         green: c0.1 + (c1.1 - c0.1) * f,
                         blue: c0.2 + (c1.2 - c0.2) * f)
        }
        let c = stops.last!.1
        return Color(red: c.0, green: c.1, blue: c.2)
    }

    /// A left-to-right gradient covering `high...low` (high on the left, low on the right).
    static func gradient(low: Double, high: Double) -> LinearGradient {
        let steps = 4
        let colors = (0...steps).map { color(high - (high - low) * Double($0) / Double(steps)) }
        return LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
    }
}

/// A day's high-to-low span drawn against the whole week's range (high on the left, low on the right).
struct TemperatureRangeBar: View {
    let low: Double
    let high: Double
    let weekLow: Double
    let weekHigh: Double
    /// Shown as a dot on today's bar.
    var current: Double? = nil

    var body: some View {
        GeometryReader { geo in
            let span = max(weekHigh - weekLow, 1)
            let w = geo.size.width
            let start = (weekHigh - high) / span * w
            let end = (weekHigh - low) / span * w
            let barWidth = max(end - start, geo.size.height)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18))
                Capsule()
                    .fill(TemperatureColor.gradient(low: low, high: high))
                    .frame(width: barWidth)
                    .offset(x: min(start, w - barWidth))
                if let current {
                    let x = min(max((weekHigh - current) / span * w, 0), w)
                    Circle()
                        .fill(.white)
                        .overlay(Circle().stroke(.black.opacity(0.35), lineWidth: 1.5))
                        .frame(width: geo.size.height + 3, height: geo.size.height + 3)
                        .offset(x: x - (geo.size.height + 3) / 2)
                }
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}

// List and toolbar styling for the iPhone screens; tvOS lacks these APIs and the TV app needs none of it.
#if !os(tvOS)
extension View {
    /// Translucent "glass" row background used on the sky screens.
    func glassRow() -> some View {
        // A dark tint over the blur keeps white text readable even on the bright clear-day sky.
        listRowBackground(
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Rectangle().fill(Color.black.opacity(0.22))
            }
        )
    }

    /// The sky behind a list, with dark-style (white) text on top.
    func skyBackground(_ condition: WeatherCondition, isDay: Bool) -> some View {
        let sky = Sky(condition: condition, isDay: isDay)
        return self
            .scrollContentBackground(.hidden)
            .background { SkyBackground(condition: condition, isDay: isDay).ignoresSafeArea() }
            .environment(\.colorScheme, .dark)
            .toolbarColorScheme(.dark, for: .navigationBar)
            // Sky-tinted when scrolled, so content never runs under the toolbar icons.
            .toolbarBackground(sky.top.opacity(0.92), for: .navigationBar)
    }

    /// Matches the bottom tab bar to the sky's top bar colour with light icons/labels.
    func skyTabBar(_ condition: WeatherCondition, isDay: Bool) -> some View {
        let sky = Sky(condition: condition, isDay: isDay)
        return self
            .toolbarColorScheme(.dark, for: .tabBar)
            .toolbarBackground(sky.top.opacity(0.92), for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
    }
}

extension View {
    /// White navigation-bar title for the sky screens (the system title stays dark there).
    func skyTitle(_ title: String) -> some View {
        toolbar {
            ToolbarItem(placement: .principal) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.white)
            }
        }
    }
}
#endif

/// Section title that reads well on the sky.
struct SkySectionHeader: View {
    let title: String
    let systemImage: String

    var body: some View {
        Label {
            Text(title).foregroundStyle(.white.opacity(0.95))
        } icon: {
            Image(systemName: systemImage).foregroundStyle(Brand.gold)
        }
            .font(.subheadline.weight(.bold))
            .fontDesign(.rounded)
            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            .textCase(nil)
    }
}

/// Khan Weather's own accent: a warm gold used for highlights on the sky.
enum Brand {
    static let gold = Color(red: 1.0, green: 0.78, blue: 0.32)
}

/// A weather icon sitting in a soft round badge.
struct IconBadge: View {
    let condition: WeatherCondition
    var isDay: Bool = true
    var size: CGFloat = 36
    var heavy: Bool = false
    var mixed: Bool = false

    var body: some View {
        let fill = condition.isPrecipitation
            ? Color(red: 0.055, green: 0.106, blue: 0.18).opacity(0.42)
            : Color.white.opacity(0.14)
        ConditionIcon(condition: condition, isDay: isDay, heavy: heavy, mixed: mixed)
            .font(.system(size: size * (condition.isPrecipitation ? 0.56 : 0.5)))
            .frame(width: size, height: size)
            .background(Circle().fill(fill))
            .overlay(Circle().stroke(.white.opacity(0.22), lineWidth: 0.5))
    }
}

/// Rounded "chip" for a small fact, e.g. humidity.
struct FactChip: View {
    let text: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Brand.gold)
            Text(text)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(Capsule().fill(.white.opacity(0.14)))
    }
}

import SwiftUI
import WeatherCore

/// The month at a glance: each forecast day's high and low, tinted warm or cold against the usual
/// high for the date, and the usual high and low for days the forecast doesn't reach yet.
struct MonthCalendarView: View {
    let forecast: Forecast
    let normals: ClimateNormals?
    @State private var monthOffset = 0

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)
    private static let weekdays = ["S", "M", "T", "W", "T", "F", "S"]

    var body: some View {
        let month = forecast.monthCalendar(normals: normals, monthOffset: monthOffset)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button {
                        monthOffset -= 1
                    } label: {
                        Image(systemName: "chevron.left").padding(8)
                    }
                    .disabled(monthOffset == 0)
                    Spacer()
                    Text(month.title).font(.title3.weight(.bold))
                    Spacer()
                    Button {
                        monthOffset += 1
                    } label: {
                        Image(systemName: "chevron.right").padding(8)
                    }
                    .disabled(monthOffset == 1)
                }
                .buttonStyle(.plain)

                if let summary = month.summary {
                    Text(summary).font(.subheadline.weight(.semibold))
                }

                LazyVGrid(columns: columns, spacing: 4) {
                    ForEach(0..<7, id: \.self) { i in
                        Text(Self.weekdays[i])
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    ForEach(0..<month.leadingBlanks, id: \.self) { _ in Color.clear.frame(height: 1) }
                    ForEach(month.days) { day in
                        MonthDayCell(day: day)
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.black.opacity(0.22)))

                VStack(alignment: .leading, spacing: 6) {
                    legend(color: MonthDayCell.warm, text: "Forecast high at least 2° warmer than usual")
                    legend(color: MonthDayCell.cold, text: "Forecast high at least 2° colder than usual")
                    Text("Days past the 14-day forecast show the usual high and low for the date, the 1991–2020 average.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
            .padding()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .fontDesign(.rounded)
        .background { SkyBackground(condition: forecast.current.condition, isDay: forecast.current.isDay).ignoresSafeArea() }
        .environment(\.colorScheme, .dark)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationTitle("Month")
        .skyTitle("Month")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func legend(color: Color, text: String) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 14, height: 14)
            Text(text).font(.caption)
        }
    }
}

/// One day: the date, then the forecast icon, high and low, or the usual high and low in grey.
private struct MonthDayCell: View {
    let day: MonthCalendar.Day

    static let warm = Color(red: 0.95, green: 0.45, blue: 0.30).opacity(0.45)
    static let cold = Color(red: 0.30, green: 0.60, blue: 1.0).opacity(0.45)

    private var fill: Color {
        switch day.trend {
        case 1: return Self.warm
        case -1: return Self.cold
        case 0: return .white.opacity(0.10)
        default: return .white.opacity(0.04)
        }
    }

    var body: some View {
        VStack(spacing: 2) {
            Text("\(day.dayOfMonth)")
                .font(.caption.weight(day.isToday ? .heavy : .semibold))
                .foregroundStyle(day.isToday ? Brand.gold : .white.opacity(day.isPast ? 0.45 : 0.9))
            if let f = day.forecast {
                IconBadge(condition: f.condition, isDay: true, size: 20)
                Text(WeatherFormat.temperature(f.high)).font(.caption.weight(.bold))
                Text(WeatherFormat.temperature(f.low)).font(.caption2).foregroundStyle(.white.opacity(0.75))
            } else if let hi = day.normalHigh, let lo = day.normalLow {
                Spacer(minLength: 20)
                Text(WeatherFormat.temperature(hi)).font(.caption2)
                Text(WeatherFormat.temperature(lo)).font(.caption2)
            } else {
                Spacer(minLength: 0)
            }
        }
        .foregroundStyle(day.forecast == nil ? Color.white.opacity(day.isPast ? 0.35 : 0.55) : Color.white)
        .frame(maxWidth: .infinity, minHeight: 74, alignment: .top)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fill))
        .overlay {
            if day.isToday {
                RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Brand.gold, lineWidth: 1.5)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

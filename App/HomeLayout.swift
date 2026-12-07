import SwiftUI

/// The cards under the Now card on the main screen, which each person can reorder or hide
/// ("Customize weather screen"). Saved on this device only. The Now card stays on top and the
/// sources line at the bottom.
enum HomeCard: String, CaseIterable, Identifiable {
    case nextTwoHours, todayTonight, hourly, weekend, daily, radar, details, airQuality

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nextTwoHours: return "Next 2 hours"
        case .todayTonight: return "Today and tonight"
        case .hourly: return "Hourly forecast"
        case .weekend: return "Weekend forecast"
        case .daily: return "10-day forecast"
        case .radar: return "Radar"
        case .details: return "Today's details"
        case .airQuality: return "Air quality"
        }
    }

    var systemImage: String {
        switch self {
        case .nextTwoHours: return "umbrella"
        case .todayTonight: return "sun.and.horizon"
        case .hourly: return "clock"
        case .weekend: return "sun.max.fill"
        case .daily: return "calendar"
        case .radar: return "dot.radiowaves.left.and.right"
        case .details: return "sun.horizon"
        case .airQuality: return "aqi.medium"
        }
    }

    /// On iPad's two columns: the near-term cards sit under the Now card on the left.
    var leftColumn: Bool { [.nextTwoHours, .todayTonight, .hourly, .radar].contains(self) }
}

enum HomeLayout {
    static let orderKey = "homeCardOrder"
    static let hiddenKey = "homeCardsHidden"

    /// The saved order, with any card added since it was saved put back where it is by default.
    static func order(_ stored: String) -> [HomeCard] {
        var cards = stored.split(separator: ",").compactMap { HomeCard(rawValue: String($0)) }
        var seen = Set<HomeCard>()
        cards = cards.filter { seen.insert($0).inserted }
        for (i, card) in HomeCard.allCases.enumerated() where !cards.contains(card) {
            cards.insert(card, at: min(i, cards.count))
        }
        return cards
    }

    static func encode(_ cards: [HomeCard]) -> String { cards.map(\.rawValue).joined(separator: ",") }

    static func hidden(_ stored: String) -> Set<HomeCard> {
        Set(stored.split(separator: ",").compactMap { HomeCard(rawValue: String($0)) })
    }

    static func encode(_ cards: Set<HomeCard>) -> String { cards.map(\.rawValue).sorted().joined(separator: ",") }
}

/// "Customize weather screen": drag to reorder, switch off to hide.
struct CustomizeHomeView: View {
    @AppStorage(HomeLayout.orderKey) private var orderText = ""
    @AppStorage(HomeLayout.hiddenKey) private var hiddenText = ""
    // These two predate this screen and stay the switches Settings shows.
    @AppStorage(DisplaySettings.showDetailsKey) private var showDetails = true
    @AppStorage(DisplaySettings.showAirQualityKey) private var showAirQuality = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var order: [HomeCard] { HomeLayout.order(orderText) }

    private func isShown(_ card: HomeCard) -> Binding<Bool> {
        switch card {
        case .details: return $showDetails
        case .airQuality: return $showAirQuality
        default:
            return Binding(
                get: { !HomeLayout.hidden(hiddenText).contains(card) },
                set: { on in
                    var hidden = HomeLayout.hidden(hiddenText)
                    if on { hidden.remove(card) } else { hidden.insert(card) }
                    hiddenText = HomeLayout.encode(hidden)
                })
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(order) { card in
                        Toggle(isOn: isShown(card)) {
                            Label {
                                Text(card.title)
                            } icon: {
                                Image(systemName: card.systemImage).foregroundStyle(Brand.gold)
                            }
                        }
                        .tint(Brand.gold)
                    }
                    .onMove { from, to in
                        var cards = order
                        cards.move(fromOffsets: from, toOffset: to)
                        orderText = HomeLayout.encode(cards)
                    }
                } header: {
                    Text("Cards under Now")
                } footer: {
                    Text(sizeClass == .regular
                         ? "Drag to change the order, switch off to hide. The Now card stays on top. On iPad, Next 2 hours, Today and tonight, Hourly and Radar stay in the left column. Saved on this device only."
                         : "Drag to change the order, switch off to hide. The Now card stays on top. Saved on this device only.")
                }
                Section {
                    Button("Reset to the usual layout") {
                        orderText = ""
                        hiddenText = ""
                        showDetails = true
                        showAirQuality = true
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Customize weather screen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .fontDesign(.rounded)
    }
}

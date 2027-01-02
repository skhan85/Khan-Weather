import SwiftUI
import WeatherCore

/// Choose the TV's place by name (Open-Meteo place search), or go back to the TV's own location.
struct TVPlacePicker: View {
    let current: SavedPlace?
    let onPick: (SavedPlace?) -> Void

    @State private var query = ""
    @State private var results: [SavedPlace] = []
    @State private var searching = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            Text("Change place").font(.title.bold())
            Button {
                onPick(nil)
            } label: {
                Label(current == nil ? "Using this Apple TV's location" : "Use this Apple TV's location",
                      systemImage: current == nil ? "location.fill" : "location")
            }
            TextField("City or town, e.g. Milton", text: $query)
                .onSubmit { Task { await search() } }
            if searching { ProgressView() }
            if let error { Text(error).foregroundStyle(.secondary) }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(results) { place in
                        Button {
                            onPick(place)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(place.name).font(.title3.weight(.semibold))
                                if let detail = place.detail { Text(detail).foregroundStyle(.secondary) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
        .padding(80)
        .frame(maxWidth: 1200)
    }

    private func search() async {
        searching = true
        error = nil
        defer { searching = false }
        do {
            results = try await PlaceSearch().search(query)
            if results.isEmpty { error = "No places found for “\(query)”." }
        } catch {
            self.error = "Place search didn't answer. Try again."
        }
    }
}

import MapKit
import SwiftUI
import WeatherCore

struct TravelWeatherView: View {
    let currentLocation: Coordinate?
    let currentPlaceName: String?
    @ObservedObject var places: SavedPlacesStore

    @State private var gpsLocation: Coordinate?
    @State private var originPlace: SavedPlace?
    @State private var destPlace: SavedPlace?
    @State private var pickingFor: RouteEndpoint?
    @State private var selectedOffsetHours: Int = 0
    @State private var report: TravelWeatherReport?
    @State private var loading = false
    @State private var errorMessage: String?

    @AppStorage(UnitSettings.temperatureKey) private var tempUnit = TemperatureUnit.celsius.rawValue
    @AppStorage(UnitSettings.windKey) private var windUnit = WindUnit.kmh.rawValue
    @AppStorage(UnitSettings.distanceKey) private var distUnit = DistanceUnit.km.rawValue

    private let client = TravelWeatherClient()

    enum RouteEndpoint: String, Identifiable {
        case origin, destination
        var id: String { rawValue }
        var title: String { self == .origin ? "Choose Origin" : "Choose Destination" }
    }

    private var effectiveOrigin: (name: String, coord: Coordinate)? {
        if let o = originPlace { return (o.name, o.coordinate) }
        if let g = gpsLocation ?? currentLocation {
            return (currentPlaceName ?? "Current Location", g)
        }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                routePickerCard

                if loading {
                    ProgressView("Checking traffic & route weather…")
                        .tint(.white)
                        .foregroundStyle(.white)
                        .padding(.vertical, 36)
                } else if let errorMessage {
                    ContentUnavailableView {
                        Label("Couldn't load route", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("Try again") { Task { await loadRoute() } }
                            .buttonStyle(.bordered)
                    }
                    .foregroundStyle(.white)
                } else if let report {
                    summaryCard(report)
                    if !report.depart_options.isEmpty {
                        departOptionsStrip(report.depart_options)
                    }
                    routeMapCard(report)
                    if let alerts = report.weather_alerts, !alerts.isEmpty {
                        weatherAlertsCard(alerts)
                    }
                    if !report.incidents.isEmpty {
                        incidentsCard(report.incidents)
                    }
                    waypointsCard(report.waypoints)
                } else {
                    ContentUnavailableView {
                        Label("Plan a drive", systemImage: "car.fill")
                    } description: {
                        Text("Pick a destination to see live traffic, road incidents, and the weather at each town when you arrive.")
                    }
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.top, 24)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .skyBackground(.partlyCloudy, isDay: true)
        .navigationTitle("Travel Weather")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if let fresh = await LocationManager().currentCoordinate() {
                gpsLocation = fresh
            }
        }
        .sheet(item: $pickingFor) { endpoint in
            TravelPlacePickerSheet(
                title: endpoint.title,
                allowCurrentLocation: endpoint == .origin && (gpsLocation ?? currentLocation) != nil,
                savedPlaces: places.places
            ) { chosen in
                if endpoint == .origin {
                    originPlace = chosen
                } else {
                    destPlace = chosen
                }
                pickingFor = nil
                Task { await loadRoute() }
            }
        }
    }

    private var routePickerCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                VStack(spacing: 8) {
                    Button { pickingFor = .origin } label: {
                        HStack {
                            Image(systemName: "circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.green)
                            Text(effectiveOrigin?.name ?? "Select origin")
                                .foregroundStyle(effectiveOrigin == nil ? .white.opacity(0.6) : .white)
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }

                    Button { pickingFor = .destination } label: {
                        HStack {
                            Image(systemName: "mappin.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                            Text(destPlace?.name ?? "Where are you driving?")
                                .foregroundStyle(destPlace == nil ? .white.opacity(0.6) : .white)
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }
                }

                Button {
                    let prevOrigin = originPlace ?? effectiveOrigin.map {
                        SavedPlace(name: $0.name, detail: nil, coordinate: $0.coord)
                    }
                    originPlace = destPlace
                    destPlace = prevOrigin
                    Task { await loadRoute() }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.white.opacity(0.14), in: Circle())
                }
                .disabled(destPlace == nil)
            }

            HStack(spacing: 8) {
                ForEach([0, 1, 2, 3], id: \.self) { offset in
                    let active = selectedOffsetHours == offset
                    Button {
                        selectedOffsetHours = offset
                        Task { await loadRoute() }
                    } label: {
                        Text(offset == 0 ? "Leave Now" : "+\(offset)h")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(active ? .black : .white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(active ? Color.white : .white.opacity(0.14), in: Capsule())
                    }
                }
                Spacer()
                if effectiveOrigin != nil && destPlace != nil {
                    Button {
                        Task { await loadRoute() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                }
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private func summaryCard(_ r: TravelWeatherReport) -> some View {
        let s = r.summary
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(TravelFormatting.durationText(s.duration_s))
                    .font(.title.bold())
                    .foregroundStyle(.white)
                if let delay = TravelFormatting.delayText(s.traffic_delay_s) {
                    Text(delay)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange, in: Capsule())
                }
                Spacer()
                Text(distanceString(s.distance_km))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.8))
            }

            HStack(spacing: 8) {
                Circle()
                    .fill(hazardColor(s.worst_hazard_level))
                    .frame(width: 10, height: 10)
                Text(s.headline)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
            }

            if let provider = r.provider {
                Text("Routing: \(provider) · Incidents: HERE · Towns: GeoNames")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.65))
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private func departOptionsStrip(_ options: [TravelWeatherReport.DepartOption]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(options) { opt in
                    let isSelected = opt.offset_hours == selectedOffsetHours
                    Button {
                        selectedOffsetHours = opt.offset_hours
                        Task { await loadRoute() }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(hazardColor(opt.hazard_level))
                                    .frame(width: 8, height: 8)
                                Text(opt.offset_hours == 0 ? "Now" : "+\(opt.offset_hours)h")
                                    .font(.caption.weight(.bold))
                            }
                            Text(TravelFormatting.durationText(opt.duration_s))
                                .font(.subheadline.weight(.semibold))
                            Text(opt.hazard_tags.first ?? "Clear")
                                .font(.caption2)
                                .opacity(0.8)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            isSelected ? .white.opacity(0.26) : .white.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 12)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(isSelected ? .white.opacity(0.7) : .clear, lineWidth: 1)
                        )
                    }
                }
            }
        }
    }

    private func routeMapCard(_ r: TravelWeatherReport) -> some View {
        let coords = r.polyline.compactMap { pair -> CLLocationCoordinate2D? in
            guard pair.count >= 2 else { return nil }
            return CLLocationCoordinate2D(latitude: pair[0], longitude: pair[1])
        }
        return Map {
            if coords.count >= 2 {
                MapPolyline(coordinates: coords)
                    .stroke(hazardColor(r.summary.worst_hazard_level), lineWidth: 5)
            }
            ForEach(r.waypoints) { wp in
                Marker(wp.name, coordinate: CLLocationCoordinate2D(latitude: wp.lat, longitude: wp.lon))
                    .tint(hazardColor(wp.hazard_level))
            }
        }
        .frame(height: 220)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func weatherAlertsCard(_ alerts: [TravelWeatherReport.WeatherAlert]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Weather Alerts (\(alerts.count))", systemImage: "exclamationmark.octagon.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.red)
            ForEach(alerts.prefix(4)) { a in
                VStack(alignment: .leading, spacing: 2) {
                    Text(a.event)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                    if a.headline != a.event {
                        Text(a.headline)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private func incidentsCard(_ incidents: [TravelWeatherReport.Incident]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Traffic Incidents (\(incidents.count))", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
            ForEach(incidents.prefix(5)) { inc in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: inc.road_closed ? "nosign" : "car.side.rear.and.exclamationmark.and.car.side.front")
                        .font(.caption)
                        .foregroundStyle(inc.road_closed ? .red : .orange)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(inc.description)
                            .font(.caption)
                            .foregroundStyle(.white)
                        Text(inc.road_closed ? "Road closed" : inc.criticality.capitalized)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private func waypointsCard(_ waypoints: [TravelWeatherReport.Waypoint]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Route Forecast", systemImage: "road.lanes")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            ForEach(waypoints) { wp in
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 2) {
                        Circle()
                            .fill(hazardColor(wp.hazard_level))
                            .frame(width: 10, height: 10)
                            .padding(.top, 5)
                        if wp.index < (waypoints.last?.index ?? 0) {
                            Rectangle()
                                .fill(.white.opacity(0.2))
                                .frame(width: 2)
                                .frame(maxHeight: .infinity)
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(wp.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Text(Date(timeIntervalSince1970: wp.eta_epoch).formatted(date: .omitted, time: .shortened))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.85))
                        }

                        HStack(spacing: 10) {
                            Text(distanceString(wp.distance_km))
                            if let t = wp.weather?.temperature_c {
                                Text(tempString(t))
                            }
                            if let gusts = wp.weather?.wind_gusts_kmh, gusts >= 25 {
                                Text("Gusts \(windString(gusts))")
                            }
                            if let p = wp.weather?.precip_mm, p >= 0.2 {
                                Text(String(format: "%.1f mm", p))
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))

                        if let obs = wp.station_obs {
                            Text("Station \(obs.station): \(tempString(obs.temperature_c)) (\(obs.source))")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.65))
                        }

                        if !wp.hazard_tags.isEmpty {
                            Text(wp.hazard_tags.joined(separator: " · "))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(hazardColor(wp.hazard_level))
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private func loadRoute() async {
        guard let o = effectiveOrigin, let d = destPlace else { return }
        loading = true
        errorMessage = nil
        defer { loading = false }
        let departEpoch = selectedOffsetHours > 0
            ? Date().timeIntervalSince1970 + Double(selectedOffsetHours * 3600)
            : nil
        do {
            report = try await client.fetch(
                originLat: o.coord.latitude,
                originLon: o.coord.longitude,
                destLat: d.coordinate.latitude,
                destLon: d.coordinate.longitude,
                departEpoch: departEpoch,
                compare: true
            )
        } catch {
            errorMessage = "Could not fetch route weather. Check your connection or relay."
        }
    }

    private func hazardColor(_ level: String) -> Color {
        switch level.lowercased() {
        case "severe": return .red
        case "moderate": return .orange
        case "caution": return .yellow
        default: return .green
        }
    }

    private func tempString(_ c: Double) -> String {
        if tempUnit == TemperatureUnit.fahrenheit.rawValue {
            return "\(Int((c * 9 / 5 + 32).rounded()))°F"
        }
        return "\(Int(c.rounded()))°C"
    }

    private func windString(_ kmh: Double) -> String {
        if windUnit == WindUnit.mph.rawValue {
            return "\(Int((kmh * 0.621371).rounded())) mph"
        }
        return "\(Int(kmh.rounded())) km/h"
    }

    private func distanceString(_ km: Double) -> String {
        if distUnit == DistanceUnit.miles.rawValue {
            return "\(Int((km * 0.621371).rounded())) mi"
        }
        return "\(Int(km.rounded())) km"
    }
}

private struct TravelPlacePickerSheet: View {
    let title: String
    let allowCurrentLocation: Bool
    let savedPlaces: [SavedPlace]
    let onSelect: (SavedPlace?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [SavedPlace] = []
    @State private var searching = false
    private let search = PlaceSearch()

    var body: some View {
        NavigationStack {
            List {
                if allowCurrentLocation {
                    Button {
                        onSelect(nil)
                    } label: {
                        Label("Current Location", systemImage: "location.fill")
                    }
                }
                if !results.isEmpty {
                    Section("Search Results") {
                        ForEach(results) { p in
                            Button {
                                onSelect(p)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(p.name)
                                    if let d = p.detail {
                                        Text(d).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                if !savedPlaces.isEmpty {
                    Section("Saved Places") {
                        ForEach(savedPlaces) { p in
                            Button {
                                onSelect(p)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(p.name)
                                    if let d = p.detail {
                                        Text(d).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "City, postal code, or address")
            .task(id: query) {
                let q = query.trimmingCharacters(in: .whitespaces)
                guard q.count >= 2 else { results = []; return }
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                searching = true
                defer { searching = false }
                var found: [SavedPlace] = []
                if AddressSearch.looksLikeCode(q) {
                    found = await AddressSearch.search(q)
                }
                if found.isEmpty {
                    found = (try? await search.search(q)) ?? []
                }
                if found.isEmpty {
                    found = await AddressSearch.search(q)
                }
                if !Task.isCancelled { results = found }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

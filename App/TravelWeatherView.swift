import CoreLocation
import MapKit
import SwiftUI
import UserNotifications
import WeatherCore

@MainActor
private final class TravelLiveTracker: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var location: CLLocationCoordinate2D?
    @Published var heading: Double = 0
    @Published var isTracking = false

    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = 20
    }

    func start() {
        let status = manager.authorizationStatus
        if status == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        isTracking = true
        manager.startUpdatingLocation()
        if let loc = manager.location {
            location = loc.coordinate
            if loc.course >= 0 { heading = loc.course }
        }
    }

    func stop() {
        isTracking = false
        manager.stopUpdatingLocation()
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in
            self.location = loc.coordinate
            if loc.course >= 0 { self.heading = loc.course }
        }
    }
}

struct TravelWeatherView: View {
    let currentLocation: Coordinate?
    let currentPlaceName: String?
    @ObservedObject var places: SavedPlacesStore
    @Binding var pendingRoute: SavedTravelRoute?

    @State private var gpsLocation: Coordinate?
    @State private var originPlace: SavedPlace?
    @State private var viaPlace: SavedPlace?
    @State private var destPlace: SavedPlace?
    @State private var pickingFor: RouteEndpoint?
    @State private var selectedOffsetHours: Int = 0
    @State private var routeGeneration: Int = 0
    @State private var customDepartDate: Date?
    @State private var showingDepartPicker = false
    @State private var report: TravelWeatherReport?
    @State private var returnReport: TravelWeatherReport?
    @State private var selectedAltIndex: Int = 0
    @State private var roundTrip = false
    @State private var returnDelayHours: Int = 4
    @State private var loading = false
    @State private var refreshing = false
    @State private var errorMessage: String?
    @State private var mapPosition: MapCameraPosition = .automatic
    @State private var mapColorByTraffic = false
    @State private var followLive = false
    @State private var showingRadar = false
    @State private var scrubFraction: Double = 0
    @StateObject private var liveTracker = TravelLiveTracker()
    @State private var savedRoutes: [SavedTravelRoute] = Self.loadRoutes()

    @Environment(\.openURL) private var openURL
    @AppStorage(UnitSettings.temperatureKey) private var tempUnit = TemperatureUnit.celsius.rawValue
    @AppStorage(UnitSettings.windKey) private var windUnit = WindUnit.kmh.rawValue
    @AppStorage(UnitSettings.distanceKey) private var distUnit = DistanceUnit.km.rawValue

    private let client = TravelWeatherClient()
    static let savedRoutesKey = "savedTravelRoutesV1"
    static let reportCacheKey = "travelReportCacheV1"

    enum RouteEndpoint: String, Identifiable {
        case origin, via, destination
        var id: String { rawValue }
        var title: String {
            switch self {
            case .origin: return "Choose Origin"
            case .via: return "Choose Stopover"
            case .destination: return "Choose Destination"
            }
        }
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

                if !savedRoutes.isEmpty {
                    savedRoutesStrip
                }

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
                    if let alts = report.alternatives, alts.count > 1 {
                        alternativesStrip(alts)
                    }
                    if !report.depart_options.isEmpty {
                        departOptionsStrip(report)
                    }
                    routeMapCard(report)
                    previewScrubberCard(report)
                    if roundTrip, let ret = returnReport {
                        returnTripCard(ret)
                    }
                    if let alerts = report.weather_alerts, !alerts.isEmpty {
                        weatherAlertsCard(alerts)
                    }
                    if !report.incidents.isEmpty {
                        incidentsCard(report.incidents)
                    }
                    waypointsCard(activeWaypoints(report))
                } else {
                    emptyTravelCard
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .skyBackground(.partlyCloudy, isDay: true)
        .navigationTitle("Travel Weather")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if let pending = pendingRoute {
                applySavedRoute(pending)
                pendingRoute = nil
            }
            if let fresh = await LocationManager().currentCoordinate() {
                gpsLocation = fresh
            }
        }
        .onChange(of: pendingRoute) { _, newRoute in
            if let r = newRoute {
                applySavedRoute(r)
                pendingRoute = nil
            }
        }
        .onDisappear {
            liveTracker.stop()
            followLive = false
        }
        .onChange(of: liveTracker.location?.latitude) { _, _ in
            guard followLive, let loc = liveTracker.location else { return }
            withAnimation(.easeInOut(duration: 0.6)) {
                mapPosition = .camera(
                    MapCamera(
                        centerCoordinate: loc,
                        distance: 3500,
                        heading: liveTracker.heading,
                        pitch: 45
                    )
                )
            }
        }
        .sheet(isPresented: $showingRadar) {
            if let r = report, let mid = routeMidpoint(r) {
                NavigationStack {
                    RadarMapView(center: mid)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { showingRadar = false }
                            }
                        }
                }
                .tint(.blue)
            }
        }
        .sheet(isPresented: $showingDepartPicker) {
            DepartTimePickerSheet(
                initialDate: customDepartDate ?? Date().addingTimeInterval(3600),
                onApply: { picked in
                    customDepartDate = picked
                    showingDepartPicker = false
                    Task { await loadRoute() }
                }
            )
            .tint(.blue)
        }
        .sheet(item: $pickingFor) { endpoint in
            TravelPlacePickerSheet(
                title: endpoint.title,
                allowCurrentLocation: endpoint == .origin && (gpsLocation ?? currentLocation) != nil,
                savedPlaces: places.places
            ) { chosen in
                switch endpoint {
                case .origin: originPlace = chosen
                case .via: viaPlace = chosen
                case .destination: destPlace = chosen
                }
                pickingFor = nil
                Task { await loadRoute() }
            }
        }
    }

    private var emptyTravelCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "car.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(.white.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("Plan your drive")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Pick a destination above to check the route.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                }
            }

            Divider().overlay(.white.opacity(0.14))

            VStack(alignment: .leading, spacing: 9) {
                Label("Live traffic delays & road incidents", systemImage: "exclamationmark.triangle.fill")
                Label("Weather hazards along every town", systemImage: "cloud.rain.fill")
                Label("Best departure time comparisons", systemImage: "clock.arrow.2.circlepath")
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.88))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.14), lineWidth: 1))
    }

    private var routePickerCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                VStack(spacing: 4) {
                    Circle().fill(.green).frame(width: 9, height: 9)
                    RoundedRectangle(cornerRadius: 1)
                        .fill(.white.opacity(0.28))
                        .frame(width: 2, height: viaPlace == nil ? 22 : 52)
                    Image(systemName: "mappin.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.red)
                }
                .padding(.leading, 2)

                VStack(spacing: 8) {
                    Button { pickingFor = .origin } label: {
                        HStack(spacing: 8) {
                            Text(effectiveOrigin?.name ?? "Select origin")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(effectiveOrigin == nil ? .white.opacity(0.6) : .white)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.4))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)

                    if let v = viaPlace {
                        HStack(spacing: 8) {
                            Button { pickingFor = .via } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "pause.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.yellow)
                                    Text("Via: \(v.name)")
                                        .font(.subheadline)
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)

                            Button {
                                viaPlace = nil
                                Task { await loadRoute() }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.65))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
                    }

                    Button { pickingFor = .destination } label: {
                        HStack(spacing: 8) {
                            Text(destPlace?.name ?? "Where are you driving?")
                                .font(.subheadline.weight(destPlace == nil ? .regular : .medium))
                                .foregroundStyle(destPlace == nil ? .white.opacity(0.6) : .white)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "magnifyingglass")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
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
                        .frame(width: 34, height: 34)
                        .background(.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(destPlace == nil)
                .opacity(destPlace == nil ? 0.45 : 1)
            }

            Divider().overlay(.white.opacity(0.12))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach([0, 1, 2, 3], id: \.self) { offset in
                        let active = customDepartDate == nil && selectedOffsetHours == offset
                        Button {
                            customDepartDate = nil
                            selectedOffsetHours = offset
                            Task { await loadRoute() }
                        } label: {
                            Text(offset == 0 ? "Leave Now" : "+\(offset)h")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(active ? .black : .white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .background(active ? Color.white : .white.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        showingDepartPicker = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "calendar.badge.clock")
                                .font(.caption2)
                            Text(customDepartDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Pick Time")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(customDepartDate != nil ? .black : .white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(customDepartDate != nil ? Color.white : .white.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if viaPlace == nil {
                        Button {
                            pickingFor = .via
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.caption2)
                                Text("Stop")
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(.white.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        roundTrip.toggle()
                        Task { await loadRoute() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.caption2)
                            Text("Round Trip")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(roundTrip ? .black : .white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(roundTrip ? Color.white : .white.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if effectiveOrigin != nil && destPlace != nil {
                        Button {
                            Task { await loadRoute() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 30, height: 30)
                                .background(.white.opacity(0.14), in: Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .clipShape(Capsule())
        }
        .padding(12)
        .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.14), lineWidth: 1))
    }

    private var savedRoutesStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(savedRoutes) { route in
                    Button {
                        originPlace = SavedPlace(
                            name: route.originName,
                            detail: nil,
                            coordinate: Coordinate(latitude: route.originLat, longitude: route.originLon)
                        )
                        destPlace = SavedPlace(
                            name: route.destName,
                            detail: nil,
                            coordinate: Coordinate(latitude: route.destLat, longitude: route.destLon)
                        )
                        Task { await loadRoute() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: route.pinned ? "star.fill" : "clock")
                                .font(.caption2)
                                .foregroundStyle(route.pinned ? .yellow : .white.opacity(0.7))
                            Text("\(route.originName) → \(route.destName)")
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.22), in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.15), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            togglePin(route.id)
                        } label: {
                            Label(route.pinned ? "Unpin" : "Pin Route", systemImage: route.pinned ? "star.slash" : "star")
                        }
                        Button(role: .destructive) {
                            removeRoute(route.id)
                        } label: {
                            Label("Remove", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    private func activeAlt(_ r: TravelWeatherReport) -> TravelWeatherReport.AlternativeRoute? {
        guard let alts = r.alternatives, selectedAltIndex < alts.count else { return nil }
        return alts[selectedAltIndex]
    }

    private func activePolyline(_ r: TravelWeatherReport) -> [[Double]] {
        activeAlt(r)?.polyline ?? r.polyline
    }

    private func activeWaypoints(_ r: TravelWeatherReport) -> [TravelWeatherReport.Waypoint] {
        activeAlt(r)?.waypoints ?? r.waypoints
    }

    private func alternativesStrip(_ alts: [TravelWeatherReport.AlternativeRoute]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(alts) { alt in
                    let isSel = alt.index == selectedAltIndex
                    Button {
                        selectedAltIndex = alt.index
                        scrubFraction = 0
                        fitMapToRoute(alt.polyline)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(hazardColor(alt.worst_hazard_level))
                                    .frame(width: 8, height: 8)
                                Text(alt.label)
                                    .font(.caption.weight(.bold))
                                    .lineLimit(1)
                            }
                            Text("\(TravelFormatting.durationText(alt.duration_s)) · \(distanceString(alt.distance_km))")
                                .font(.caption2.weight(.semibold))
                                .opacity(0.9)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            Color.black.opacity(isSel ? 0.36 : 0.22),
                            in: RoundedRectangle(cornerRadius: 12)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(isSel ? .white.opacity(0.75) : .white.opacity(0.14), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func returnTripCard(_ ret: TravelWeatherReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Return Drive (+\(returnDelayHours)h)", systemImage: "arrow.uturn.backward")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                ForEach([2, 4, 6, 8], id: \.self) { h in
                    Button {
                        returnDelayHours = h
                        Task { await loadRoute() }
                    } label: {
                        Text("+\(h)h")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(returnDelayHours == h ? .black : .white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(returnDelayHours == h ? Color.white : .white.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 8) {
                Circle()
                    .fill(hazardColor(ret.summary.worst_hazard_level))
                    .frame(width: 9, height: 9)
                Text("\(TravelFormatting.durationText(ret.summary.duration_s)) · \(ret.summary.headline)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.9))
            }
        }
        .padding(14)
        .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.14), lineWidth: 1))
    }

    private func summaryCard(_ r: TravelWeatherReport) -> some View {
        let alt = activeAlt(r)
        let durS = alt?.duration_s ?? r.summary.duration_s
        let delayS = alt?.traffic_delay_s ?? r.summary.traffic_delay_s
        let distKm = alt?.distance_km ?? r.summary.distance_km
        let worstLvl = alt?.worst_hazard_level ?? r.summary.worst_hazard_level
        let headline = alt?.headline ?? r.summary.headline
        let hazardSummary = r.routeHazardSummary()
        let currentRouteId = activeRouteId()
        let isPinned = currentRouteId.flatMap { id in savedRoutes.first(where: { $0.id == id })?.pinned } ?? false
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(TravelFormatting.durationText(durS))
                            .font(.title.bold())
                            .foregroundStyle(.white)
                        Text(distanceString(distKm))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    if let delay = TravelFormatting.delayText(delayS) {
                        Text(delay)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.orange, in: Capsule())
                    }
                }
                Spacer()
                if refreshing {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white.opacity(0.8))
                }
                HStack(spacing: 6) {
                    if let id = currentRouteId {
                        Button {
                            togglePin(id)
                        } label: {
                            Image(systemName: isPinned ? "star.fill" : "star")
                                .font(.subheadline)
                                .foregroundStyle(isPinned ? .yellow : .white.opacity(0.88))
                                .frame(width: 32, height: 32)
                                .background(.white.opacity(0.12), in: Circle())
                        }
                        .buttonStyle(.plain)
                    }
                    if let o = effectiveOrigin, let d = destPlace {
                        ShareLink(item: shareSummaryText(origin: o.name, dest: d.name, report: r)) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.88))
                                .frame(width: 32, height: 32)
                                .background(.white.opacity(0.12), in: Circle())
                        }
                        .buttonStyle(.plain)

                        Menu {
                            Button {
                                let u = "https://maps.apple.com/?saddr=\(o.coord.latitude),\(o.coord.longitude)&daddr=\(d.coordinate.latitude),\(d.coordinate.longitude)&dirflg=d"
                                if let url = URL(string: u) { openURL(url) }
                            } label: {
                                Label("Open in Apple Maps", systemImage: "map.fill")
                            }
                            Button {
                                let u = "https://www.google.com/maps/dir/?api=1&origin=\(o.coord.latitude),\(o.coord.longitude)&destination=\(d.coordinate.latitude),\(d.coordinate.longitude)&travelmode=driving"
                                if let url = URL(string: u) { openURL(url) }
                            } label: {
                                Label("Open in Google Maps", systemImage: "location.north.line.fill")
                            }
                        } label: {
                            Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                                .font(.subheadline)
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(.white.opacity(0.18), in: Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 8) {
                Text(worstLvl.capitalized)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(hazardColor(worstLvl), in: Capsule())
                Text(headline)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
            }

            if let hazardSummary {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(hazardColor(worstLvl))
                    Text(hazardSummary)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.92))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(hazardColor(worstLvl).opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(hazardColor(worstLvl).opacity(0.35), lineWidth: 1))
            }

            if let provider = r.provider {
                Text("Routing: \(provider) · Incidents: \(r.incidents_source ?? "HERE") · Towns: GeoNames")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .padding(14)
        .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.14), lineWidth: 1))
    }

    private func departOptionsStrip(_ r: TravelWeatherReport) -> some View {
        let options = r.depart_options
        let comparisons = Dictionary(uniqueKeysWithValues: r.departureComparisons().map { ($0.offsetHours, $0) })
        let nowOpt = options.first(where: { $0.offset_hours == 0 })
        let bestOpt = options.min(by: {
            let r0 = TravelFormatting.hazardRank($0.hazard_level)
            let r1 = TravelFormatting.hazardRank($1.hazard_level)
            if r0 != r1 { return r0 < r1 }
            if $0.duration_s != $1.duration_s { return $0.duration_s < $1.duration_s }
            return $0.offset_hours < $1.offset_hours
        })
        let showBest = bestOpt != nil && nowOpt != nil && bestOpt!.offset_hours > 0 &&
            TravelFormatting.hazardRank(bestOpt!.hazard_level) < TravelFormatting.hazardRank(nowOpt!.hazard_level)
        let bestSummary: String? = {
            if let bestOpt, showBest, let c = comparisons[bestOpt.offset_hours] { return c.summary }
            return r.departureComparisons().first(where: { $0.arrivalDeltaMinutes <= -3 })?.summary
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Departure Timing", systemImage: "clock.arrow.2.circlepath")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Text("Compare leaving later")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.65))
            }

            HStack(spacing: 8) {
                ForEach(options) { opt in
                    let isSelected = customDepartDate == nil && opt.offset_hours == selectedOffsetHours
                    let isBest = showBest && opt.offset_hours == bestOpt?.offset_hours
                    let deltaMin = comparisons[opt.offset_hours]?.arrivalDeltaMinutes
                    Button {
                        customDepartDate = nil
                        selectedOffsetHours = opt.offset_hours
                        Task { await loadRoute() }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(hazardColor(opt.hazard_level))
                                    .frame(width: 8, height: 8)
                                Text(opt.offset_hours == 0 ? "Now" : "+\(opt.offset_hours)h")
                                    .font(.caption.weight(.bold))
                                    .lineLimit(1)
                                if isBest {
                                    Text("Best")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.green, in: Capsule())
                                }
                            }
                            Text(TravelFormatting.durationText(opt.duration_s))
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            if let deltaMin, opt.offset_hours != 0 {
                                let deltaText = deltaMin <= -2 ? "\(-deltaMin)m faster" : (deltaMin >= 2 ? "+\(deltaMin)m slower" : "Same time")
                                let deltaColor: Color = deltaMin <= -2 ? .green : (deltaMin >= 2 ? .orange : .white.opacity(0.65))
                                Text(deltaText)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(deltaColor)
                                    .lineLimit(1)
                            } else {
                                Text(opt.hazard_tags.first ?? "Clear")
                                    .font(.caption2)
                                    .lineLimit(1)
                                    .opacity(0.75)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .background(
                            Color.white.opacity(isSelected ? 0.2 : 0.08),
                            in: RoundedRectangle(cornerRadius: 12)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(isSelected ? .white.opacity(0.75) : .white.opacity(0.12), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            if let bestSummary {
                Text(bestSummary)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .padding(14)
        .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.14), lineWidth: 1))
    }

    private func routeMapCard(_ r: TravelWeatherReport) -> some View {
        let poly = activePolyline(r)
        let wps = activeWaypoints(r)
        let coords = poly.compactMap { pair -> CLLocationCoordinate2D? in
            guard pair.count >= 2 else { return nil }
            return CLLocationCoordinate2D(latitude: pair[0], longitude: pair[1])
        }
        let worstLvl = activeAlt(r)?.worst_hazard_level ?? r.summary.worst_hazard_level
        let delayS = activeAlt(r)?.traffic_delay_s ?? r.summary.traffic_delay_s
        let lineColor: Color = mapColorByTraffic
            ? (delayS >= 600 ? .red : (delayS >= 180 ? .orange : .green))
            : hazardColor(worstLvl)

        return ZStack(alignment: .topTrailing) {
            Map(position: $mapPosition) {
                UserAnnotation()
                if coords.count >= 2 {
                    MapPolyline(coordinates: coords)
                        .stroke(lineColor, lineWidth: 5)
                }
                ForEach(wps) { wp in
                    Marker(wp.name, coordinate: CLLocationCoordinate2D(latitude: wp.lat, longitude: wp.lon))
                        .tint(hazardColor(wp.hazard_level))
                }
                if let v = viaPlace {
                    Marker("Stop: \(v.name)", systemImage: "pause.circle.fill", coordinate: CLLocationCoordinate2D(latitude: v.coordinate.latitude, longitude: v.coordinate.longitude))
                        .tint(.yellow)
                }
                if scrubFraction > 0, let pt = scrubPoint(r) {
                    Annotation("Preview", coordinate: pt.coord) {
                        Image(systemName: "car.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(Color.blue, in: Circle())
                            .overlay(Circle().stroke(.white, lineWidth: 2))
                    }
                }
                if mapColorByTraffic {
                    ForEach(r.incidents.prefix(6)) { inc in
                        Marker(inc.type, systemImage: "exclamationmark.triangle.fill", coordinate: CLLocationCoordinate2D(latitude: inc.lat, longitude: inc.lon))
                            .tint(inc.road_closed ? .red : .orange)
                    }
                }
            }
            .frame(height: followLive ? 320 : 230)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .animation(.easeInOut(duration: 0.25), value: followLive)

            if followLive, let progress = liveProgress(r) {
                VStack {
                    Spacer()
                    HStack(spacing: 8) {
                        Image(systemName: "car.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                        Text("\(distanceString(progress.remainingKm)) left · \(TravelFormatting.durationText(progress.remainingSeconds))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                        if let nextName = progress.nextWaypoint {
                            Text("→ \(nextName)")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.8))
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.72), in: Capsule())
                    .padding(10)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 6) {
                Button {
                    followLive.toggle()
                    if followLive {
                        liveTracker.start()
                        if let loc = liveTracker.location ?? (gpsLocation.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }) {
                            withAnimation(.easeInOut(duration: 0.5)) {
                                mapPosition = .camera(
                                    MapCamera(
                                        centerCoordinate: loc,
                                        distance: 3500,
                                        heading: liveTracker.heading,
                                        pitch: 45
                                    )
                                )
                            }
                        }
                    } else {
                        liveTracker.stop()
                        fitMapToRoute(r.polyline)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: followLive ? "location.fill" : "location")
                            .font(.caption2)
                        Text(followLive ? "Following" : "Follow")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(followLive ? .black : .white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(followLive ? Color.white : .black.opacity(0.65), in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    showingRadar = true
                } label: {
                    Label("Radar", systemImage: "dot.radiowaves.left.and.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.65), in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    mapColorByTraffic.toggle()
                } label: {
                    Text(mapColorByTraffic ? "Traffic" : "Weather")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.65), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(10)
        }
    }

    private func previewScrubberCard(_ r: TravelWeatherReport) -> some View {
        let pt = scrubPoint(r)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Preview Drive", systemImage: "car.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                if let pt {
                    let etaText = Date(timeIntervalSince1970: pt.etaEpoch).formatted(date: .omitted, time: .shortened)
                    let tempText = pt.waypoint?.weather?.temperature_c.map { " · \(tempString($0))" } ?? ""
                    Text("\(pt.waypoint?.name ?? "En route") · \(etaText)\(tempText)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
            }
            Slider(value: $scrubFraction, in: 0...1)
                .tint(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.14), lineWidth: 1))
    }

    private func scrubPoint(_ r: TravelWeatherReport) -> (coord: CLLocationCoordinate2D, etaEpoch: Double, waypoint: TravelWeatherReport.Waypoint?)? {
        guard r.polyline.count >= 2 else { return nil }
        let idx = min(r.polyline.count - 1, max(0, Int((scrubFraction * Double(r.polyline.count - 1)).rounded())))
        let p = r.polyline[idx]
        guard p.count >= 2 else { return nil }
        let distKm = r.summary.distance_km * scrubFraction
        let startEpoch = r.waypoints.first?.eta_epoch ?? Date().timeIntervalSince1970
        let eta = startEpoch + Double(r.summary.duration_s) * scrubFraction
        let nearestWp = r.waypoints.min(by: { abs($0.distance_km - distKm) < abs($1.distance_km - distKm) })
        return (CLLocationCoordinate2D(latitude: p[0], longitude: p[1]), eta, nearestWp)
    }

    private func applySavedRoute(_ route: SavedTravelRoute) {
        originPlace = SavedPlace(
            name: route.originName,
            detail: nil,
            coordinate: Coordinate(latitude: route.originLat, longitude: route.originLon)
        )
        destPlace = SavedPlace(
            name: route.destName,
            detail: nil,
            coordinate: Coordinate(latitude: route.destLat, longitude: route.destLon)
        )
        Task { await loadRoute() }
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
        .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.14), lineWidth: 1))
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
        .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.14), lineWidth: 1))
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
                            if let elev = wp.elevation_m, elev >= 500 {
                                Text("\(elev) m")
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
        .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.14), lineWidth: 1))
    }

    private func loadRoute() async {
        guard let o = effectiveOrigin, let d = destPlace else { return }
        routeGeneration += 1
        let gen = routeGeneration
        if viaPlace == nil, selectedOffsetHours == 0, customDepartDate == nil,
           let id = activeRouteId(), let cached = Self.loadCachedReport(id: id) {
            report = cached
            fitMapToRoute(cached.polyline)
            refreshing = true
        } else {
            loading = true
        }
        errorMessage = nil
        defer {
            if gen == routeGeneration {
                loading = false
                refreshing = false
            }
        }
        let departEpoch: Double? = if let custom = customDepartDate {
            custom.timeIntervalSince1970
        } else if selectedOffsetHours > 0 {
            Date().timeIntervalSince1970 + Double(selectedOffsetHours * 3600)
        } else {
            nil
        }
        do {
            let loaded = try await client.fetch(
                originLat: o.coord.latitude,
                originLon: o.coord.longitude,
                destLat: d.coordinate.latitude,
                destLon: d.coordinate.longitude,
                viaLat: viaPlace?.coordinate.latitude,
                viaLon: viaPlace?.coordinate.longitude,
                departEpoch: departEpoch,
                compare: true
            )
            guard gen == routeGeneration else { return }
            report = loaded
            selectedAltIndex = 0
            scrubFraction = 0
            fitMapToRoute(loaded.polyline)
            rememberRoute(originName: o.name, originCoord: o.coord, destName: d.name, destCoord: d.coordinate)
            if viaPlace == nil, selectedOffsetHours == 0, customDepartDate == nil, let id = activeRouteId() {
                Self.saveCachedReport(loaded, id: id)
            }
            if let id = activeRouteId(), savedRoutes.first(where: { $0.id == id })?.pinned == true {
                AlertNotifier.notifyIfCommuteHazard(routeId: id, origin: o.name, dest: d.name, report: loaded)
            }
            if roundTrip {
                let retDepart = (departEpoch ?? Date().timeIntervalSince1970) + Double(returnDelayHours * 3600)
                let retLoaded = try? await client.fetch(
                    originLat: d.coordinate.latitude,
                    originLon: d.coordinate.longitude,
                    destLat: o.coord.latitude,
                    destLon: o.coord.longitude,
                    departEpoch: retDepart,
                    compare: false
                )
                guard gen == routeGeneration else { return }
                returnReport = retLoaded
            } else {
                returnReport = nil
            }
        } catch {
            if gen == routeGeneration, report == nil {
                errorMessage = "Could not fetch route weather. Check your connection or relay."
            }
        }
    }

    private func routeMidpoint(_ r: TravelWeatherReport) -> Coordinate? {
        guard !r.polyline.isEmpty else { return nil }
        let p = r.polyline[r.polyline.count / 2]
        guard p.count >= 2 else { return nil }
        return Coordinate(latitude: p[0], longitude: p[1])
    }

    static func loadCachedReport(id: String) -> TravelWeatherReport? {
        guard let data = UserDefaults.standard.data(forKey: reportCacheKey),
              let dict = try? JSONDecoder().decode([String: TravelWeatherReport].self, from: data) else { return nil }
        return dict[id]
    }

    static func saveCachedReport(_ report: TravelWeatherReport, id: String) {
        var dict: [String: TravelWeatherReport] = [:]
        if let data = UserDefaults.standard.data(forKey: reportCacheKey),
           let existing = try? JSONDecoder().decode([String: TravelWeatherReport].self, from: data) {
            dict = existing
        }
        dict[id] = report
        if dict.count > 6, let oldestKey = dict.keys.first(where: { $0 != id }) {
            dict.removeValue(forKey: oldestKey)
        }
        if let data = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(data, forKey: reportCacheKey)
        }
    }

    private func fitMapToRoute(_ polyline: [[Double]]) {
        let coords = polyline.compactMap { p -> CLLocationCoordinate2D? in
            guard p.count >= 2 else { return nil }
            return CLLocationCoordinate2D(latitude: p[0], longitude: p[1])
        }
        guard !coords.isEmpty else { return }
        let lats = coords.map(\.latitude)
        let lons = coords.map(\.longitude)
        let minLat = lats.min()!, maxLat = lats.max()!
        let minLon = lons.min()!, maxLon = lons.max()!
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
        let span = MKCoordinateSpan(
            latitudeDelta: max(0.04, (maxLat - minLat) * 1.4),
            longitudeDelta: max(0.04, (maxLon - minLon) * 1.4)
        )
        mapPosition = .region(MKCoordinateRegion(center: center, span: span))
    }

    private func activeRouteId() -> String? {
        guard let o = effectiveOrigin, let d = destPlace else { return nil }
        return SavedTravelRoute(
            originName: o.name, originLat: o.coord.latitude, originLon: o.coord.longitude,
            destName: d.name, destLat: d.coordinate.latitude, destLon: d.coordinate.longitude
        ).id
    }

    private func rememberRoute(originName: String, originCoord: Coordinate, destName: String, destCoord: Coordinate) {
        let existingPin = savedRoutes.first(where: {
            $0.id == SavedTravelRoute(
                originName: originName, originLat: originCoord.latitude, originLon: originCoord.longitude,
                destName: destName, destLat: destCoord.latitude, destLon: destCoord.longitude
            ).id
        })?.pinned ?? false
        let entry = SavedTravelRoute(
            originName: originName, originLat: originCoord.latitude, originLon: originCoord.longitude,
            destName: destName, destLat: destCoord.latitude, destLon: destCoord.longitude,
            pinned: existingPin
        )
        var next = savedRoutes.filter { $0.id != entry.id }
        next.insert(entry, at: 0)
        next.sort { $0.pinned && !$1.pinned }
        if next.count > 6 { next = Array(next.prefix(6)) }
        savedRoutes = next
        Self.saveRoutes(next)
    }

    private func togglePin(_ id: String) {
        var next = savedRoutes.map { r -> SavedTravelRoute in
            guard r.id == id else { return r }
            var copy = r
            copy.pinned.toggle()
            return copy
        }
        next.sort { $0.pinned && !$1.pinned }
        savedRoutes = next
        Self.saveRoutes(next)
    }

    private func removeRoute(_ id: String) {
        savedRoutes.removeAll { $0.id == id }
        Self.saveRoutes(savedRoutes)
    }

    private static func loadRoutes() -> [SavedTravelRoute] {
        guard let data = UserDefaults.standard.data(forKey: savedRoutesKey),
              let decoded = try? JSONDecoder().decode([SavedTravelRoute].self, from: data) else { return [] }
        return decoded
    }

    private static func saveRoutes(_ routes: [SavedTravelRoute]) {
        if let data = try? JSONEncoder().encode(routes) {
            UserDefaults.standard.set(data, forKey: savedRoutesKey)
        }
    }

    private func shareSummaryText(origin: String, dest: String, report: TravelWeatherReport) -> String {
        let dur = TravelFormatting.durationText(report.summary.duration_s)
        let dist = distanceString(report.summary.distance_km)
        let delay = TravelFormatting.delayText(report.summary.traffic_delay_s).map { " (\($0))" } ?? ""
        return "\(origin) → \(dest): \(dur)\(delay), \(dist) — \(report.summary.headline)"
    }

    private func liveProgress(_ r: TravelWeatherReport) -> (remainingKm: Double, remainingSeconds: Int, nextWaypoint: String?)? {
        guard let cur = liveTracker.location ?? (gpsLocation.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }),
              r.polyline.count >= 2 else { return nil }
        let curLoc = CLLocation(latitude: cur.latitude, longitude: cur.longitude)
        var bestIdx = 0
        var bestDist = Double.greatestFiniteMagnitude
        for (i, p) in r.polyline.enumerated() where p.count >= 2 {
            let d = curLoc.distance(from: CLLocation(latitude: p[0], longitude: p[1]))
            if d < bestDist {
                bestDist = d
                bestIdx = i
            }
        }
        let fracDone = Double(bestIdx) / Double(max(1, r.polyline.count - 1))
        let remFrac = max(0, 1 - fracDone)
        let remKm = r.summary.distance_km * remFrac
        let remSec = Int((Double(r.summary.duration_s) * remFrac).rounded())
        let doneKm = r.summary.distance_km * fracDone
        let nextWp = r.waypoints.first(where: { $0.distance_km > doneKm + 1.0 })?.name
        return (remKm, remSec, nextWp)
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
        if distUnit == DistanceUnit.mi.rawValue {
            return "\(Int((km / 1.609344).rounded())) mi"
        }
        return "\(Int(km.rounded())) km"
    }
}

private struct DepartTimePickerSheet: View {
    let initialDate: Date
    let onApply: (Date) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var date: Date

    init(initialDate: Date, onApply: @escaping (Date) -> Void) {
        self.initialDate = initialDate
        self.onApply = onApply
        self._date = State(initialValue: initialDate)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                DatePicker(
                    "Departure",
                    selection: $date,
                    in: Date()...Date().addingTimeInterval(7 * 86400),
                    displayedComponents: [.date, .hourAndMinute]
                )
                .datePickerStyle(.graphical)
                .padding(.horizontal)
                Spacer()
            }
            .navigationTitle("Departure Time")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") { onApply(date) }
                        .fontWeight(.semibold)
                }
            }
        }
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
                            .foregroundStyle(.primary)
                    }
                }
                if !results.isEmpty {
                    Section("Search Results") {
                        ForEach(results) { p in
                            Button {
                                onSelect(p)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(p.name).foregroundStyle(.primary)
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
                                    Text(p.name).foregroundStyle(.primary)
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
        .tint(.blue)
    }
}

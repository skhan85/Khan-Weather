import SwiftUI

/// Khan Weather for Apple TV: one big-screen dashboard for the room, fed by the same forecast,
/// stations, radar and alerts as the iPhone app (`WeatherViewModel` in Shared/).
@main
struct KhanWeatherTVApp: App {
    var body: some Scene {
        WindowGroup {
            TVDashboard()
                .preferredColorScheme(.dark)
        }
    }
}

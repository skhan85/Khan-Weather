import Foundation
import WeatherCore

/// The TV's place. An Apple TV has no GPS and often no location at all, so the room's place is
/// chosen once (Change place) and kept; until then the TV's own location is tried, then its
/// internet connection (TVApproximatePlace), then Toronto.
enum TVPlace {
    private static let key = "tvPlace"

    static var saved: SavedPlace? {
        get {
            guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
            return try? JSONDecoder().decode(SavedPlace.self, from: data)
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }
}

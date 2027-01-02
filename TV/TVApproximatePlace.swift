import Foundation
import WeatherCore

/// Where the TV is, roughly, from its internet connection. Apple TVs and Android TV boxes have no
/// GPS and often can't place themselves at all; without this the dashboard fell back to Toronto.
/// City-level only (usually right town, sometimes the provider's nearest hub), so it's used only
/// when the TV's own location gives nothing, is labelled "approximate", and is never saved as the
/// room's place. ipwho.is: free, no key, HTTPS, 1,000 lookups a day per address.
enum TVApproximatePlace {
    private static let key = "tvApproximatePlace"
    private static let savedAtKey = "tvApproximatePlaceAt"
    /// An address rarely moves; look it up again once a day.
    private static let maxAge: TimeInterval = 24 * 3600

    static func lookUp(loader: @escaping PlaceSearch.DataLoader = { try await URLSession.shared.data(for: $0) }) async -> SavedPlace? {
        if let cached = cached { return cached }
        guard let url = URL(string: "https://ipwho.is/?fields=success,city,region,country,latitude,longitude") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await loader(request),
              (response as? HTTPURLResponse)?.statusCode ?? 200 == 200,
              let place = parse(data) else { return nil }
        if let encoded = try? JSONEncoder().encode(place) {
            UserDefaults.standard.set(encoded, forKey: key)
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: savedAtKey)
        }
        return place
    }

    private static var cached: SavedPlace? {
        let at = UserDefaults.standard.double(forKey: savedAtKey)
        guard at > 0, Date().timeIntervalSince1970 - at < maxAge,
              let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(SavedPlace.self, from: data)
    }

    static func parse(_ data: Data) -> SavedPlace? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (o["success"] as? Bool) != false,
              let lat = (o["latitude"] as? NSNumber)?.doubleValue,
              let lon = (o["longitude"] as? NSNumber)?.doubleValue,
              abs(lat) <= 90, abs(lon) <= 180, !(lat == 0 && lon == 0) else { return nil }
        let city = (o["city"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let region = (o["region"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let country = (o["country"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        guard let name = city ?? region ?? country else { return nil }
        let detail = [region, country].compactMap { $0 }.filter { $0 != name }.joined(separator: ", ")
        // A fixed id, so the forecast cache treats repeat lookups as the same place.
        return SavedPlace(id: UUID(uuidString: "5E7A7E00-0000-4000-8000-00000000A1B2")!,
                          name: name, detail: detail.isEmpty ? nil : detail,
                          coordinate: Coordinate(latitude: lat, longitude: lon))
    }
}

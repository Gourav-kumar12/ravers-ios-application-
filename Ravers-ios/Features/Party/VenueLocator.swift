//
//  VenueLocator.swift
//  Raverse-ios
//
//  Parties carry a venue name and city but no coordinates, so the party map looks each venue up with
//  Apple Maps search and keeps the answers on disk. A venue Maps can't find (or finds in another
//  city) falls back to the city centre and is marked approximate.
//
import CoreLocation
import MapKit

struct VenueSpot: Codable, Hashable {
    let latitude: Double
    let longitude: Double
    /// False when only the city was found, so the pin sits near the city centre.
    let exact: Bool

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

@MainActor
enum VenueLocator {
    /// India, for biasing searches.
    private static let india = MKCoordinateRegion(center: .init(latitude: 22.5, longitude: 79),
                                                  span: .init(latitudeDelta: 30, longitudeDelta: 30))
    /// How far a venue may be from its city's centre before the match is treated as wrong.
    private static let maxVenueDistance: CLLocationDistance = 60_000

    private static var cacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("venue-spots.v1.json")
    }
    private static var cache: [String: VenueSpot] = {
        guard let url = cacheURL, let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: VenueSpot].self, from: data)) ?? [:]
    }()

    private static func venueKey(_ event: Event) -> String {
        "venue|\(CityCatalog.key(event.venue))|\(CityCatalog.key(CityCatalog.canonical(event.city)))"
    }
    private static func cityKey(_ city: String) -> String { "city|\(CityCatalog.key(CityCatalog.canonical(city)))" }

    /// A spot already looked up, without searching.
    static func cached(_ event: Event) -> VenueSpot? { cache[venueKey(event)] }

    /// The venue's spot: from the cache, else from Maps search. Nil only when even the city can't be found.
    static func locate(_ event: Event) async -> VenueSpot? {
        if let hit = cache[venueKey(event)] { return hit }
        guard let city = await cityCentre(event.city) else { return nil }

        var spot = VenueSpot(latitude: city.latitude, longitude: city.longitude, exact: false)
        let venue = event.venue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !venue.isEmpty {
            let near = MKCoordinateRegion(center: city, span: .init(latitudeDelta: 0.6, longitudeDelta: 0.6))
            if let found = await search("\(venue), \(CityCatalog.canonical(event.city))", in: near),
               CLLocation(latitude: found.latitude, longitude: found.longitude)
                .distance(from: CLLocation(latitude: city.latitude, longitude: city.longitude)) <= maxVenueDistance {
                spot = VenueSpot(latitude: found.latitude, longitude: found.longitude, exact: true)
            }
        }
        store(spot, for: venueKey(event))
        return spot
    }

    /// The centre of a city, e.g. for framing the map on the picked city.
    static func cityCentre(_ city: String) async -> CLLocationCoordinate2D? {
        let key = cityKey(city)
        if let hit = cache[key] { return hit.coordinate }
        let name = CityCatalog.canonical(city)
        // "Delhi-NCR" isn't a place Maps knows; search Delhi itself.
        let query = name == "Delhi-NCR" ? "New Delhi, India" : "\(name), India"
        guard let found = await search(query, in: india) else { return nil }
        store(VenueSpot(latitude: found.latitude, longitude: found.longitude, exact: false), for: key)
        return found
    }

    private static func search(_ query: String, in region: MKCoordinateRegion) async -> CLLocationCoordinate2D? {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = region
        guard let response = try? await MKLocalSearch(request: request).start() else { return nil }
        return response.mapItems.first?.location.coordinate
    }

    private static func store(_ spot: VenueSpot, for key: String) {
        cache[key] = spot
        guard let url = cacheURL, let data = try? JSONEncoder().encode(cache) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

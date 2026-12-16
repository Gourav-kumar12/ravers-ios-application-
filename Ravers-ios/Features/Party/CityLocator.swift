//
//  CityLocator.swift
//  Raverse-ios
//
//  "Auto detect my location": asks for When-In-Use location once, takes one coarse fix and turns it
//  into a city name. Nothing is stored or sent anywhere.
//
import CoreLocation
import MapKit

@MainActor
final class CityLocator: NSObject, CLLocationManagerDelegate {
    enum Failure: LocalizedError {
        case denied, noFix, noCity

        var errorDescription: String? {
            switch self {
            case .denied: "Location is off for RAVERS.IN. Turn it on in Settings, or pick your city below."
            case .noFix: "Couldn't find where you are right now. Pick your city below."
            case .noCity: "Couldn't work out your city. Pick it below."
            }
        }
    }

    private let manager = CLLocationManager()
    private var authWaiter: CheckedContinuation<CLAuthorizationStatus, Never>?
    private var fixWaiter: CheckedContinuation<CLLocation, Error>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    /// The city the phone is in, e.g. "Bengaluru" or "Gurugram".
    func detectCity() async throws -> String {
        var status = manager.authorizationStatus
        if status == .notDetermined {
            status = await withCheckedContinuation { waiter in
                authWaiter = waiter
                manager.requestWhenInUseAuthorization()
            }
        }
        guard status == .authorizedWhenInUse || status == .authorizedAlways else { throw Failure.denied }

        let location: CLLocation
        do {
            location = try await withCheckedThrowingContinuation { waiter in
                fixWaiter = waiter
                manager.requestLocation()
            }
        } catch {
            throw Failure.noFix
        }

        guard let request = MKReverseGeocodingRequest(location: location),
              let item = try? await request.mapItems.first,
              let city = item.addressRepresentations?.cityName, !city.isEmpty else {
            throw Failure.noCity
        }
        return city
    }

    // MARK: CLLocationManagerDelegate

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        guard status != .notDetermined else { return }
        Task { @MainActor in
            authWaiter?.resume(returning: status)
            authWaiter = nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in
            fixWaiter?.resume(returning: location)
            fixWaiter = nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            fixWaiter?.resume(throwing: error)
            fixWaiter = nil
        }
    }
}

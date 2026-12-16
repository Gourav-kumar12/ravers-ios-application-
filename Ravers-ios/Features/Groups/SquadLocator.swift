//
//  SquadLocator.swift
//  One location fix for "share my location" in Offline Groups. GPS works without internet.
//

import CoreLocation

@MainActor
final class SquadLocator: NSObject, CLLocationManagerDelegate {
    enum Failure: LocalizedError {
        case denied, unavailable
        var errorDescription: String? {
            switch self {
            case .denied: "Allow location for Ravers in Settings to share where you are."
            case .unavailable: "Couldn't find your location. Step outside or try again in a moment."
            }
        }
    }

    private let manager = CLLocationManager()
    private var waiting: CheckedContinuation<CLLocation, Error>?
    private var asking: CheckedContinuation<Void, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    /// Asks for permission when needed, then returns one fresh fix.
    func current() async throws -> CLLocation {
        if manager.authorizationStatus == .notDetermined {
            await withCheckedContinuation { asking = $0; manager.requestWhenInUseAuthorization() }
        }
        switch manager.authorizationStatus {
        case .denied, .restricted: throw Failure.denied
        default: break
        }
        if let last = manager.location, last.timestamp.timeIntervalSinceNow > -30, last.horizontalAccuracy <= 50 { return last }
        return try await withCheckedThrowingContinuation { c in
            waiting?.resume(throwing: Failure.unavailable)
            waiting = c
            manager.requestLocation()
        }
    }

    /// The last known fix, if any (for distances on the map).
    var last: CLLocation? { manager.location }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            guard manager.authorizationStatus != .notDetermined else { return }
            self.asking?.resume(); self.asking = nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let fix = locations.last else { return }
        Task { @MainActor in self.waiting?.resume(returning: fix); self.waiting = nil }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.waiting?.resume(throwing: Failure.unavailable); self.waiting = nil }
    }
}

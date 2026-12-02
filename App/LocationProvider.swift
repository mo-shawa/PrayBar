import CoreLocation
import Foundation
import PrayBarCore

// CLLocationManager delivers to the run loop on which the manager was created.
@MainActor
final class LocationProvider: NSObject, @preconcurrency CLLocationManagerDelegate {
    private(set) var state: LocationRequestState
    enum Change { case checkingOrFailed, measured, trustChanged }
    var onChange: ((Change) -> Void)?
    // The manager and timeout share the lifetime of one lookup, including cancellation.
    private final class Lookup {
        let manager = CLLocationManager()
        var timeout: Timer?
        var requestedFix = false
        deinit { timeout?.invalidate(); manager.stopUpdatingLocation() }
    }
    private var lookup: Lookup?
    private var requestZone = TimeZone.current

    private(set) var permissionBlocked = false
    var accessIsBlocked: () -> Bool = {
        guard CLLocationManager.locationServicesEnabled() else { return true }
        switch CLLocationManager().authorizationStatus {
        case .denied, .restricted: return true
        case .notDetermined, .authorized, .authorizedAlways, .authorizedWhenInUse: return false
        @unknown default: return true
        }
    }

    func recheckPermission() { permissionBlocked = accessIsBlocked() }

    private let servicesEnabled: () -> Bool

    init(cache: LocationFix?, servicesEnabled: @escaping () -> Bool = CLLocationManager.locationServicesEnabled) {
        self.servicesEnabled = servicesEnabled
        state = LocationRequestState(cache: cache)
        super.init()
    }

#if DEBUG
    // Test builds only: answer lookups with a chosen place, or fail them, so detection can be
    // tried without travelling. The fix is tagged with the Mac's time zone, as a real one is.
    enum TestLocation: Equatable { case place(GeoPoint), failing }
    var testLocation: TestLocation?
#endif

    func observeZone(_ zone: TimeZone) {
        if state.observe(zone: zone) {
            stop()
            onChange?(.trustChanged)
        }
    }

    func confirmZone(for fix: LocationFix) {
        if state.confirmZone(for: fix, zone: .current, now: Date()) { onChange?(.trustChanged) }
    }

    func beginLookup(in zone: TimeZone) -> UInt64? {
        observeZone(zone)
        guard let id = state.begin() else { return nil }
        permissionBlocked = false
        requestZone = zone
        onChange?(.checkingOrFailed)
        return id
    }

    func refresh() {
        guard let id = beginLookup(in: .current) else { return }
#if DEBUG
        if let test = testLocation {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.state.activeID == id else { return }
                switch test {
                case .place(let point):
                    self.finish(id: id, fix: LocationFix(point: point, acquiredAt: Date(), timeZoneIdentifier: TimeZone.current.identifier))
                case .failing: self.finish(id: id, failure: "Location lookup failed.")
                }
            }
            return
        }
#endif
        guard servicesEnabled() else {
            finish(id: id, failure: "Location Services are disabled.", retryable: false)
            return
        }
        // A fresh manager gives obsolete delegate callbacks an identity we can reject.
        let lookup = Lookup()
        self.lookup = lookup
        let manager = lookup.manager
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        manager.delegate = self
        let timer = Timer(timeInterval: LocationRequestState.timeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(id: id, failure: "Location lookup timed out.") }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        lookup.timeout = timer
        handleAuthorization(manager)
    }

    func cancel() {
        state.cancel()
        stop()
    }

    private func stop() {
        lookup?.manager.delegate = nil
        lookup = nil
    }

    private func handleAuthorization(_ manager: CLLocationManager) {
        guard manager === lookup?.manager, let id = state.activeID else { return }
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorized, .authorizedAlways, .authorizedWhenInUse:
            if let lookup, !lookup.requestedFix { lookup.requestedFix = true; manager.startUpdatingLocation() }
        case .denied: finish(id: id, failure: "Location permission denied.", retryable: false)
        case .restricted: finish(id: id, failure: "Location permission restricted.", retryable: false)
        @unknown default: finish(id: id, failure: "Location authorization unavailable.")
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { handleAuthorization(manager) }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === lookup?.manager, let id = state.activeID else { return }
        receive(locations, for: id, now: Date())
    }

    func receive(_ locations: [CLLocation], for id: UInt64, now: Date) {
        guard state.activeID == id else { return }
        guard let location = locations.last(where: {
            $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 5_000 &&
            state.acceptsSample(at: $0.timestamp, now: now) &&
            CLLocationCoordinate2DIsValid($0.coordinate)
        }) else {
            // Wait for a fresh, usable reading or the existing timeout.
            return
        }
        let fix = LocationFix(point: GeoPoint(latitude: location.coordinate.latitude,
                                              longitude: location.coordinate.longitude), acquiredAt: location.timestamp,
                              timeZoneIdentifier: requestZone.identifier, horizontalAccuracy: location.horizontalAccuracy)
        finish(id: id, fix: fix)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard manager === lookup?.manager, let id = state.activeID else { return }
        receive(error, for: id)
    }

    func receive(_ error: Error, for id: UInt64) {
        if (error as? CLError)?.code == .locationUnknown { return }
        let denied = (error as? CLError)?.code == .denied
        finish(id: id, failure: denied ? "Location permission denied." : "Location lookup failed.", retryable: !denied)
    }

    private func finish(id: UInt64, fix: LocationFix? = nil, failure: String? = nil, retryable: Bool = true) {
        guard state.finish(id: id, fix: fix, failure: failure, retryable: retryable) else { return }
        permissionBlocked = !retryable && fix == nil
        stop()
        onChange?(fix == nil ? .checkingOrFailed : .measured)
    }

}

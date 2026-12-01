import CoreLocation
import Foundation
import PrayBarCore

final class LocationProvider: NSObject, CLLocationManagerDelegate {
    private(set) var state: LocationRequestState
    var onChange: ((Bool) -> Void)?
    private var manager: CLLocationManager?
    private var timeout: Timer?
    private var requestedFix = false
    private(set) var requestZone: String?
    private(set) var permissionBlocked = false

    // A completed request releases its manager. Query authorization on return
    // without requesting a reading, starting a timer, or showing a prompt.
    var accessIsBlocked: () -> Bool = {
        guard CLLocationManager.locationServicesEnabled() else { return true }
        switch CLLocationManager().authorizationStatus {
        case .denied, .restricted: return true
        case .notDetermined, .authorized, .authorizedAlways, .authorizedWhenInUse: return false
        @unknown default: return true
        }
    }

    func recheckPermission() { permissionBlocked = accessIsBlocked() }

    init(cache: LocationFix?) { state = LocationRequestState(cache: cache); super.init() }

    func begin(in zone: TimeZone) -> UInt64? {
        guard let id = state.begin() else { return nil }
        requestZone = zone.identifier
        permissionBlocked = false
        onChange?(false)
        return id
    }

    func refresh(in zone: TimeZone) {
        guard let id = begin(in: zone) else { return }
        guard CLLocationManager.locationServicesEnabled() else {
            finish(id: id, failure: "Location Services are disabled.", permissionBlocked: true)
            return
        }
        // A fresh manager gives obsolete delegate callbacks an identity we can reject.
        let manager = CLLocationManager()
        self.manager = manager
        requestedFix = false
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        manager.delegate = self
        let timer = Timer(timeInterval: LocationRequestState.timeout, repeats: false) { [weak self] _ in
            self?.finish(id: id, failure: "Location lookup timed out.")
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        timeout = timer
        handleAuthorization(manager)
    }

    func cancel() {
        state.cancel()
        stop()
    }

    private func stop() {
        timeout?.invalidate(); timeout = nil
        manager?.delegate = nil
        manager?.stopUpdatingLocation() // Also cancels requestLocation on macOS.
        manager = nil
        requestZone = nil
        requestedFix = false
    }

    private func handleAuthorization(_ manager: CLLocationManager) {
        guard manager === self.manager, let id = state.activeID else { return }
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorized, .authorizedAlways, .authorizedWhenInUse:
            if !requestedFix { requestedFix = true; manager.requestLocation() }
        case .denied: finish(id: id, failure: "Location permission denied.", permissionBlocked: true)
        case .restricted: finish(id: id, failure: "Location permission restricted.", permissionBlocked: true)
        @unknown default: finish(id: id, failure: "Location authorization unavailable.", permissionBlocked: true)
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { handleAuthorization(manager) }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === self.manager, requestedFix, let id = state.activeID else { return }
        guard let requestZone, requestZone == TimeZone.current.identifier else {
            finish(id: id, failure: "Your Mac's time zone changed.")
            return
        }
        guard let fix = Self.reading(from: locations, zone: requestZone) else {
            finish(id: id, failure: "Couldn't get a fresh location.")
            return
        }
        finish(id: id, fix: fix)
    }

    // requestLocation supplies one requested fix. Wall-clock timestamps can step
    // in either direction while the request is outstanding.
    static func reading(from locations: [CLLocation], zone: String) -> LocationFix? {
        guard let location = locations.last(where: {
            (0...5_000).contains($0.horizontalAccuracy) && CLLocationCoordinate2DIsValid($0.coordinate)
        }) else { return nil }
        return LocationFix(point: GeoPoint(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude),
                           acquiredAt: location.timestamp, timeZoneIdentifier: zone)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard manager === self.manager, let id = state.activeID else { return }
        let denied = (error as? CLError)?.code == .denied
        finish(id: id, failure: denied ? "Location permission denied." : "Location lookup failed.", permissionBlocked: denied)
    }

    func finish(id: UInt64, fix: LocationFix? = nil, failure: String? = nil, permissionBlocked: Bool = false) {
        guard state.finish(id: id, fix: fix, failure: failure) else { return }
        self.permissionBlocked = permissionBlocked
        stop()
        onChange?(fix != nil)
    }

    deinit { timeout?.invalidate(); manager?.stopUpdatingLocation() }
}

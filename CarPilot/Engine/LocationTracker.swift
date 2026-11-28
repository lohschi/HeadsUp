import CoreLocation

/// Where the car is and which way it points, so the map can follow it.
/// Without a location fix the map stays on a fixed spot (TUM Garching) facing north.
final class LocationTracker: NSObject, CLLocationManagerDelegate {
    static let fallback = CLLocationCoordinate2D(latitude: 48.26254, longitude: 11.66848)

    private(set) var coordinate = LocationTracker.fallback
    /// Degrees clockwise from north.
    private(set) var heading: CLLocationDirection = 0
    private(set) var hasFix = false
    /// Increases on every change, so map views know when to move the camera.
    private(set) var revision = 0

    private let manager = CLLocationManager()
    private var started = false
    private var lastCourseAt = Date.distantPast

    func start() {
        guard !started else { return }
        started = true
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .automotiveNavigation
        manager.headingFilter = 3
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.startUpdatingLocation()
        manager.startUpdatingHeading()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            manager.startUpdatingLocation()
            manager.startUpdatingHeading()
        default: break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last, loc.horizontalAccuracy >= 0 else { return }
        coordinate = loc.coordinate
        hasFix = true
        // While driving, the direction of travel is the car's heading.
        if loc.speed > 2, loc.course >= 0 {
            heading = loc.course
            lastCourseAt = Date()
        }
        revision += 1
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        // The compass follows the phone, not the car. Only use it when standing still.
        guard Date().timeIntervalSince(lastCourseAt) > 5 else { return }
        let h = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        guard h >= 0 else { return }
        heading = h
        revision += 1
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

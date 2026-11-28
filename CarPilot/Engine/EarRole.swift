import Foundation

/// What this iPhone does when several phones work together.
/// The hub shows the map and CarPlay and listens itself; ears only listen and send what they hear to the hub.
enum DeviceRole: String, CaseIterable, Codable, Identifiable {
    case hub, ear

    var id: String { rawValue }
    var title: String { self == .hub ? "Display (hub)" : "Ear (microphone only)" }
}

/// Where a phone sits in the car. Car coordinates in metres: x to the right, y forward, (0, 0) is the driver.
enum EarPosition: String, CaseIterable, Codable, Identifiable {
    case frontLeft, frontRight, rear, center

    var id: String { rawValue }

    var title: String {
        switch self {
        case .frontLeft: return "Front left"
        case .frontRight: return "Front right"
        case .rear: return "Rear"
        case .center: return "Dashboard (middle)"
        }
    }

    var point: SIMD2<Double> {
        switch self {
        case .frontLeft: return [-0.8, 1.0]
        case .frontRight: return [0.8, 1.0]
        case .rear: return [0, -2.0]
        case .center: return [0, 0.5]
        }
    }
}

/// A stable id for this phone, so calibration offsets stick to the right device.
enum DeviceIdentity {
    static let id: String = {
        let key = "deviceID"
        if let existing = UserDefaults.standard.string(forKey: key) { return existing }
        let new = UUID().uuidString
        UserDefaults.standard.set(new, forKey: key)
        return new
    }()
}

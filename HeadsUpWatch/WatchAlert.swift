import Foundation

/// One alert from the iPhone. Decoded from the plist dictionary that `WatchBridge.swift` on the iPhone sends
/// (keep both in sync): `v`, `state`, `id`, `kind`, `title`, `symbol`, `urgency`, `bearing`, `cabin`, `where`, `hint`, `t`.
struct WatchAlert: Equatable, Identifiable {
    enum Urgency: String { case critical, warning }

    let id: Int
    /// Raw value of the iPhone's `SoundKind`, for example "siren" or "turnSignal". Picks the haptic pattern.
    let kind: String
    let title: String
    let symbol: String
    let urgency: Urgency
    /// Degrees clockwise from straight ahead. Nil when the direction is unknown or the sound is inside the car.
    let bearing: Double?
    let inCabin: Bool
    let whereText: String
    let hint: String

    var isCritical: Bool { urgency == .critical }

    /// Short direction text for the watch: "Left", "Behind right", "In the car" or "Around you".
    var directionText: String {
        if inCabin { return "In the car" }
        guard let b = bearing else { return "Around you" }
        let sectors = ["Ahead", "Ahead right", "Right", "Behind right", "Behind", "Behind left", "Left", "Ahead left"]
        return sectors[Int((b / 45).rounded()) % 8]
    }

    enum Decoded {
        case alert(WatchAlert)
        case clear
        case invalid
    }

    static func decode(_ d: [String: Any]) -> Decoded {
        guard (d["v"] as? Int) == 1, let state = d["state"] as? String else { return .invalid }
        if state == "clear" { return .clear }
        guard state == "alert", let id = d["id"] as? Int, let kind = d["kind"] as? String,
              let title = d["title"] as? String else { return .invalid }
        return .alert(WatchAlert(
            id: id, kind: kind, title: title,
            symbol: d["symbol"] as? String ?? "waveform",
            urgency: Urgency(rawValue: d["urgency"] as? String ?? "") ?? .warning,
            bearing: d["bearing"] as? Double,
            inCabin: d["cabin"] as? Bool ?? false,
            whereText: d["where"] as? String ?? "",
            hint: d["hint"] as? String ?? ""))
    }
}

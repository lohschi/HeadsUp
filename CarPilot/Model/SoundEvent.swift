import Foundation

func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { max(lo, min(hi, v)) }

/// One sound around the car, live from the microphone or simulated by the demo.
struct SoundEvent: Identifiable {
    let id: Int
    let kind: SoundKind
    let isLive: Bool

    /// Position relative to the driver in metres: x to the right, y forward.
    /// Nil when the direction is unknown (a single microphone cannot tell).
    var position: SIMD2<Double>? {
        // Cabin sounds (turn signal, chime, engine) come from inside the car: never place them on the map.
        didSet { if kind.isInCabin && position != nil { position = nil } }
    }
    /// Demo only: movement in metres per second, and whether the sound stays put on the ground while the car drives on.
    var velocity: SIMD2<Double> = .zero
    var fixedToGround = false

    var age: Double = 0
    var life: Double

    /// Distance in metres, only when it is actually known (demo). Live sounds show loudness instead.
    var distance: Double?
    /// dB above the visibility threshold (ambient noise plus a margin). Negative means too quiet to show.
    var prominence: Double = 0
    /// Smoothed change of distance per second. Negative means approaching.
    var trendValue: Double = 0
    var confidence: Double = 1
    /// Live only: several phones clearly agree on the direction, so it isn't labelled as approximate.
    var directionSolid = false

    // Bookkeeping for live sounds.
    var lastHeard: Double = 0
    var lastLevel: Double = 0
    // Bookkeeping for demo sounds.
    var previousDistance: Double = 0
    let seed: Double

    /// Clockwise degrees from straight ahead.
    var bearing: Double? {
        guard let p = position else { return nil }
        let deg = atan2(p.x, p.y) * 180 / .pi
        return (deg + 360).truncatingRemainder(dividingBy: 360)
    }

    var isBehind: Bool { (position?.y ?? 0) < -2.5 }
    var isVisible: Bool { prominence >= 0 }
    var trend: Trend { trendValue < -0.5 ? .approaching : trendValue > 0.5 ? .movingAway : .steady }
    /// 0 (just audible) to 1 (very loud or close). Drives bubble size and glow.
    var loudness: Double { clamp(prominence / 30, 0, 1) }

    var loudnessWord: String {
        loudness > 0.66 ? "Very loud" : loudness > 0.33 ? "Loud" : "Faint"
    }
}

enum Direction {
    static let sectors = ["Ahead", "Ahead right", "Right", "Behind right", "Behind", "Behind left", "Left", "Ahead left"]

    static func sector(_ deg: Double) -> String { sectors[Int((deg / 45).rounded()) % 8] }

    static func clock(_ deg: Double) -> Int {
        let c = Int((deg / 30).rounded()) % 12
        return c == 0 ? 12 : c
    }
}

import Foundation

/// One phone's view of the last second: what it recognised and how loud it was.
struct DeviceReading {
    let deviceID: String
    let name: String
    /// Car coordinates in metres: x to the right, y forward.
    let position: SIMD2<Double>
    /// Seconds on the hub's clock.
    let time: TimeInterval
    let detections: [SoundKind: Double]
    /// Level over the last second and the phone's background noise, both in dB.
    let level: Double
    let floor: Double
}

/// Which sensors a direction was worked out from.
enum DirectionOrigin: String, Equatable, Codable {
    /// Loudness compared across phones (the hub and its ears).
    case phones
    /// Loudness compared across the sensor pod's three sensors.
    case pod
}

/// A sound heard by one or more phones, with the direction the phones (or the sensor pod) agree on.
struct FusedSound {
    let kind: SoundKind
    /// Highest classifier confidence among the phones that recognised it.
    let confidence: Double
    /// Highest dB above background noise on any phone, after calibration.
    let prominence: Double
    /// Unit vector in car coordinates pointing at the sound. Nil when the phones can't tell.
    let direction: SIMD2<Double>?
    /// 0 (no idea) to 1 (clearly from one side).
    let strength: Double
    /// Phones with a recent reading, and how many of them recognised this sound.
    let devices: Int
    let hearers: Int
    /// Where the direction came from, and how many pod sensors sent fresh data (0 without the pod).
    var origin: DirectionOrigin = .phones
    var podSensors = 0

    /// Clockwise degrees from straight ahead.
    var bearing: Double? {
        guard let d = direction else { return nil }
        return (atan2(d.x, d.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Only call a direction solid when three phones took part and they clearly disagree in loudness. With the pod:
    /// all three sensors are fresh and clearly disagree (who recognised the sound doesn't matter, the pod can't).
    var isSolid: Bool {
        switch origin {
        case .phones: return direction != nil && devices >= 3 && hearers >= 2 && strength >= 0.3
        case .pod: return direction != nil && podSensors >= 3 && strength >= Fusion.podSolidStrength
        }
    }
}

/// The direction at one moment, before it is attached to the recognised sounds.
struct DirectionEstimate: Equatable {
    var direction: SIMD2<Double>?
    var strength: Double
    var origin: DirectionOrigin
    /// Phones (and pod sensors) that took part.
    var devices: Int
    var podSensors: Int
    /// Pod only: mean dB above floor per sensor over `Fusion.podWindow` (left, right, rear).
    var podLevels: [Double]?

    var bearing: Double? {
        guard let d = direction else { return nil }
        return (atan2(d.x, d.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    var isSolid: Bool {
        switch origin {
        case .phones: return direction != nil && devices >= 3 && strength >= 0.3
        case .pod: return direction != nil && podSensors >= 3 && strength >= Fusion.podSolidStrength
        }
    }
}

/// Works out where a sound comes from by comparing how loud it is on phones placed around the car.
///
/// Each phone's loudness above its own background noise becomes a weight, w = 10^(p/20), and the direction is the
/// weighted average of the phones' positions relative to their centre. A sound behind the car is loudest on the rear
/// phone, so the average moves backwards. Timing differences are not used: phone clocks are only synced to a few
/// milliseconds, which is far too coarse for sound arriving fractions of a millisecond apart.
///
/// With the sensor pod (an ESP32 with three microphones, left / right / behind, see docs/sensor-pod-ble.md) the
/// direction comes from the pod alone and the phones only say what the sound is and how loud. The iPhone microphone
/// (dBFS) and the pod's sensors (ADC units) are on different scales, so they are never weighted against each other.
struct Fusion {
    /// Readings older than this are ignored. Classifier results arrive about twice a second per phone.
    var window: TimeInterval = 0.6
    /// Calibration corrections in dB, per device id.
    var offsets: [String: Double] = [:]
    /// Below this the phones hear the sound about equally loud, so no direction is shown.
    var minimumStrength = 0.15
    /// Phones, the sensor pod, or the pod while it's connected.
    var source: DirectionSource = .automatic

    // Sensor pod
    /// The classifier judges about the last second, so the pod's levels are averaged over the same span.
    var podWindow: TimeInterval = 1.0
    /// The pod counts as connected while every sensor sent a packet this recently (it sends 10 a second).
    var podFreshness: TimeInterval = 0.5
    /// Strength 1 when opposite sides differ by 2 × this many dB (B in the fit below).
    static let podFullScaleDB = 6.0
    /// Below this (B < 1.5 dB) the pod's sensors hear about the same, so no direction.
    var podMinimumStrength = 0.25
    /// A pod direction counts as solid from here (opposite sides at least 6 dB apart).
    static let podSolidStrength = 0.5

    /// The latest reading per phone inside the window.
    func recent(_ readings: [DeviceReading], now: TimeInterval) -> [DeviceReading] {
        var latest: [String: DeviceReading] = [:]
        for r in readings where now - r.time <= window && r.time <= now + 0.25 {
            if let existing = latest[r.deviceID], existing.time >= r.time { continue }
            latest[r.deviceID] = r
        }
        return latest.values.sorted { $0.deviceID < $1.deviceID }
    }

    func prominence(_ r: DeviceReading) -> Double {
        max(0, r.level - r.floor + (offsets[r.deviceID] ?? 0))
    }

    /// Direction and strength from the current readings of all phones.
    func direction(_ recent: [DeviceReading]) -> (direction: SIMD2<Double>?, strength: Double) {
        guard recent.count >= 2 else { return (nil, 0) }
        let centre = recent.reduce(SIMD2<Double>.zero) { $0 + $1.position } / Double(recent.count)
        let spread = recent.map { length($0.position - centre) }.max() ?? 0
        guard spread > 0.01 else { return (nil, 0) }

        var sum = SIMD2<Double>.zero, total = 0.0
        for r in recent {
            let w = pow(10, prominence(r) / 20)
            sum += w * (r.position - centre)
            total += w
        }
        let v = sum / total
        let strength = clamp(length(v) / spread, 0, 1)
        guard strength >= minimumStrength else { return (nil, strength) }
        return (v / length(v), strength)
    }

    // MARK: Sensor pod

    /// Mean dB above floor per pod sensor over the last `podWindow`, in `PodSensor` order. Nil unless all three
    /// sensors sent a packet within `podFreshness`.
    func podLevels(_ readings: [DeviceReading], now: TimeInterval) -> [Double]? {
        var sums = [Double](repeating: 0, count: PodSensor.allCases.count)
        var counts = [Int](repeating: 0, count: sums.count)
        var newest = [TimeInterval](repeating: -.infinity, count: sums.count)
        for r in readings {
            guard let s = PodSensor(deviceID: r.deviceID), r.time <= now + 0.25 else { continue }
            newest[s.rawValue] = max(newest[s.rawValue], r.time)
            guard now - r.time <= podWindow else { continue }
            sums[s.rawValue] += prominence(r)
            counts[s.rawValue] += 1
        }
        guard newest.allSatisfy({ now - $0 <= podFreshness }), counts.allSatisfy({ $0 > 0 }) else { return nil }
        return zip(sums, counts).map { $0 / Double($1) }
    }

    /// Direction from the pod's levels (dB above floor, `PodSensor` order).
    ///
    /// In dB, p_i = A + B·cos(θ − φ_i) is fitted through the levels by least squares, with φ_i the direction of
    /// sensor i seen from the pod's centre. With three sensors the fit is exact; for left / right / behind it comes
    /// down to s = (right − left) / 2, c = (left + right) / 2 − behind, θ = atan2(s, c), B = hypot(s, c).
    /// So a sound is ahead when left and right hear it equally and the rear sensor hears it less.
    /// Strength = B / `podFullScaleDB`, capped at 1. (The loudness-weighted average of the positions that the phones
    /// use under-rates ahead and behind here, because the rear sensor sits closer to the centroid than the side ones.)
    static func podDirection(_ levels: [Double], minimumStrength: Double) -> (direction: SIMD2<Double>?, strength: Double) {
        let sensors = PodSensor.allCases
        guard levels.count == sensors.count else { return (nil, 0) }
        // Rows (1, ux, uy) of the design matrix; normal equations MᵀM x = Mᵀp.
        let rows: [[Double]] = sensors.map { s in
            let d = s.position - PodLayout.centre
            let len = (d.x * d.x + d.y * d.y).squareRoot()
            return [1, d.x / len, d.y / len]
        }
        var m = [[Double]](repeating: [0, 0, 0], count: 3), b = [Double](repeating: 0, count: 3)
        for (row, p) in zip(rows, levels) {
            for i in 0..<3 {
                b[i] += row[i] * p
                for j in 0..<3 { m[i][j] += row[i] * row[j] }
            }
        }
        guard let x = solve3(m, b) else { return (nil, 0) }
        let s = x[1], c = x[2]
        let amplitude = (s * s + c * c).squareRoot()
        let strength = min(1, amplitude / podFullScaleDB)
        guard strength >= minimumStrength else { return (nil, strength) }
        return (SIMD2(s, c) / amplitude, strength)
    }

    /// Whether the pod is the direction source right now.
    func usesPod(_ readings: [DeviceReading], now: TimeInterval) -> Bool {
        source != .phones && podLevels(readings, now: now) != nil
    }

    /// The direction at this moment: from the pod while it is the source, otherwise from the phones.
    func estimate(_ readings: [DeviceReading], now: TimeInterval) -> DirectionEstimate {
        if source != .phones, let levels = podLevels(readings, now: now) {
            let (dir, strength) = Self.podDirection(levels, minimumStrength: podMinimumStrength)
            return DirectionEstimate(direction: dir, strength: strength, origin: .pod, devices: levels.count,
                                     podSensors: levels.count, podLevels: levels)
        }
        let phones = recent(readings.filter { !PodLayout.isPod($0.deviceID) }, now: now)
        if source == .pod {
            // Only the pod may give a direction, and it isn't sending.
            return DirectionEstimate(direction: nil, strength: 0, origin: .pod, devices: phones.count, podSensors: 0, podLevels: nil)
        }
        let (dir, strength) = direction(phones)
        return DirectionEstimate(direction: dir, strength: strength, origin: .phones, devices: phones.count, podSensors: 0, podLevels: nil)
    }

    // MARK: Fusing

    /// Every sound recognised by at least one phone in the window, with the shared direction.
    /// All sounds in the same moment get the same direction: loudness alone can't separate two sources.
    /// Kinds, confidence and prominence always come from the phones (the pod has no classifier, and the 8 dB gate in
    /// SoundEngine was tuned on the iPhone microphone). The direction comes from `estimate`.
    func fuse(_ readings: [DeviceReading], now: TimeInterval) -> [FusedSound] {
        let phones = recent(readings.filter { !PodLayout.isPod($0.deviceID) }, now: now)
        guard !phones.isEmpty else { return [] }
        let est = estimate(readings, now: now)
        let kinds = Set(phones.flatMap { $0.detections.keys })
        return kinds.sorted { $0.rawValue < $1.rawValue }.map { kind in
            let hearers = phones.filter { $0.detections[kind] != nil }
            return FusedSound(kind: kind,
                              confidence: hearers.compactMap { $0.detections[kind] }.max() ?? 0,
                              prominence: phones.map(prominence).max() ?? 0,
                              direction: est.direction, strength: est.strength,
                              devices: est.origin == .pod ? phones.count + est.podSensors : phones.count,
                              hearers: hearers.count, origin: est.origin, podSensors: est.podSensors)
        }
    }

    /// Calibration from a steady sound played in the middle of the car: every phone should then hear it
    /// equally loud, so each phone's offset is the difference to the average.
    static func calibrationOffsets(averageProminence: [String: Double]) -> [String: Double]? {
        guard averageProminence.count >= 2 else { return nil }
        let values = Array(averageProminence.values)
        guard values.min() ?? 0 >= 3 else { return nil }  // too quiet to compare
        let mean = values.reduce(0, +) / Double(values.count)
        return averageProminence.mapValues { mean - $0 }
    }

    private func length(_ v: SIMD2<Double>) -> Double { (v.x * v.x + v.y * v.y).squareRoot() }

    /// Cramer's rule for a 3×3 system. Nil when singular.
    private static func solve3(_ m: [[Double]], _ b: [Double]) -> [Double]? {
        func det(_ a: [[Double]]) -> Double {
            a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1]) - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
                + a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0])
        }
        let d = det(m)
        guard abs(d) > 1e-9 else { return nil }
        return (0..<3).map { k in det(m.enumerated().map { i, row in row.enumerated().map { j, v in j == k ? b[i] : v } }) / d }
    }
}

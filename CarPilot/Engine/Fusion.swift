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

/// A sound heard by one or more phones, with the direction the phones agree on.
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

    /// Clockwise degrees from straight ahead.
    var bearing: Double? {
        guard let d = direction else { return nil }
        return (atan2(d.x, d.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Only call a direction solid when three phones took part and they clearly disagree in loudness.
    var isSolid: Bool { direction != nil && devices >= 3 && hearers >= 2 && strength >= 0.3 }
}

/// Works out where a sound comes from by comparing how loud it is on phones placed around the car.
///
/// Each phone's loudness above its own background noise becomes a weight, w = 10^(p/20), and the direction is the
/// weighted average of the phones' positions relative to their centre. A sound behind the car is loudest on the rear
/// phone, so the average moves backwards. Timing differences are not used: phone clocks are only synced to a few
/// milliseconds, which is far too coarse for sound arriving fractions of a millisecond apart.
struct Fusion {
    /// Readings older than this are ignored. Classifier results arrive about twice a second per phone.
    var window: TimeInterval = 0.6
    /// Calibration corrections in dB, per device id.
    var offsets: [String: Double] = [:]
    /// Below this the phones hear the sound about equally loud, so no direction is shown.
    var minimumStrength = 0.15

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

    /// Every sound recognised by at least one phone in the window, with the shared direction.
    /// All sounds in the same moment get the same direction: loudness alone can't separate two sources.
    func fuse(_ readings: [DeviceReading], now: TimeInterval) -> [FusedSound] {
        let recent = recent(readings, now: now)
        guard !recent.isEmpty else { return [] }
        let (dir, strength) = direction(recent)
        let kinds = Set(recent.flatMap { $0.detections.keys })
        return kinds.sorted { $0.rawValue < $1.rawValue }.map { kind in
            let hearers = recent.filter { $0.detections[kind] != nil }
            return FusedSound(kind: kind,
                              confidence: hearers.compactMap { $0.detections[kind] }.max() ?? 0,
                              prominence: recent.map(prominence).max() ?? 0,
                              direction: dir, strength: strength,
                              devices: recent.count, hearers: hearers.count)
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
}

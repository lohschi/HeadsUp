import Foundation

/// The sensor pod's live values, published by `EarsCoordinator.podLevels` (for the relay to the Macs, the setup
/// screen and the debug overlay). Agreed interface: keep the names.
struct PodLevels: Equatable, Codable {
    var left: Double      // dB above floor, after calibration
    var right: Double
    var rear: Double
    var bearing: Double?  // degrees clockwise from ahead, nil when unclear
    var strength: Double  // 0…1
    var time: TimeInterval
}

/// The pod's three sound sensors (Hardware/sensorpod/sensorpod.ino: GPIO4, GPIO5, GPIO6).
enum PodSensor: Int, CaseIterable, Identifiable {
    case left, right, rear

    var id: String { deviceID }

    /// Device id of this sensor's readings in the fusion.
    var deviceID: String {
        switch self {
        case .left: return "pod-left"
        case .right: return "pod-right"
        case .rear: return "pod-rear"
        }
    }

    var title: String {
        switch self {
        case .left: return "Left"
        case .right: return "Right"
        case .rear: return "Behind"
        }
    }

    /// Measured position from the pod's centre (the ESP32), in metres: x to the right, y forward.
    var offset: SIMD2<Double> {
        switch self {
        case .left: return [-0.25, 0]
        case .right: return [0.25, 0]
        case .rear: return [0, -0.25]
        }
    }

    /// Position in car coordinates.
    var position: SIMD2<Double> { PodLayout.centre + offset }

    init?(deviceID: String) {
        guard let s = Self.allCases.first(where: { $0.deviceID == deviceID }) else { return nil }
        self = s
    }
}

enum PodLayout {
    /// Where the pod sits in the car. Only directions from this point matter, so the driver's seat (0, 0) is fine.
    static let centre = SIMD2<Double>(0, 0)

    static func isPod(_ deviceID: String) -> Bool { deviceID.hasPrefix("pod-") }
}

/// Where the direction of a sound comes from.
enum DirectionSource: String, CaseIterable, Identifiable, Codable {
    /// The sensor pod while it sends fresh data, otherwise other phones.
    case automatic
    case phones
    case pod

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .phones: return "Phones as ears"
        case .pod: return "Sensor pod"
        }
    }
}

/// Commands the pod understands (one byte on the command characteristic). See docs/sensor-pod-ble.md.
enum PodCommand: UInt8 {
    case calibrate = 0x01
    case resetCalibration = 0x02
}

/// One 20-byte notification from the pod: prominence and noise floor of each sensor for a 100 ms window.
/// Layout (little endian): version u8, seq u16, ms u32, prominence×10 i16 ×3, floor×10 i16 ×3, flags u8.
struct PodPacket: Equatable {
    static let version: UInt8 = 1
    static let length = 20

    struct Flags: OptionSet, Equatable {
        let rawValue: UInt8
        static let calibrating = Flags(rawValue: 1 << 0)
        static let clipping = Flags(rawValue: 1 << 1)
        static let calibrated = Flags(rawValue: 1 << 2)
        static let calibrationFailed = Flags(rawValue: 1 << 3)
    }

    var seq: UInt16
    var millis: UInt32
    /// dB above the sensor's background noise, after the pod's calibration. Order: left, right, rear.
    var prominence: [Double]
    /// Background noise in dB re 1 ADC unit RMS. Order: left, right, rear.
    var floor: [Double]
    var flags: Flags

    init(seq: UInt16, millis: UInt32, prominence: [Double], floor: [Double], flags: Flags) {
        self.seq = seq
        self.millis = millis
        self.prominence = prominence
        self.floor = floor
        self.flags = flags
    }

    /// Nil for a packet that is too short or has a version this app doesn't know.
    init?(data: Data) {
        let b = [UInt8](data)
        guard b.count >= Self.length, b[0] == Self.version else { return nil }
        func u16(_ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
        func i16(_ i: Int) -> Double { Double(Int16(bitPattern: u16(i))) / 10 }
        seq = u16(1)
        millis = UInt32(b[3]) | UInt32(b[4]) << 8 | UInt32(b[5]) << 16 | UInt32(b[6]) << 24
        prominence = (0..<3).map { i16(7 + 2 * $0) }
        floor = (0..<3).map { i16(13 + 2 * $0) }
        flags = Flags(rawValue: b[19])
    }

    /// The same bytes the firmware sends (used by the fake pod and the self-check).
    func encoded() -> Data {
        var b = [UInt8](repeating: 0, count: Self.length)
        func put16(_ i: Int, _ v: UInt16) { b[i] = UInt8(v & 0xFF); b[i + 1] = UInt8(v >> 8) }
        func tenths(_ v: Double) -> UInt16 { UInt16(bitPattern: Int16(clamp((v * 10).rounded(), -32768, 32767))) }
        b[0] = Self.version
        put16(1, seq)
        for k in 0..<4 { b[3 + k] = UInt8((millis >> (8 * UInt32(k))) & 0xFF) }
        for i in 0..<3 { put16(7 + 2 * i, tenths(prominence[i])) }
        for i in 0..<3 { put16(13 + 2 * i, tenths(floor[i])) }
        b[19] = flags.rawValue
        return Data(b)
    }

    /// Three readings for the fusion, one per sensor, with `level - floor` = prominence.
    func readings(time: TimeInterval) -> [DeviceReading] {
        PodSensor.allCases.map { s in
            DeviceReading(deviceID: s.deviceID, name: "Pod \(s.title.lowercased())", position: s.position, time: time,
                          detections: [:], level: floor[s.rawValue] + max(0, prominence[s.rawValue]), floor: floor[s.rawValue])
        }
    }
}

import CoreLocation
import Foundation

/// A real drive recorded with three iPhones, played back on the map: the car follows the route, and the sounds the
/// phones heard appear with the direction the phones agreed on. Data in `drive-replay.json`, made by the drive
/// analysis scripts (Tools/drive-analysis).
///
/// Times are seconds after the start clap of the recording. Quiet stretches play fast, so the replay takes minutes,
/// not the full drive.
struct DriveReplay: Decodable {
    struct Event: Decodable {
        let kind: String
        let start: Double
        let end: Double
        /// Clockwise degrees from straight ahead; nil when the phones heard it about equally.
        let bearing: Double?
        /// Highest dB above the background on any phone.
        let prominence: Double
        let strength: Double

        var soundKind: SoundKind? { SoundKind(rawValue: kind) }
    }

    let title: String
    let duration: Double
    /// When the car left and arrived; the position in between is estimated at constant speed.
    let moveStart: Double
    let moveEnd: Double
    /// [latitude, longitude] pairs.
    let route: [[Double]]
    let events: [Event]

    static func load() -> DriveReplay? {
        guard let url = Bundle.main.url(forResource: "drive-replay", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(DriveReplay.self, from: data)
    }

    // MARK: Route

    private var cumulative: [Double] {
        var out = [0.0]
        for i in 1..<route.count { out.append(out[i - 1] + Self.distance(route[i - 1], route[i])) }
        return out
    }

    /// Where the car was at time t, and which way it pointed.
    func pose(at t: Double) -> (coordinate: CLLocationCoordinate2D, heading: Double) {
        let lengths = cumulative
        let total = lengths.last ?? 0
        let progress = clamp((t - moveStart) / max(moveEnd - moveStart, 1), 0, 1)
        let target = progress * total
        var i = 1
        while i < route.count - 1 && lengths[i] < target { i += 1 }
        let a = route[i - 1], b = route[i]
        let seg = max(lengths[i] - lengths[i - 1], 0.001)
        let f = clamp((target - lengths[i - 1]) / seg, 0, 1)
        let coord = CLLocationCoordinate2D(latitude: a[0] + (b[0] - a[0]) * f, longitude: a[1] + (b[1] - a[1]) * f)
        return (coord, Self.bearing(a, b))
    }

    /// Events playing at time t.
    func active(at t: Double) -> [(index: Int, event: Event)] {
        events.enumerated().filter { t >= $0.element.start && t < $0.element.end }.map { ($0.offset, $0.element) }
    }

    /// Plays in real time around sounds and fast through quiet stretches.
    func speed(at t: Double) -> Double {
        let soon = events.contains { $0.end > t - 1 && $0.start < t + 3 }
        return soon ? 1 : 40
    }

    private static func distance(_ a: [Double], _ b: [Double]) -> Double {
        let dLat = (b[0] - a[0]) * 111_320
        let dLon = (b[1] - a[1]) * 111_320 * cos(a[0] * .pi / 180)
        return (dLat * dLat + dLon * dLon).squareRoot()
    }

    private static func bearing(_ a: [Double], _ b: [Double]) -> Double {
        let dLat = b[0] - a[0], dLon = (b[1] - a[1]) * cos(a[0] * .pi / 180)
        return (atan2(dLon, dLat) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }
}

/// Plays a `DriveReplay` forward in time.
struct ReplayPlayer {
    let replay: DriveReplay
    private(set) var time: Double = 0

    init(replay: DriveReplay) { self.replay = replay }

    mutating func restart() { time = 0 }

    /// Advances by dt of wall-clock time; loops at the end.
    mutating func advance(_ dt: Double) {
        time += dt * replay.speed(at: time)
        if time > replay.duration + 3 { time = 0 }
    }

    var isFastForwarding: Bool { replay.speed(at: time) > 1 }
}

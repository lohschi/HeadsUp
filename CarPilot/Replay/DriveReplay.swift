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
        /// The drive's own name for a sound HeadsUp has no kind for (seatbelt, door), see ReplaySoundNames.
        let label: String?
        let short: String?
        let symbol: String?
        let detail: String?
        let hint: String?
        /// SoundKind raw value whose colour it takes.
        let looks: String?

        var soundKind: SoundKind? { SoundKind(rawValue: kind) }
        var name: SoundName? {
            guard let label else { return nil }
            return SoundName(label: label, short: short ?? label, symbol: symbol ?? "car.fill", detail: detail, hint: hint,
                             looksLike: looks.flatMap(SoundKind.init))
        }
    }

    /// The recorded sound for the parts that play at normal speed, cut into one file.
    /// Each segment maps replay time [start, end) to `offset` seconds into that file.
    struct Audio: Decodable {
        struct Segment: Decodable { let start: Double; let end: Double; let offset: Double }
        let file: String
        let segments: [Segment]
    }

    /// What Gemini heard in the kept sound, one entry per 3 s clip (Tools/drive-analysis/gemini_replay.py), played
    /// back like the HeadsUp Sensor's live answers. `t` is the replay time the clip ends.
    struct GeminiClip: Decodable {
        let t: Double
        let clip: Double
        let sounds: [EarScene.Sound]
        let summary: String?
    }

    let title: String
    let audio: Audio?
    let gemini: [GeminiClip]?
    let duration: Double
    /// Where the replay starts (and loops back to), seconds after the start clap.
    let startAt: Double?
    /// When the car left and arrived; the position in between is estimated at constant speed.
    let moveStart: Double
    let moveEnd: Double
    /// [latitude, longitude] pairs.
    let route: [[Double]]
    let events: [Event]
    /// Short versions for a demo video, by name: the parts of the drive to play, in order, each in real time
    /// (launch argument `-cut <name>`). "arrive": the drive with its horns, then parking in Garching;
    /// "depart": reversing out with the seatbelt warning, then the drive.
    let cuts: [String: [[Double]]]?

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

    /// Where the car was at time t, and which way it pointed. The heading looks along the road from a bit behind to
    /// a bit ahead of the car, so it turns smoothly through corners instead of snapping at every GPS point.
    func pose(at t: Double) -> (coordinate: CLLocationCoordinate2D, heading: Double) {
        let lengths = cumulative
        let total = lengths.last ?? 0
        let progress = clamp((t - moveStart) / max(moveEnd - moveStart, 1), 0, 1)
        let target = progress * total
        let here = point(at: target, lengths: lengths)
        let behind = point(at: max(0, target - 15), lengths: lengths)
        let ahead = point(at: min(total, target + 30), lengths: lengths)
        let heading = target + 30 <= total ? Self.bearing(behind, ahead) : Self.bearing(point(at: max(0, total - 45), lengths: lengths), ahead)
        return (CLLocationCoordinate2D(latitude: here[0], longitude: here[1]), heading)
    }

    /// The point `distance` metres along the route.
    private func point(at distance: Double, lengths: [Double]) -> [Double] {
        var i = 1
        while i < route.count - 1 && lengths[i] < distance { i += 1 }
        let a = route[i - 1], b = route[i]
        let seg = max(lengths[i] - lengths[i - 1], 0.001)
        let f = clamp((distance - lengths[i - 1]) / seg, 0, 1)
        return [a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f]
    }

    /// Events playing at time t.
    func active(at t: Double) -> [(index: Int, event: Event)] {
        events.enumerated().filter { t >= $0.element.start && t < $0.element.end }.map { ($0.offset, $0.element) }
    }

    /// Where in the sound file replay time t is, or nil when that moment wasn't kept.
    func audioOffset(at t: Double) -> Double? {
        guard let s = audio?.segments.first(where: { t >= $0.start && t < $0.end }) else { return nil }
        return s.offset + (t - s.start)
    }

    static let fastSpeed = 40.0
    /// Quiet stretches longer than this (seconds of the drive) are cut, not fast-forwarded: the replay jumps to
    /// `cutLeadIn` seconds before the next sound. Fast-forwarding across kilometres looked glitchy on the map.
    static let cutGap = 60.0
    static let cutLeadIn = 8.0

    /// The start of the next sound after t, or nil.
    func nextStart(after t: Double) -> Double? {
        events.lazy.map(\.start).filter { $0 > t }.min()
    }

    /// How fast to play at time t: real time around sounds, up to 40× through quiet stretches, and a smooth slow-down
    /// before the next sound (the speed falls with the time left, so the car glides in instead of stopping dead).
    func speed(at t: Double) -> Double {
        if events.contains(where: { $0.end > t - 1 && $0.start <= t + 3 }) { return 1 }
        guard let next = nextStart(after: t) else { return Self.fastSpeed }
        return clamp(0.8 * (next - t - 2), 1, Self.fastSpeed)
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
    /// The playback speed right now. It drops as fast as `DriveReplay.speed` asks (that one already slows down
    /// smoothly) but speeds up gently after a sound, so the map doesn't lurch.
    private(set) var speed: Double = 1
    /// Speed-up per second of wall-clock time.
    private static let acceleration = 12.0
    /// A cut (`DriveReplay.cuts`): only these parts, in order, in real time; then it starts over. Nil: the whole drive.
    var segments: [[Double]]? {
        didSet { restart() }
    }
    private var segment = 0
    /// The last `advance` jumped (a cut, or back to the start): the sounds on screen belong to another moment.
    private(set) var jumped = false

    init(replay: DriveReplay) {
        self.replay = replay
        time = replay.startAt ?? 0
    }

    mutating func restart() {
        segment = 0
        time = segments?.first?.first ?? replay.startAt ?? 0
        speed = 1
    }

    /// Advances by dt of wall-clock time; loops at the end.
    mutating func advance(_ dt: Double) {
        jumped = false
        if let segments, !segments.isEmpty {
            time += dt
            speed = 1
            if time >= segments[segment][1] {
                segment = (segment + 1) % segments.count
                time = segments[segment][0]
                jumped = true
            }
            return
        }
        // A long quiet stretch: cut straight to just before the next sound.
        if let next = replay.nextStart(after: time), next - time > DriveReplay.cutGap,
           !replay.events.contains(where: { $0.end > time - 1 && $0.start <= time + 3 }) {
            time = next - DriveReplay.cutLeadIn
        }
        let target = replay.speed(at: time)
        speed = target < speed ? target : min(target, speed + Self.acceleration * dt)
        time += dt * speed
        if time > replay.duration + 3 {
            restart()
            jumped = true
        }
    }

    /// Faster than real time: the recorded sound is off.
    var isFastForwarding: Bool { speed > 1.05 }
}

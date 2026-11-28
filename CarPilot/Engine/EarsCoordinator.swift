import Combine
import Foundation

/// One phone as shown in the setup screen and the debug overlay.
struct EarStatus: Identifiable, Equatable {
    let id: String
    let name: String
    let position: EarPosition
    let isThisPhone: Bool
    /// Sent a reading in the last two seconds.
    let isActive: Bool
    /// dB above its background noise, after calibration.
    let prominence: Double
    let heard: [SoundKind]
}

/// The direction the phones currently agree on, for the debug overlay.
struct FusedArrow: Equatable {
    let bearing: Double?
    let strength: Double
    let devices: Int
    let isSolid: Bool
}

enum CalibrationState: Equatable {
    case idle
    case running(progress: Double)
    case done(String)
    case failed(String)
}

/// What an ear shows about itself.
struct LocalEarStatus: Equatable {
    var heard: [SoundKind] = []
    var prominence: Double = 0
}

/// Runs the "phones as ears" feature: this phone's role, the connection to the other phones, the readings
/// from all of them, the fused direction, and calibration. Everything here runs on the main queue.
final class EarsCoordinator: ObservableObject {
    @Published var role: DeviceRole {
        didSet {
            guard role != oldValue else { return }
            UserDefaults.standard.set(role.rawValue, forKey: "ears.role")
            if role == .ear && position == .center { position = .rear }
            readings = []
            calibration = .idle
            peers.start(role: role)
            onRoleChange?()
        }
    }

    /// Where this phone sits in the car.
    @Published var position: EarPosition {
        didSet { UserDefaults.standard.set(position.rawValue, forKey: "ears.position") }
    }

    @Published var showSetup = false
    @Published var showOverlay: Bool {
        didSet { UserDefaults.standard.set(showOverlay, forKey: "ears.overlay") }
    }

    @Published private(set) var statuses: [EarStatus] = []
    @Published private(set) var arrow: FusedArrow?
    @Published private(set) var calibration: CalibrationState = .idle
    @Published private(set) var connectedCount = 0
    @Published private(set) var clockSynced = false
    @Published private(set) var local = LocalEarStatus()

    /// Hub: called with the fused sounds every time a reading arrives while ears are active.
    var onFused: (([FusedSound]) -> Void)?
    var onRoleChange: (() -> Void)?

    let peers = PeerLink()
    private var fusion = Fusion()
    private var readings: [DeviceReading] = []
    private var positions: [String: EarPosition] = [:]
    private var names: [String: String] = [:]
    private var calibrationStart: TimeInterval?
    private var calibrationSamples: [String: [Double]] = [:]
    private var timer: Timer?
    private var started = false

    private static let offsetsKey = "ears.calibrationOffsets"
    private static let calibrationSeconds = 5.0

    init() {
        let defaults = UserDefaults.standard
        let role = defaults.string(forKey: "ears.role").flatMap(DeviceRole.init(rawValue:)) ?? .hub
        self.role = role
        position = defaults.string(forKey: "ears.position").flatMap(EarPosition.init(rawValue:)) ?? (role == .hub ? .center : .rear)
        showOverlay = defaults.bool(forKey: "ears.overlay")
        fusion.offsets = defaults.dictionary(forKey: Self.offsetsKey) as? [String: Double] ?? [:]

        peers.onReading = { [weak self] in self?.addEarReading($0) }
        peers.onChange = { [weak self] in
            guard let self else { return }
            self.connectedCount = self.peers.connectedNames.count
            self.clockSynced = self.peers.clockSynced
        }
    }

    func start() {
        guard !started else { return }
        started = true
        peers.start(role: role)
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Hub: at least one ear sent a usable reading in the last two seconds.
    var hasActiveEars: Bool {
        let now = PeerLink.now
        return readings.contains { $0.deviceID != DeviceIdentity.id && Self.isFresh($0.time, now: now, within: 2) }
    }

    // MARK: Readings

    /// This phone's own microphone reading. An ear sends it to the hub; the hub keeps it for fusion.
    func handleOwn(_ r: LiveListener.Reading) {
        switch role {
        case .ear:
            local = LocalEarStatus(heard: r.detections.sorted { $0.value > $1.value }.map(\.key),
                                   prominence: max(0, r.level - r.noiseFloor))
            clockSynced = peers.clockSynced
            // Until the clock is synced the hub couldn't line this reading up with its own.
            guard peers.clockSynced else { return }
            peers.send(EarReading(deviceID: DeviceIdentity.id, name: position.title, position: position, hubTime: peers.hubTime,
                                  detections: Dictionary(uniqueKeysWithValues: r.detections.map { ($0.key.rawValue, $0.value) }),
                                  level: r.level, floor: r.noiseFloor))
        case .hub:
            add(DeviceReading(deviceID: DeviceIdentity.id, name: "This phone", position: position.point, time: PeerLink.now,
                              detections: r.detections, level: r.level, floor: r.noiseFloor))
        }
    }

    private func addEarReading(_ e: EarReading) {
        guard role == .hub else { return }
        positions[e.deviceID] = e.position
        names[e.deviceID] = e.name
        let detections = Dictionary(uniqueKeysWithValues: e.detections.compactMap { k, v in SoundKind(rawValue: k).map { ($0, v) } })
        add(DeviceReading(deviceID: e.deviceID, name: e.name, position: e.position.point, time: e.hubTime,
                          detections: detections, level: e.level, floor: e.floor))
    }

    private func add(_ r: DeviceReading) {
        let now = PeerLink.now
        readings.append(r)
        readings.removeAll { !Self.isFresh($0.time, now: now, within: 3) }
        if calibrationStart != nil { calibrationSamples[r.deviceID, default: []].append(max(0, r.level - r.floor)) }

        guard hasActiveEars else { return }
        let fused = fusion.fuse(readings, now: now)
        onFused?(fused)
    }

    private static func isFresh(_ time: TimeInterval, now: TimeInterval, within seconds: TimeInterval) -> Bool {
        let age = now - time
        return age >= -0.25 && age <= seconds
    }

    // MARK: Calibration

    /// Hub: measure every phone for a few seconds while a steady sound plays in the middle of the car.
    func calibrate() {
        guard role == .hub else { return }
        calibrationSamples = [:]
        calibrationStart = PeerLink.now
        calibration = .running(progress: 0)
    }

    func resetCalibration() {
        fusion.offsets = [:]
        UserDefaults.standard.removeObject(forKey: Self.offsetsKey)
        calibration = .idle
    }

    private func finishCalibration() {
        calibrationStart = nil
        let averages = calibrationSamples.compactMapValues { $0.isEmpty ? nil : $0.reduce(0, +) / Double($0.count) }
        guard let offsets = Fusion.calibrationOffsets(averageProminence: averages) else {
            calibration = .failed(averages.count < 2
                ? "Only \(averages.count) phone sent readings. Connect the ears and switch this phone to Live, then try again."
                : "Too quiet to compare. Play a steady sound in the middle of the car and try again.")
            return
        }
        fusion.offsets = offsets
        UserDefaults.standard.set(offsets, forKey: Self.offsetsKey)
        let spread = (offsets.values.max() ?? 0) - (offsets.values.min() ?? 0)
        calibration = .done("Calibrated \(offsets.count) phones (sensitivity differed by up to \(Int(spread.rounded())) dB).")
    }

    // MARK: Status

    private func refresh() {
        connectedCount = peers.connectedNames.count
        clockSynced = peers.clockSynced

        if let start = calibrationStart {
            let progress = (PeerLink.now - start) / Self.calibrationSeconds
            if progress >= 1 { finishCalibration() } else { calibration = .running(progress: progress) }
        }

        guard role == .hub else {
            if !statuses.isEmpty { statuses = [] }
            if arrow != nil { arrow = nil }
            return
        }
        let now = PeerLink.now
        let latest = fusion.recent(readings, now: now + 0.25).reduce(into: [String: DeviceReading]()) { $0[$1.deviceID] = $1 }
        var ids = Set(positions.keys)
        ids.insert(DeviceIdentity.id)
        let next: [EarStatus] = ids.sorted().map { id in
            let isMe = id == DeviceIdentity.id
            let r = readings.last { $0.deviceID == id }
            let active = r.map { Self.isFresh($0.time, now: now, within: 2) } ?? false
            return EarStatus(id: id, name: isMe ? "This phone" : names[id] ?? "Ear",
                             position: isMe ? position : positions[id] ?? .rear, isThisPhone: isMe, isActive: active,
                             prominence: active ? r.map(fusion.prominence) ?? 0 : 0,
                             heard: latest[id].map { Array($0.detections.keys) } ?? [])
        }
        if next != statuses { statuses = next }

        let recent = fusion.recent(readings, now: now)
        let (dir, strength) = fusion.direction(recent)
        let bearing = dir.map { (atan2($0.x, $0.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) }
        let nextArrow = recent.count >= 2
            ? FusedArrow(bearing: bearing, strength: strength, devices: recent.count, isSolid: dir != nil && recent.count >= 3 && strength >= 0.3)
            : nil
        if nextArrow != arrow { arrow = nextArrow }
    }
}

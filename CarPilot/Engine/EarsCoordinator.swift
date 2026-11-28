import Combine
import Foundation
import os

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

/// The direction the phones (or the sensor pod) currently agree on, for the debug overlay.
struct FusedArrow: Equatable {
    let bearing: Double?
    let strength: Double
    let devices: Int
    let isSolid: Bool
    var origin: DirectionOrigin = .phones
}

/// What the sensor pod reports about itself, for the setup screen.
struct PodStatus: Equatable {
    var link: SensorPodLink.State = .off
    var calibrating = false
    var calibrated = false
    var calibrationFailed = false
    var clipping = false
    /// Gaps in the packet sequence since connecting.
    var lostPackets = 0
    /// Display: the ear that forwards the pod's packets (the pod sits next to that iPhone), while it does.
    var relayedBy: String?

    /// The pod's data arrives, directly over Bluetooth or through an ear.
    var isConnected: Bool { link.isConnected || relayedBy != nil }

    var summary: String {
        if link.isConnected { return link.title }
        if let relayedBy { return "Connected through \(relayedBy)" }
        return link.title
    }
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
/// from all of them, the fused direction, and calibration. Also the sensor pod (SensorPodLink): its three
/// sensors become readings `pod-left`, `pod-right`, `pod-rear`, and while it sends, the direction comes from it.
/// Everything here runs on the main queue.
final class EarsCoordinator: ObservableObject {
    @Published var role: DeviceRole {
        didSet {
            guard role != oldValue else { return }
            UserDefaults.standard.set(role.rawValue, forKey: "ears.role")
            if role == .ear && position == .center { position = .rear }
            readings = []
            calibration = .idle
            peers.start(role: role)
            updatePodLink()
            onRoleChange?()
        }
    }

    /// Where this phone sits in the car.
    @Published var position: EarPosition {
        didSet { UserDefaults.standard.set(position.rawValue, forKey: "ears.position") }
    }

    @Published var showSetup = false

    @Published private(set) var statuses: [EarStatus] = []
    @Published private(set) var arrow: FusedArrow?
    @Published private(set) var calibration: CalibrationState = .idle
    @Published private(set) var connectedCount = 0
    @Published private(set) var clockSynced = false
    @Published private(set) var local = LocalEarStatus()

    // MARK: Sensor pod
    /// Where directions come from: phones, the sensor pod, or the pod while it's connected.
    @Published var directionSource: DirectionSource {
        didSet {
            guard directionSource != oldValue else { return }
            UserDefaults.standard.set(directionSource.rawValue, forKey: "ears.directionSource")
            fusion.source = directionSource
            updatePodLink()
        }
    }
    /// The pod's live values: the latest 100 ms levels, and the direction from the last second. Nil while the pod
    /// isn't sending. Read by the relay to the Macs.
    @Published private(set) var podLevels: PodLevels?
    @Published private(set) var podStatus = PodStatus()
    /// Simulated pod (CoreBluetooth doesn't run in the simulator). Launch argument `-fakeSensorPod`.
    @Published var useFakePod: Bool {
        didSet {
            UserDefaults.standard.set(useFakePod, forKey: "ears.fakePod")
            pod.useFake = useFakePod
            updatePodLink()
        }
    }
    @Published var fakePodSound: FakeSensorPod.Sound = .circling {
        didSet { pod.fakeSound = fakePodSound }
    }
    /// Display only: this phone shows what the ears (the sensor box) hear and doesn't listen itself. For the demo's
    /// Mac 2, where the display is a simulator and the Mac's own microphone shouldn't count. Launch argument `-display`.
    @Published var displayOnly: Bool {
        didSet {
            guard displayOnly != oldValue else { return }
            UserDefaults.standard.set(displayOnly, forKey: "ears.displayOnly")
            onRoleChange?()
        }
    }
    /// Pretends this phone's classifier hears a siren (simulator only, so the pod can be tried without a real siren).
    /// Launch argument `-fakePodSiren`. Needs Live microphone, like real sounds.
    @Published var fakePhoneSiren: Bool

    /// Hub: called with the fused sounds every time a reading arrives while ears are active.
    var onFused: (([FusedSound]) -> Void)?
    /// Hub: the sensor box's Gemini answer, with the pod's direction right now (nil when unclear, or when directions
    /// come from phones) and whether that direction is solid.
    var onScene: ((EarScene, _ bearing: Double?, _ solid: Bool) -> Void)?
    var onRoleChange: (() -> Void)?

    let peers = PeerLink()
    let pod = SensorPodLink()
    private var fusion = Fusion()
    private var lastFakeSiren: TimeInterval = 0
    private var lastFakeGemini: TimeInterval = 0
    private var fakeGeminiStep = 0
    private var lastRelay: TimeInterval = 0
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
        let args = ProcessInfo.processInfo.arguments
        // -display: the demo's display on Mac 2 (a hub that only shows what the sensor box hears).
        let display = args.contains("-display")
        let role: DeviceRole = display ? .hub : defaults.string(forKey: "ears.role").flatMap(DeviceRole.init(rawValue:)) ?? .hub
        self.role = role
        position = defaults.string(forKey: "ears.position").flatMap(EarPosition.init(rawValue:)) ?? (role == .hub ? .center : .rear)
        let source = defaults.string(forKey: "ears.directionSource").flatMap(DirectionSource.init(rawValue:)) ?? .automatic
        directionSource = source
        displayOnly = display || defaults.bool(forKey: "ears.displayOnly")
        useFakePod = args.contains("-fakeSensorPod") || defaults.bool(forKey: "ears.fakePod")
        // Also from the defaults, so the demo's simulators (Tools/demo/mac2.sh writes them) keep it when iOS relaunches
        // the app without launch arguments (for example woken by the paired watch).
        fakePhoneSiren = args.contains("-fakePodSiren") || defaults.bool(forKey: "ears.fakePhoneSiren")
        fusion.offsets = (defaults.dictionary(forKey: Self.offsetsKey) as? [String: Double] ?? [:]).filter { !PodLayout.isPod($0.key) }
        fusion.source = source
        pod.useFake = useFakePod
        pod.onPacket = { [weak self] in self?.addPodPacket($0) }
        pod.onStateChange = { [weak self] state in
            self?.podStatus.link = state
            Self.log("Sensor pod: \(state.title)")
        }

        peers.onReading = { [weak self] in self?.addEarReading($0) }
        peers.onPod = { [weak self] in self?.addRelayedPod($0) }
        peers.onScene = { [weak self] in self?.addEarScene($0) }
        peers.onPodCommand = { [weak self] raw in
            guard let self, let cmd = PodCommand(rawValue: raw) else { return }
            self.pod.send(cmd)
        }
        peers.onChange = { [weak self] in
            guard let self else { return }
            let names = self.peers.connectedNames
            if names.count != self.connectedCount {
                Self.log(names.isEmpty ? "No ears connected" : "Ears connected: \(names.joined(separator: ", "))")
            }
            self.connectedCount = names.count
            self.clockSynced = self.peers.clockSynced
        }
    }

    func start() {
        guard !started else { return }
        started = true
        peers.start(role: role)
        updatePodLink()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Hub: at least one ear sent a usable reading in the last two seconds, or the sensor pod is the direction
    /// source and sending. SoundEngine then routes this phone's own reading into the fusion.
    var hasActiveEars: Bool {
        let now = PeerLink.now
        if fusion.usesPod(readings, now: now) { return true }
        return readings.contains { $0.deviceID != DeviceIdentity.id && !PodLayout.isPod($0.deviceID) && Self.isFresh($0.time, now: now, within: 2) }
    }

    /// Hub: the sensor pod is connected and sending.
    var podIsActive: Bool { fusion.podLevels(readings, now: PeerLink.now) != nil }

    // MARK: Readings

    /// This phone's own microphone reading. An ear sends it to the hub; the hub keeps it for fusion.
    func handleOwn(_ r: LiveListener.Reading) {
        switch role {
        case .ear:
            guard !fakePhoneSiren else { return }
            local = LocalEarStatus(heard: r.detections.sorted { $0.value > $1.value }.map(\.key),
                                   prominence: max(0, r.level - r.noiseFloor))
            clockSynced = peers.clockSynced
            // Until the clock is synced the hub couldn't line this reading up with the others.
            guard peers.clockSynced else { return }
            peers.send(EarReading(deviceID: DeviceIdentity.id, name: position.title, position: position, hubTime: peers.hubTime,
                                  detections: Dictionary(uniqueKeysWithValues: r.detections.map { ($0.key.rawValue, $0.value) }),
                                  level: r.level, floor: r.noiseFloor))
        case .hub:
            // The simulated siren stands in for this phone's microphone (see fakePhoneSirenTick); a display-only hub
            // doesn't listen at all.
            guard !fakePhoneSiren, !displayOnly else { return }
            if !hasActiveEars, !r.detections.isEmpty {
                let heard = r.detections.sorted { $0.value > $1.value }.map { "\($0.key.label) \(Int(($0.value * 100).rounded())) %" }
                Self.log("\(heard.joined(separator: ", ")) · \(Int((r.level - r.noiseFloor).rounded())) dB above background · no pod, no direction from it")
            }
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

    /// Gemini heard something on the sensor box. Its direction comes from the pod (the same pod the sensor box
    /// forwards); Gemini itself can't tell where a sound is.
    private func addEarScene(_ s: EarScene) {
        guard role == .hub else { return }
        var bearing: Double?, solid = false
        if directionSource != .phones, let p = podLevels, PeerLink.now - p.time < 1.5, let b = p.bearing {
            bearing = b
            solid = p.strength >= 0.5
        }
        Self.log("Gemini: \(s.sounds.map(\.label).joined(separator: ", "))\(s.transcript.isEmpty ? "" : " · \"\(s.transcript)\"")"
                 + (bearing.map { " · pod \(Int($0.rounded()))°" } ?? " · no direction"))
        onScene?(s, bearing, solid)
    }

    private func add(_ r: DeviceReading) {
        let now = PeerLink.now
        readings.append(r)
        readings.removeAll { !Self.isFresh($0.time, now: now, within: 3) }
        // The pod calibrates itself (calibratePod); phone calibration is only for phones.
        let isPod = PodLayout.isPod(r.deviceID)
        if calibrationStart != nil && !isPod { calibrationSamples[r.deviceID, default: []].append(max(0, r.level - r.floor)) }

        // Pod packets arrive 10 times a second, phone readings twice. Fuse when a phone says what it hears; the
        // direction then uses the pod's last second.
        guard !isPod, hasActiveEars else { return }
        let fused = fusion.fuse(readings, now: now)
        for f in fused { Self.log(describe(f)) }
        onFused?(fused)
    }

    // MARK: Console

    /// One line per event on the app's console (`xcrun devicectl device process launch --console …`, or Xcode's
    /// debug area), for checking the pod and the classifier from a terminal.
    private static func log(_ text: String) {
        print("[HeadsUp \(clock.string(from: Date()))] \(text)")
        fflush(stdout)  // the console is a pipe when launched from a terminal; without this, lines arrive in blocks
        logger.notice("\(text, privacy: .public)")
    }

    private static let logger = Logger(subsystem: "de.hackatum.carpilot", category: "ears")

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private func describe(_ f: FusedSound) -> String {
        var line = "\(f.kind.label) \(Int((f.confidence * 100).rounded())) % · \(Int(f.prominence.rounded())) dB above background"
        if let b = f.bearing {
            line += " · \(Int(b.rounded()))° \(Direction.sector(b)) (\(f.origin == .pod ? "pod" : "phones"), \(f.isSolid ? "solid" : "weak"))"
        } else {
            line += " · no direction (\(f.origin == .pod ? "pod: levels too similar" : "phones"))"
        }
        if let p = podLevels {
            line += " · pod L \(Int(p.left.rounded())) R \(Int(p.right.rounded())) Rear \(Int(p.rear.rounded())) dB"
        }
        return line
    }

    private static func isFresh(_ time: TimeInterval, now: TimeInterval, within seconds: TimeInterval) -> Bool {
        let age = now - time
        return age >= -0.25 && age <= seconds
    }

    // MARK: Sensor pod

    /// Bluetooth runs when the pod may be used: on the hub (pod next to the display), or on an ear (pod next to the
    /// ear, which forwards its packets: the sensor box).
    private func updatePodLink() {
        if started && directionSource != .phones { pod.start() } else { pod.stop() }
    }

    private func addPodPacket(_ packet: PodPacket) {
        switch role {
        case .hub:
            ingestPod(packet, time: PeerLink.now)
        case .ear:
            updatePodStatus(packet)
            let (dir, strength) = Fusion.podDirection(packet.prominence, minimumStrength: fusion.podMinimumStrength)
            podLevels = PodLevels(left: packet.prominence[PodSensor.left.rawValue], right: packet.prominence[PodSensor.right.rawValue],
                                  rear: packet.prominence[PodSensor.rear.rawValue], bearing: dir.map(Self.bearing),
                                  strength: strength, time: PeerLink.now)
            guard peers.clockSynced else { return }
            peers.send(pod: PodRelay(deviceID: DeviceIdentity.id, name: position.title, hubTime: peers.hubTime, packet: packet.encoded()))
        }
    }

    /// Hub: a pod packet forwarded by an ear.
    private func addRelayedPod(_ relay: PodRelay) {
        guard role == .hub, let packet = PodPacket(data: relay.packet) else { return }
        lastRelay = PeerLink.now
        if podStatus.relayedBy != relay.name {
            podStatus.relayedBy = relay.name
            Self.log("Sensor pod: data through \(relay.name)")
        }
        ingestPod(packet, time: relay.hubTime)
    }

    private static func bearing(_ d: SIMD2<Double>) -> Double {
        (atan2(d.x, d.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    private func updatePodStatus(_ packet: PodPacket) {
        podStatus.calibrating = packet.flags.contains(.calibrating)
        podStatus.calibrated = packet.flags.contains(.calibrated)
        podStatus.calibrationFailed = packet.flags.contains(.calibrationFailed)
        podStatus.clipping = packet.flags.contains(.clipping)
        podStatus.lostPackets = pod.lostPackets
    }

    private func ingestPod(_ packet: PodPacket, time: TimeInterval) {
        let now = PeerLink.now
        for r in packet.readings(time: time) { add(r) }
        updatePodStatus(packet)
        let levels = fusion.podLevels(readings, now: now)
        let (dir, strength) = levels.map { Fusion.podDirection($0, minimumStrength: fusion.podMinimumStrength) } ?? (nil, 0)
        podLevels = PodLevels(left: packet.prominence[PodSensor.left.rawValue], right: packet.prominence[PodSensor.right.rawValue],
                              rear: packet.prominence[PodSensor.rear.rawValue],
                              bearing: dir.map(Self.bearing), strength: strength, time: now)
    }

    /// Asks the pod to calibrate: play a steady sound from the middle of the setup for 5 s. Goes through the ear
    /// when the pod is connected there.
    @discardableResult
    func calibratePod() -> Bool { sendToPod(.calibrate) }

    @discardableResult
    func resetPodCalibration() -> Bool { sendToPod(.resetCalibration) }

    private func sendToPod(_ cmd: PodCommand) -> Bool {
        if podStatus.link.isConnected { return pod.send(cmd) }
        guard role == .hub, podStatus.relayedBy != nil else { return false }
        peers.sendPodCommand(cmd.rawValue)
        return true
    }

    /// Simulator: a siren on this phone twice a second, as if the classifier heard it. On an ear it goes to the hub
    /// like a real reading (to try the sensor box with two simulators).
    private func fakePhoneSirenTick() {
        guard fakePhoneSiren, PeerLink.now - lastFakeSiren >= 0.5 else { return }
        lastFakeSiren = PeerLink.now
        switch role {
        case .hub:
            add(DeviceReading(deviceID: DeviceIdentity.id, name: "This phone", position: position.point, time: PeerLink.now,
                              detections: [.siren: 0.85], level: -28, floor: -48))
        case .ear:
            local = LocalEarStatus(heard: [.siren], prominence: 20)
            guard peers.clockSynced else { return }
            peers.send(EarReading(deviceID: DeviceIdentity.id, name: position.title, position: position, hubTime: peers.hubTime,
                                  detections: [SoundKind.siren.rawValue: 0.85], level: -28, floor: -48))
        }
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
        fakePhoneSirenTick()
        if FakeGemini.isEnabled, role == .hub, PeerLink.now - lastFakeGemini >= 3 {
            lastFakeGemini = PeerLink.now
            addEarScene(FakeGemini.scene(fakeGeminiStep))
            fakeGeminiStep += 1
        }
        if let p = podLevels, PeerLink.now - p.time > 1 { podLevels = nil }
        if podStatus.relayedBy != nil, PeerLink.now - lastRelay > 2 {
            Self.log("Sensor pod: no data through \(podStatus.relayedBy ?? "") for 2 s")
            podStatus.relayedBy = nil
        }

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

        let est = fusion.estimate(readings, now: now)
        let nextArrow = est.devices >= 2
            ? FusedArrow(bearing: est.bearing, strength: est.strength, devices: est.devices, isSolid: est.isSolid, origin: est.origin)
            : nil
        if nextArrow != arrow { arrow = nextArrow }
    }
}

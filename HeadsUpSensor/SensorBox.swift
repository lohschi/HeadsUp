import AVFoundation
import Combine
import Foundation
import os
import UIKit

/// The sensor box: this iPhone's microphone says WHAT a sound is (Apple's on-device classifier), the ESP32 sensor pod
/// next to it says WHERE it comes from (three loudness levels over Bluetooth LE). Both go to the display (the driver's
/// iPhone running HeadsUp, in the demo a simulator on Mac 2) over the phones-as-ears link, as an ear does. Only sound
/// names and numbers leave this phone, never audio. Everything here runs on the main queue.
///
/// Shared code from the HeadsUp app (CarPilot/): LiveListener (microphone + classifier), SensorPodLink (BLE),
/// SensorPodLevels (packet), Fusion (pod direction), PeerLink (link to the display).
final class SensorBox: ObservableObject {
    enum Microphone: Equatable {
        case starting, on, denied
        case failed(String)
    }

    struct Heard: Equatable, Identifiable {
        let kind: SoundKind
        let confidence: Double
        var id: SoundKind { kind }
    }

    @Published private(set) var microphone: Microphone = .starting
    /// What the classifier heard in its last window (about every half second), most confident first.
    @Published private(set) var heard: [Heard] = []
    /// dB above the microphone's background noise (300–3000 Hz), over the last second.
    @Published private(set) var loudness: Double = 0
    @Published private(set) var podState: SensorPodLink.State = .off
    /// The pod's latest levels, and the direction from its last second.
    @Published private(set) var pod: PodLevels?
    @Published private(set) var podFlags: PodPacket.Flags = []
    /// Connected to a display (HeadsUp in Display mode) and its clock is synced.
    @Published private(set) var displayConnected = false
    @Published private(set) var displaySynced = false
    /// The display this box sends to (an ear works with exactly one).
    @Published private(set) var displayName: String?

    private let listener = LiveListener()
    private let link = SensorPodLink()
    private let peers = PeerLink()
    private var podHistory: [(time: TimeInterval, levels: [Double])] = []
    private var fakeTimer: Timer?
    private var started = false
    private let minimumStrength = Fusion().podMinimumStrength

    /// Name the display shows for this phone.
    static let name = "Sensor box"

    func start() {
        guard !started else { return }
        started = true
        UIApplication.shared.isIdleTimerDisabled = true

        peers.onChange = { [weak self] in
            guard let self else { return }
            let connected = self.peers.isConnected
            let name = connected ? self.peers.hubName : nil
            self.displaySynced = self.peers.clockSynced
            guard connected != self.displayConnected || name != self.displayName else { return }
            self.displayConnected = connected
            self.displayName = name
            Self.log(connected ? "Display: connected to \(name ?? "a display")" : "Display: not connected")
        }
        // The display's Calibrate / Reset buttons reach the pod through this phone.
        peers.onPodCommand = { [weak self] raw in
            guard let cmd = PodCommand(rawValue: raw) else { return }
            self?.link.send(cmd)
        }
        peers.start(role: .ear)

        let args = ProcessInfo.processInfo.arguments
        link.useFake = args.contains("-fakeSensorPod")
        link.onStateChange = { [weak self] state in
            self?.podState = state
            Self.log("Sensor pod: \(state.title)")
        }
        link.onPacket = { [weak self] in self?.handle($0) }
        link.start()

        if args.contains("-fakePodSiren") {
            // Simulator: a siren twice a second instead of the microphone.
            microphone = .on
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                self?.handle(LiveListener.Reading(detections: [.siren: 0.85], level: -28, noiseFloor: -48, pan: nil))
            }
            RunLoop.main.add(timer, forMode: .common)
            fakeTimer = timer
        } else {
            startMicrophone()
        }
        // Keep the display's clock sync fresh in the UI.
        let sync = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.displaySynced != self.peers.clockSynced { self.displaySynced = self.peers.clockSynced }
        }
        RunLoop.main.add(sync, forMode: .common)
    }

    func calibratePod() { link.send(.calibrate) }
    func resetPodCalibration() { link.send(.resetCalibration) }

    // MARK: Microphone

    private func startMicrophone() {
        listener.onReading = { [weak self] in self?.handle($0) }
        listener.onRestart = { [weak self] result in
            switch result {
            case .success: self?.microphone = .on
            case .failure(let error): self?.microphone = .failed(error.localizedDescription)
            }
        }
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            do {
                try listener.start(stereo: false)
                microphone = .on
            } catch {
                microphone = .failed(error.localizedDescription)
            }
        case .undetermined:
            AVAudioApplication.requestRecordPermission { granted in
                DispatchQueue.main.async {
                    if granted { self.startMicrophone() } else { self.microphone = .denied }
                }
            }
        default:
            microphone = .denied
        }
    }

    private func handle(_ r: LiveListener.Reading) {
        heard = r.detections.sorted { $0.value > $1.value }.map { Heard(kind: $0.key, confidence: $0.value) }
        loudness = max(0, r.level - r.noiseFloor)

        if peers.clockSynced {
            peers.send(EarReading(deviceID: DeviceIdentity.id, name: Self.name, position: .center, hubTime: peers.hubTime,
                                  detections: Dictionary(uniqueKeysWithValues: r.detections.map { ($0.key.rawValue, $0.value) }),
                                  level: r.level, floor: r.noiseFloor))
        }
        if !heard.isEmpty { Self.log(describe()) }
    }

    // MARK: Sensor pod

    private func handle(_ packet: PodPacket) {
        let now = PeerLink.now
        podFlags = packet.flags
        // Direction from the last second, the same span the classifier judges.
        podHistory.append((now, packet.prominence))
        podHistory.removeAll { now - $0.time > 1 }
        let mean = (0..<3).map { i in podHistory.map { $0.levels[i] }.reduce(0, +) / Double(podHistory.count) }
        let (dir, strength) = Fusion.podDirection(mean, minimumStrength: minimumStrength)
        pod = PodLevels(left: packet.prominence[PodSensor.left.rawValue], right: packet.prominence[PodSensor.right.rawValue],
                        rear: packet.prominence[PodSensor.rear.rawValue],
                        bearing: dir.map { (atan2($0.x, $0.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) },
                        strength: strength, time: now)

        guard peers.clockSynced else { return }
        peers.send(pod: PodRelay(deviceID: DeviceIdentity.id, name: Self.name, hubTime: peers.hubTime, packet: packet.encoded()))
    }

    // MARK: Text

    /// "Siren 85 % · 18 dB above background · 270° Left (pod, solid) · pod L 14 R 3 Rear 8 dB"
    func describe() -> String {
        let what = heard.map { "\($0.kind.label) \(Int(($0.confidence * 100).rounded())) %" }.joined(separator: ", ")
        var line = "\(what.isEmpty ? "Nothing important" : what) · \(Int(loudness.rounded())) dB above background"
        if let p = pod {
            if let b = p.bearing {
                line += " · \(Int(b.rounded()))° \(Direction.sector(b)) (pod, \(p.strength >= Fusion.podSolidStrength ? "solid" : "weak"))"
            } else {
                line += " · no direction (pod levels too similar)"
            }
            line += " · pod L \(Int(p.left.rounded())) R \(Int(p.right.rounded())) Rear \(Int(p.rear.rounded())) dB"
        } else {
            line += " · no pod"
        }
        return line
    }

    /// One line on the console (`xcrun devicectl device process launch --console …` or Xcode) and in the system log.
    private static func log(_ text: String) {
        print("[Sensor \(clock.string(from: Date()))] \(text)")
        fflush(stdout)
        logger.notice("\(text, privacy: .public)")
    }

    private static let logger = Logger(subsystem: "de.hackatum.carpilot.sensor", category: "sensor")
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

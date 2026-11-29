import Foundation
import MultipeerConnectivity

// MARK: Wire format
// Mirrors the sensor side of CarPilot/Engine/PeerLink.swift (EarReading, PodRelay, EarScene, PeerMessage). Keep the case
// names, labels and field names identical: Swift's synthesized Codable is what both sides use. The sensor is frozen
// (CLAUDE.md, section 0), so these copies follow it, never the other way round.

private struct SensorReadingWire: Codable {
    let deviceID: String
    let name: String
    let position: String
    let hubTime: TimeInterval
    let detections: [String: Double]
    let level: Double
    let floor: Double
}

private struct SensorPodWire: Codable {
    let deviceID: String
    let name: String
    let hubTime: TimeInterval
    let packet: Data
}

private struct SensorSceneWire: Codable {
    struct Sound: Codable {
        let label: String
        let category: String
        let loudness: String
        let kind: String?
    }

    let deviceID: String
    let name: String
    let hubTime: TimeInterval
    let clip: Double
    let sounds: [Sound]
    let transcript: String
    let language: String
    let driving: Bool
    let summary: String
}

private enum SensorMessageWire: Codable {
    case reading(SensorReadingWire)
    case ping(id: Int, sent: TimeInterval)
    case pong(id: Int, sent: TimeInterval, hubTime: TimeInterval)
    case pod(SensorPodWire)
    case podCommand(UInt8)
    case scene(SensorSceneWire)
}

// MARK: Listener

/// Mac 1 hears the sensor box (the iPhone 12 with HeadsUp Sensor and the ESP32 pod) directly, without a HeadsUp display
/// running anywhere. It advertises itself as a display (`role: hub`, `kind: display`), and the sensor sends to every
/// display nearby: Apple's classifier result about twice a second, the pod's packet 10 times a second, and Gemini's
/// answer when the sensor has a key. From that it builds the same scene a display would relay (what + where, with the
/// display's rules: 8 dB above the background to show, 4 dB to keep, 2.5 s lifetime; direction from the pod's last
/// second) and hands it to SceneReceiver, so the edge lights and the corner view draw it.
final class SensorListener: NSObject {
    private weak var receiver: SceneReceiver?
    private let peerID = MCPeerID(displayName: "\(Host.current().localizedName ?? "Mac") (Mac 1)")
    private var session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var timer: Timer?
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()
    private var seq = 0

    /// Classifier and Gemini sounds that are one of HeadsUp's kinds, by kind: when last heard and how.
    private struct Heard {
        var firstSeen: TimeInterval
        var lastHeard: TimeInterval
        var confidence: Double
        var prominence: Double
    }
    private var heard: [String: Heard] = [:]
    /// Gemini's other sounds (water running, people talking…), shown faint and without direction.
    private var other: [(label: String, loudness: Double, until: TimeInterval, firstSeen: TimeInterval)] = []
    private var pod: (prominence: [Double], floor: [Double], time: TimeInterval)?
    private var podHistory: [(time: TimeInterval, levels: [Double])] = []
    private var sensorName = "Sensor box"
    private var lastData: TimeInterval = -.infinity
    /// The one sensor whose data is used (by device id). Two sensors' pod levels mixed would give nonsense
    /// directions, so another one is taken only after this one has been silent for 3 s.
    private var activeSensor: String?

    private func accept(_ deviceID: String, now: TimeInterval) -> Bool {
        if activeSensor == deviceID { return true }
        guard activeSensor == nil || now - lastData > 3 else { return false }
        activeSensor = deviceID
        heard = [:]
        other = []
        pod = nil
        podHistory = []
        AppModel.log("sensor: using \(deviceID.prefix(8))")
        return true
    }

    /// The display's gate (SoundEngine.showAboveBackground / keepAboveBackground).
    static let show = 8.0
    static let keep = 4.0
    static let life = 2.5

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(receiver: SceneReceiver) {
        self.receiver = receiver
        super.init()
    }

    func start() {
        guard session == nil else { return }
        let session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self
        self.session = session
        let advertiser = MCNearbyServiceAdvertiser(peer: peerID, discoveryInfo: ["role": "hub", "kind": "display"],
                                                   serviceType: EarHub.serviceType)
        advertiser.delegate = self
        advertiser.startAdvertisingPeer()
        self.advertiser = advertiser
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.publish() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        AppModel.log("sensor: waiting for a HeadsUp Sensor (advertising as a display)")
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        advertiser?.stopAdvertisingPeer()
        advertiser = nil
        session?.disconnect()
        session = nil
    }

    // MARK: Messages

    private func handle(_ message: SensorMessageWire, from peer: MCPeerID, session: MCSession) {
        let now = Self.now
        switch message {
        case .ping(let id, let sent):
            // The sensor syncs its clock to ours: its hubTime values are then on this Mac's uptime clock.
            if let data = try? encoder.encode(SensorMessageWire.pong(id: id, sent: sent, hubTime: now)) {
                try? session.send(data, toPeers: [peer], with: .reliable)
            }
        case .reading(let r):
            guard accept(r.deviceID, now: now) else { return }
            sensorName = r.name
            lastData = now
            let prominence = r.level - r.floor
            for (kind, confidence) in r.detections {
                note(kind, confidence: confidence, prominence: prominence, now: now)
            }
        case .pod(let p):
            guard accept(p.deviceID, now: now) else { return }
            lastData = now
            guard let packet = Self.parse(p.packet) else { return }
            pod = (packet.prominence, packet.floor, now)
            podHistory.append((now, packet.prominence))
            podHistory.removeAll { now - $0.time > 1 }
        case .scene(let s):
            guard accept(s.deviceID, now: now) else { return }
            lastData = now
            for sound in s.sounds {
                let loud = sound.loudness == "loud" ? 0.8 : sound.loudness == "clear" ? 0.5 : 0.25
                if let kind = sound.kind, let k = SceneKind(rawValue: kind), !k.isInCabin {
                    // One of HeadsUp's sounds: like the classifier's, with the pod's direction.
                    note(kind, confidence: 0.8, prominence: Self.show + 12 * loud, now: now)
                } else {
                    let first = other.first { $0.label == sound.label }?.firstSeen ?? now
                    other.removeAll { $0.label == sound.label }
                    other.append((sound.label, loud, now + s.clip + 1.5, first))
                }
            }
            let words = s.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { receiver?.setWords(words, language: s.language) }
        case .pong, .podCommand:
            break
        }
    }

    private func note(_ kind: String, confidence: Double, prominence: Double, now: TimeInterval) {
        let showing = heard[kind].map { now - $0.lastHeard < Self.life } ?? false
        let cabin = SceneKind(rawValue: kind)?.isInCabin == true
        guard cabin || prominence >= (showing ? Self.keep : Self.show) else { return }
        var h = heard[kind] ?? Heard(firstSeen: now, lastHeard: now, confidence: confidence, prominence: prominence)
        if !showing { h.firstSeen = now }
        h.lastHeard = now
        h.confidence = confidence
        h.prominence = prominence
        heard[kind] = h
    }

    // MARK: Scene

    /// Ten times a second while the sensor sends: the scene for SceneReceiver.
    private func publish() {
        let now = Self.now
        guard now - lastData < 3, let receiver else { return }
        heard = heard.filter { now - $0.value.lastHeard < Self.life }
        other.removeAll { now > $0.until }

        var podWire: PodLevelsWire?
        var bearing: Double?, strength = 0.0
        if let pod, now - pod.time < 1, !podHistory.isEmpty {
            let mean = (0..<3).map { i in podHistory.map { $0.levels[i] }.reduce(0, +) / Double(podHistory.count) }
            (bearing, strength) = Self.direction(mean)
            podWire = PodLevelsWire(left: pod.prominence[0], right: pod.prominence[1], rear: pod.prominence[2],
                                    bearing: bearing, strength: strength, time: pod.time)
        }

        var events: [SceneEventWire] = []
        // The sensor's fake fire alarm: a siren heard just before it (or the alarm itself, heard as one) isn't shown.
        let fireAlarm = heard[SceneKind.fireAlarm.rawValue] != nil
        for (kind, h) in heard {
            if fireAlarm && kind == SceneKind.siren.rawValue { continue }
            let cabin = SceneKind(rawValue: kind)?.isInCabin == true
            let age = now - h.firstSeen
            events.append(SceneEventWire(id: Self.id(for: kind), kind: kind, bearing: cabin ? nil : bearing, distance: nil,
                                         loudness: min(1, max(0, (h.prominence - 4) / 26)), prominence: h.prominence,
                                         directionSolid: strength >= 0.5, isInCabin: cabin, trend: "steady", age: age,
                                         life: age + max(0, Self.life - (now - h.lastHeard)), confidence: h.confidence, live: true))
        }
        for o in other.prefix(4) {
            let age = now - o.firstSeen
            events.append(SceneEventWire(id: Self.id(for: "gemini:" + o.label.lowercased()), kind: o.label, bearing: nil,
                                         distance: nil, loudness: o.loudness, prominence: 0, directionSolid: false,
                                         isInCabin: false, trend: "steady", age: age, life: age + (o.until - now),
                                         confidence: 0.5, live: true))
        }
        seq += 1
        let snapshot = SceneSnapshot(type: "scene", seq: seq, t: Date().timeIntervalSince1970, mode: "live", source: sensorName,
                                     events: events, alert: nil, arrow: nil, podLevels: podWire)
        receiver.ingestDirect(snapshot, source: sensorName)
    }

    /// Stable ids per sound, so each keeps its track (and trail) from frame to frame.
    private static var ids: [String: Int] = [:]
    private static func id(for key: String) -> Int {
        if let id = ids[key] { return id }
        let id = 100_000 + ids.count
        ids[key] = id
        return id
    }

    // MARK: Pod

    /// The 20-byte pod packet (docs/sensor-pod-ble.md): prominence and floor per sensor (left, right, rear).
    private static func parse(_ data: Data) -> (prominence: [Double], floor: [Double])? {
        let b = [UInt8](data)
        guard b.count >= 20, b[0] == 1 else { return nil }
        func i16(_ i: Int) -> Double { Double(Int16(bitPattern: UInt16(b[i]) | UInt16(b[i + 1]) << 8)) / 10 }
        return ((0..<3).map { i16(7 + 2 * $0) }, (0..<3).map { i16(13 + 2 * $0) })
    }

    /// Same formula as the iPhone (Fusion.podDirection) for left / right / behind: p = A + B·cos(θ − φ) through the
    /// three levels gives s = (R − L)/2, c = (L + R)/2 − rear, θ = atan2(s, c). Strength = B / 6 dB; unclear below 0.25.
    private static func direction(_ p: [Double]) -> (Double?, Double) {
        let s = (p[1] - p[0]) / 2, c = (p[0] + p[1]) / 2 - p[2]
        let strength = min(1, (s * s + c * c).squareRoot() / 6)
        guard strength >= 0.25 else { return (nil, strength) }
        return ((atan2(s, c) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360), strength)
    }
}

extension SensorListener: MCSessionDelegate {
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        let names = [MCSessionState.notConnected: "left", .connecting: "connecting", .connected: "connected"]
        AppModel.log("sensor: \(peerID.displayName) \(names[state] ?? "?")")
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard let message = try? decoder.decode(SensorMessageWire.self, from: data) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, session === self.session else { return }
            self.handle(message, from: peerID, session: session)
        }
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}

extension SensorListener: MCNearbyServiceAdvertiserDelegate {
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?,
                    invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        invitationHandler(true, session)
    }

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        AppModel.log("sensor: can't advertise: \(error.localizedDescription)")
    }
}

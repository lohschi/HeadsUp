import Combine
import Foundation
import MultipeerConnectivity

// MARK: Wire format
// Mirrors CarPilot/Engine/PeerLink.swift (Person 1's multi-phone code). Keep the case names, labels and field names
// identical, or iPhones can no longer talk to the Mac. Swift's synthesized Codable is what both sides use.

private struct EarReadingWire: Codable {
    let deviceID: String
    let name: String
    let position: String
    let hubTime: TimeInterval
    let detections: [String: Double]
    let level: Double
    let floor: Double
}

private enum PeerMessageWire: Codable {
    case reading(EarReadingWire)
    case ping(id: Int, sent: TimeInterval)
    case pong(id: Int, sent: TimeInterval, hubTime: TimeInterval)
}

/// Where an iPhone ear sits, in desk terms. The raw values are the iPhone app's EarPosition values:
/// on the iPhone choose "Front left" for left of you, "Front right" for right of you, "Rear" for behind you.
enum DeskSpot: String, CaseIterable {
    case frontLeft, frontRight, rear, center

    var title: String {
        switch self {
        case .frontLeft: return "Left of you"
        case .frontRight: return "Right of you"
        case .rear: return "Behind you"
        case .center: return "By the Mac"
        }
    }

    /// Metres, x to the right, y ahead (towards the screen), the user at (0, 0).
    var point: SIMD2<Double> {
        switch self {
        case .frontLeft: return [-1.0, 0.3]
        case .frontRight: return [1.0, 0.3]
        case .rear: return [0, -1.2]
        case .center: return [0, 0.6]
        }
    }
}

/// One microphone taking part in the direction guess: an iPhone ear, or the Mac itself.
struct EarInfo: Identifiable, Equatable {
    let id: String
    let name: String
    let spot: DeskSpot
    let isMac: Bool
    let isActive: Bool
    /// dB above its own background noise, after calibration.
    let prominence: Double
}

/// Lets iPhones running HeadsUp in "Ear" mode act as extra microphones around the desk. They send their loudness
/// about twice a second (numbers only, never audio). A sound is loudest on the phone closest to it, so the weighted
/// average of the phones' positions points towards it. This is the fallback when there is no microphone array.
final class EarHub: NSObject, ObservableObject {
    static let serviceType = "headsup-ears"   // same as PeerLink.serviceType and NSBonjourServices
    static let macID = "this-mac"

    @Published private(set) var ears: [EarInfo] = []
    @Published private(set) var calibrationMessage: String?
    @Published private(set) var isCalibrating = false

    /// Readings older than this are ignored.
    var window: TimeInterval = 0.8
    /// Below this the microphones hear the sound about equally loud, so no direction is shown.
    var minimumStrength = 0.15

    private struct Reading {
        let id: String
        let name: String
        let spot: DeskSpot
        let time: TimeInterval
        let level: Double
        let floor: Double
    }

    private let peerID = MCPeerID(displayName: Host.current().localizedName ?? "Mac")
    private var session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var latest: [String: Reading] = [:]
    private var offsets: [String: Double] = (UserDefaults.standard.dictionary(forKey: "ears.offsets") as? [String: Double]) ?? [:]
    private var calibrationSamples: [String: [Double]]?
    private var refreshTimer: Timer?
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()
    private(set) var running = false

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func start() {
        guard !running else { return }
        running = true
        let session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self
        self.session = session
        let advertiser = MCNearbyServiceAdvertiser(peer: peerID, discoveryInfo: ["role": "hub"], serviceType: Self.serviceType)
        advertiser.delegate = self
        advertiser.startAdvertisingPeer()
        self.advertiser = advertiser
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.publish() }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    func stop() {
        running = false
        advertiser?.stopAdvertisingPeer()
        session?.disconnect()
        advertiser = nil
        session = nil
        refreshTimer?.invalidate()
        refreshTimer = nil
        latest = latest.filter { $0.key == Self.macID }
        publish()
    }

    var connectedPhones: Int { session?.connectedPeers.count ?? 0 }

    /// The Mac's own microphone, about ten times a second.
    func addMacLevel(level: Double, floor: Double) {
        add(Reading(id: Self.macID, name: "This Mac", spot: .center, time: Self.now, level: level, floor: floor))
    }

    // MARK: Direction

    private func prominence(_ r: Reading) -> Double { max(0, r.level - r.floor + (offsets[r.id] ?? 0)) }

    private func recent() -> [Reading] {
        let now = Self.now
        return latest.values.filter { now - $0.time <= window }.sorted { $0.id < $1.id }
    }

    /// The direction the microphones agree on right now, or nil with fewer than two phones or no clear difference.
    func direction() -> SoundPlace? {
        let readings = recent()
        let phones = readings.filter { $0.id != Self.macID }
        guard !phones.isEmpty, readings.count >= 2 else { return nil }
        let centre = readings.reduce(SIMD2<Double>.zero) { $0 + $1.spot.point } / Double(readings.count)
        let spread = readings.map { length($0.spot.point - centre) }.max() ?? 0
        guard spread > 0.01 else { return nil }
        var sum = SIMD2<Double>.zero, total = 0.0
        for r in readings {
            let w = pow(10, prominence(r) / 20)
            sum += w * (r.spot.point - centre)
            total += w
        }
        let v = sum / total
        let strength = min(1, length(v) / spread)
        guard strength >= minimumStrength else { return nil }
        let bearing = (atan2(v.x, v.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        // Phones only left and right of the desk can't tell ahead from behind.
        let spots = Set(readings.map(\.spot))
        let ambiguous = !spots.contains(.rear) && spots.count < 3
        return SoundPlace(bearing: bearing, confidence: strength, frontBackAmbiguous: ambiguous,
                          source: "\(phones.count) iPhone\(phones.count == 1 ? "" : "s")")
    }

    private func length(_ v: SIMD2<Double>) -> Double { (v.x * v.x + v.y * v.y).squareRoot() }

    // MARK: Calibration

    /// Play a steady sound (music, a fan) from the middle of the room for 5 seconds: every microphone should then
    /// hear it equally loud, and the differences are stored as corrections.
    func calibrate() {
        guard !isCalibrating else { return }
        isCalibrating = true
        calibrationMessage = "Calibrating… keep a steady sound playing in the middle of the room"
        calibrationSamples = [:]
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.finishCalibration() }
    }

    private func finishCalibration() {
        isCalibrating = false
        let samples = calibrationSamples ?? [:]
        calibrationSamples = nil
        let averages = samples.compactMapValues { $0.isEmpty ? nil : $0.reduce(0, +) / Double($0.count) }
        guard averages.count >= 2 else { calibrationMessage = "Needs at least one iPhone connected"; return }
        guard averages.values.min() ?? 0 >= 3 else { calibrationMessage = "Too quiet; play something louder"; return }
        let mean = averages.values.reduce(0, +) / Double(averages.count)
        offsets = averages.mapValues { mean - $0 }
        UserDefaults.standard.set(offsets, forKey: "ears.offsets")
        calibrationMessage = "Calibrated \(averages.count) microphones"
    }

    // MARK: Readings

    private func add(_ r: Reading) {
        latest[r.id] = r
        if calibrationSamples != nil {
            calibrationSamples?[r.id, default: []].append(max(0, r.level - r.floor))
        }
    }

    private func publish() {
        let now = Self.now
        latest = latest.filter { now - $0.value.time < 10 }
        let list = latest.values.sorted { ($0.id == Self.macID ? 0 : 1, $0.name) < ($1.id == Self.macID ? 0 : 1, $1.name) }.map {
            EarInfo(id: $0.id, name: $0.name, spot: $0.spot, isMac: $0.id == Self.macID, isActive: now - $0.time < 2,
                    prominence: prominence($0))
        }
        if list != ears { ears = list }
    }

    private func handle(_ message: PeerMessageWire, from peer: MCPeerID) {
        switch message {
        case .reading(let r):
            let spot = DeskSpot(rawValue: r.position) ?? .center
            if latest[r.deviceID] == nil {
                AppModel.log("ear \(peer.displayName) sends readings: spot \(spot.title), level \(Int(r.level)) dB, floor \(Int(r.floor)) dB")
            }
            // The phone's own clock is synced to ours, but arrival time is good enough for "recent".
            add(Reading(id: r.deviceID, name: peer.displayName, spot: spot, time: Self.now, level: r.level, floor: r.floor))
        case .ping(let id, let sent):
            send(.pong(id: id, sent: sent, hubTime: Self.now), to: peer)
        case .pong:
            break
        }
    }

    private func send(_ message: PeerMessageWire, to peer: MCPeerID) {
        guard let session, let data = try? encoder.encode(message) else { return }
        try? session.send(data, toPeers: [peer], with: .reliable)
    }
}

extension EarHub: MCSessionDelegate {
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        let names = [MCSessionState.notConnected: "disconnected", .connecting: "connecting", .connected: "connected"]
        AppModel.log("ear \(peerID.displayName): \(names[state] ?? "?")")
        DispatchQueue.main.async { self.objectWillChange.send(); self.publish() }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard let message = try? decoder.decode(PeerMessageWire.self, from: data) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, session === self.session else { return }
            self.handle(message, from: peerID)
        }
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}

extension EarHub: MCNearbyServiceAdvertiserDelegate {
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?,
                    invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        DispatchQueue.main.async { invitationHandler(true, self.session) }
    }

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {}
}

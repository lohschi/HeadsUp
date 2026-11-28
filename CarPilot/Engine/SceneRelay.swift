import Combine
import MultipeerConnectivity
import UIKit

// MARK: Wire format
// Documented in docs/scene-relay.md and mirrored byte for byte in HeadsUpMac/SceneReceiver.swift. Keep the type names'
// field names and the string values identical on both sides (Swift's synthesized Codable is what both use), or the
// Macs can no longer read the iPhone. Only numbers and labels, never audio.

/// Everything a mirror needs to draw what the source iPhone shows right now. Sent 10 times a second.
struct SceneSnapshot: Codable, Equatable {
    static let currentVersion = 1

    /// Format version. A receiver ignores snapshots with a higher major version than it knows.
    var v: Int = SceneSnapshot.currentVersion
    /// "hello" (reliable, once when a receiver connects) or "scene" (unreliable, 10 times a second).
    var type: String
    /// Counts up with every snapshot, so a receiver can drop one that arrives late.
    var seq: Int
    /// Sender's clock when it was made, seconds since 1970.
    var t: TimeInterval
    /// SoundEngine.Mode raw value of the source: "live", "demo", "replay".
    var mode: String
    /// The source iPhone's name, for "Connected to …".
    var source: String
    var events: [SceneEventWire]
    /// The big alert the source shows, or nil when it shows "All clear".
    var alert: SceneAlertWire?
    /// The direction the phones agree on (phones as ears), or nil.
    var arrow: SceneArrowWire?
    /// Raw sensor pod levels (left, right, rear). Nil until the pod is connected.
    var podLevels: PodLevelsWire?
    /// What Gemini heard on the sensor box lately (all its sounds and the words said), nil without. Optional and
    /// iPhone-to-iPhone only: HeadsUpMac doesn't read it (unknown keys are ignored), so it isn't in SceneReceiver.
    var nearby: SceneNearbyWire? = nil
}

/// GeminiNearby on the wire.
struct SceneNearbyWire: Codable, Equatable {
    struct Sound: Codable, Equatable {
        var label: String
        var category: String
        /// SoundKind raw value, or nil.
        var kind: String?
    }
    /// Counts up with each Gemini answer on the source.
    var id: Int
    var sounds: [Sound]
    var transcript: String
    var language: String
    var driving: Bool
    /// Seconds since the source got the answer.
    var age: Double

    init(_ n: GeminiNearby) {
        id = n.id
        sounds = n.sounds.map { Sound(label: $0.label, category: $0.category, kind: $0.kind?.rawValue) }
        transcript = n.transcript
        language = n.language
        driving = n.driving
        age = (Date().timeIntervalSince(n.time) * 10).rounded() / 10
    }

    var model: GeminiNearby {
        GeminiNearby(id: id, sounds: sounds.map { .init(label: $0.label, category: $0.category, kind: $0.kind.flatMap(SoundKind.init)) },
                     transcript: transcript, language: language, driving: driving, time: Date().addingTimeInterval(-age))
    }
}

/// One sound, as `SoundEvent` on the source.
struct SceneEventWire: Codable, Equatable {
    /// Stays the same for as long as the sound is shown, so mirrors keep their animations.
    var id: Int
    /// SoundKind raw value.
    var kind: String
    /// Degrees clockwise from straight ahead, nil when the direction is unknown (and always for cabin sounds).
    var bearing: Double?
    /// Metres, only when actually known (demo sounds).
    var distance: Double?
    /// 0 (just audible) … 1 (very loud).
    var loudness: Double
    /// dB above the visibility threshold. Negative means too quiet to show.
    var prominence: Double
    /// Several sensors clearly agree on the direction (not "approx.").
    var directionSolid: Bool
    var isInCabin: Bool
    /// "approaching", "movingAway" or "steady".
    var trend: String
    /// Seconds since it appeared (negative: appears in a moment) and how long it lasts in total.
    var age: Double
    var life: Double
    var confidence: Double
    /// Heard by a microphone (live, recorded drive) rather than simulated (demo).
    var live: Bool
}

/// The source's big alert, with its texts, so a receiver without the app's alert logic can show it.
struct SceneAlertWire: Codable, Equatable {
    /// Id of the event in `events` the alert is about.
    var id: Int
    var kind: String
    var title: String
    var whereLine: String
    var detailLine: String
    var hint: String
    /// "critical" or "warning", as on the watch.
    var urgency: String
    var bearing: Double?
}

/// EarsCoordinator.arrow: where the phones (or the pod) think the loudest sound is, even without a name for it.
struct SceneArrowWire: Codable, Equatable {
    var bearing: Double?
    var strength: Double
    var devices: Int
    var isSolid: Bool
}

/// Same field names as `PodLevels` in CarPilot/Engine/SensorPodLevels.swift, kept as its own
/// type so the wire format stays independent of the app type.
struct PodLevelsWire: Codable, Equatable {
    /// dB above each sensor's background, after calibration.
    var left: Double
    var right: Double
    var rear: Double
    /// Degrees clockwise from ahead, nil when unclear.
    var bearing: Double?
    /// 0…1, how clearly one side is louder.
    var strength: Double
    var time: TimeInterval
}

// MARK: Relay

/// Shares what this iPhone shows (its "scene") with Macs and other iPhones nearby, or shows another iPhone's scene.
///
/// - source: the real iPhone at the setup. Advertises `role: scene-source` and sends a snapshot 10 times a second.
/// - mirror: finds a source, joins, and hands every snapshot to `onSnapshot` (SoundEngine's Mirror mode).
/// - off: nothing.
///
/// Uses MultipeerConnectivity on the same service type as the phones-as-ears link (`headsup-ears`, already in
/// NSBonjourServices), with its own peer id and session. The two never mix: ears and the Mac's EarHub only look at
/// peers with `role: hub`, the relay only at `role: scene-source`. A source takes up to 7 receivers at once, each in
/// its own MCSession: one shared session would be a mesh, where Multipeer also tries to link the receivers with each
/// other and drops them when that fails (seen as connections flapping every couple of seconds).
/// Callbacks arrive on the main queue.
final class SceneRelay: NSObject, ObservableObject {
    enum Role: String { case source, mirror, off }

    static let serviceType = PeerLink.serviceType
    static let sourceRole = "scene-source"
    static let sendInterval = 0.1
    private static let maxReceivers = 7

    @Published private(set) var role: Role = .off
    /// Source: names of the receivers. Mirror: the source it is connected to (at most one).
    @Published private(set) var connectedNames: [String] = []

    /// Mirror: a snapshot arrived.
    var onSnapshot: ((SceneSnapshot) -> Void)?
    /// Source: builds the snapshot to send.
    var makeSnapshot: ((_ type: String, _ seq: Int) -> SceneSnapshot)?

    private let peerID: MCPeerID
    /// Mirror: the session with the source.
    private var session: MCSession?
    /// Source: one session per receiver, by the receiver's peer name.
    private var receivers: [String: MCSession] = [:]
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var timer: Timer?
    private var seq = 0
    private var lastSeq: [MCPeerID: Int] = [:]
    /// Mirror: sources seen, and whether each is a simulator (a real iPhone is preferred).
    private var sources: [MCPeerID: Bool] = [:]
    private var invitedAt: [MCPeerID: Date] = [:]
    /// When the last invitation went out; cleared when it connects or fails.
    private var pendingInvite: Date?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    override init() {
        let suffix = DeviceIdentity.id.prefix(4)
        peerID = MCPeerID(displayName: "\(UIDevice.current.name) \(suffix)")
        super.init()
    }

    var isConnected: Bool { !connectedNames.isEmpty }

    func setRole(_ role: Role) {
        guard role != self.role else { return }
        stop()
        self.role = role
        switch role {
        case .source:
            let info = ["role": Self.sourceRole, "sim": Self.isSimulator ? "1" : "0"]
            let advertiser = MCNearbyServiceAdvertiser(peer: peerID, discoveryInfo: info, serviceType: Self.serviceType)
            advertiser.delegate = self
            advertiser.startAdvertisingPeer()
            self.advertiser = advertiser
            schedule(every: Self.sendInterval) { [weak self] in self?.broadcast() }
        case .mirror:
            let session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
            session.delegate = self
            self.session = session
            let browser = MCNearbyServiceBrowser(peer: peerID, serviceType: Self.serviceType)
            browser.delegate = self
            browser.startBrowsingForPeers()
            self.browser = browser
            // Invitations sometimes go unanswered (the source restarted, Wi-Fi hiccup): try again every few seconds.
            schedule(every: 3) { [weak self] in self?.inviteBestSource() }
        case .off:
            break
        }
    }

    private func schedule(every interval: TimeInterval, _ block: @escaping () -> Void) {
        let timer = Timer(timeInterval: interval, repeats: true) { _ in block() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        session?.disconnect()
        receivers.values.forEach { $0.disconnect() }
        receivers = [:]
        advertiser = nil
        browser = nil
        session = nil
        sources = [:]
        invitedAt = [:]
        lastSeq = [:]
        connectedNames = []
        role = .off
    }

    // MARK: Source

    private func broadcast() {
        let live = receivers.values.filter { !$0.connectedPeers.isEmpty }
        guard role == .source, !live.isEmpty else { return }
        send(type: "scene", to: live, reliable: false)
    }

    private func send(type: String, to sessions: [MCSession], reliable: Bool) {
        guard let makeSnapshot else { return }
        seq += 1
        guard let data = try? encoder.encode(makeSnapshot(type, seq)) else { return }
        for s in sessions where !s.connectedPeers.isEmpty {
            try? s.send(data, toPeers: s.connectedPeers, with: reliable ? .reliable : .unreliable)
        }
    }

    // MARK: Mirror

    /// Joins the best source in sight unless already connected: a real iPhone before a simulator.
    private func inviteBestSource() {
        guard role == .mirror, var session, let browser else { return }
        // Showing a simulator while a real iPhone is in sight (someone else's simulator on the same Wi-Fi): switch.
        let connected = session.connectedPeers
        if !connected.isEmpty, connected.allSatisfy({ sources[$0] == true }), let device = sources.first(where: { !$0.value })?.key {
            session.disconnect()
            session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
            session.delegate = self
            self.session = session
            invitedAt[device] = nil
            pendingInvite = nil
            lastSeq = [:]
            updateConnections()
        }
        let now = Date()
        // One invitation at a time: two at once can both connect, and then the wrong one may win.
        guard session.connectedPeers.isEmpty, now.timeIntervalSince(pendingInvite ?? .distantPast) > 8 else { return }
        let candidates = sources.filter { now.timeIntervalSince(invitedAt[$0.key] ?? .distantPast) > 8 }
        guard let best = candidates.min(by: { ($0.value ? 1 : 0, $0.key.displayName) < ($1.value ? 1 : 0, $1.key.displayName) })?.key
        else { return }
        invitedAt[best] = now
        pendingInvite = now
        browser.invitePeer(best, to: session, withContext: nil, timeout: 8)
    }

    private func receive(_ snapshot: SceneSnapshot, from peer: MCPeerID) {
        guard role == .mirror, snapshot.v <= SceneSnapshot.currentVersion else { return }
        // A "hello" restarts the count (the source may have restarted); otherwise drop late, out-of-order packets.
        if snapshot.type != "hello", let last = lastSeq[peer], snapshot.seq <= last { return }
        lastSeq[peer] = snapshot.seq
        onSnapshot?(snapshot)
    }

    private func updateConnections() {
        let peers = role == .source ? receivers.values.flatMap(\.connectedPeers) : session?.connectedPeers ?? []
        connectedNames = peers.map { Self.shortName($0.displayName) }.sorted()
    }

    private func owns(_ session: MCSession) -> Bool { session === self.session || receivers.values.contains { $0 === session } }

    /// "iPhone 12 3F2A" → "iPhone 12": the suffix only keeps two phones with the same name apart on the wire.
    static func shortName(_ displayName: String) -> String {
        let parts = displayName.split(separator: " ")
        guard parts.count > 1, let last = parts.last, last.count == 4, last.allSatisfy(\.isHexDigit) else { return displayName }
        return parts.dropLast().joined(separator: " ")
    }
}

extension SceneRelay: MCSessionDelegate {
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.owns(session) else { return }
            if state != .connecting && session === self.session { self.pendingInvite = nil }
            switch state {
            case .connected:
                // The full state at once, reliably, so a new receiver doesn't start empty.
                if self.role == .source { self.send(type: "hello", to: [session], reliable: true) }
            case .notConnected:
                self.lastSeq[peerID] = nil
                if self.role == .source, self.receivers[peerID.displayName] === session { self.receivers[peerID.displayName] = nil }
                if self.role == .mirror { self.invitedAt[peerID] = nil; self.inviteBestSource() }
            default:
                break
            }
            self.updateConnections()
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard let snapshot = try? decoder.decode(SceneSnapshot.self, from: data) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.owns(session) else { return }
            self.receive(snapshot, from: peerID)
        }
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}

extension SceneRelay: MCNearbyServiceAdvertiserDelegate {
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?,
                    invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.role == .source else { return invitationHandler(false, nil) }
            // A receiver that rejoins after a drop replaces its old session.
            let name = peerID.displayName
            self.receivers.removeValue(forKey: name)?.disconnect()
            guard self.receivers.count < Self.maxReceivers else { return invitationHandler(false, nil) }
            let session = MCSession(peer: self.peerID, securityIdentity: nil, encryptionPreference: .required)
            session.delegate = self
            self.receivers[name] = session
            invitationHandler(true, session)
        }
    }

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {}
}

extension SceneRelay: MCNearbyServiceBrowserDelegate {
    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, browser === self.browser, info?["role"] == Self.sourceRole else { return }
            self.sources[peerID] = info?["sim"] == "1"
            // Peers are reported one by one: wait a moment so a real iPhone found right after a simulator still wins.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.inviteBestSource() }
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        DispatchQueue.main.async { [weak self] in
            guard let self, browser === self.browser else { return }
            self.sources[peerID] = nil
            self.invitedAt[peerID] = nil
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {}
}

// MARK: Building a snapshot

extension SoundEngine {
    /// What this iPhone shows right now, as sent to mirrors.
    func sceneSnapshot(type: String, seq: Int) -> SceneSnapshot {
        let wire = events.map { ev in
            SceneEventWire(id: ev.id, kind: ev.kind.rawValue, bearing: ev.bearing.map { ($0 * 10).rounded() / 10 },
                           distance: ev.distance.map { ($0 * 10).rounded() / 10 }, loudness: ev.loudness, prominence: ev.prominence,
                           directionSolid: ev.directionSolid, isInCabin: ev.kind.isInCabin, trend: ev.trend.wireName,
                           age: ev.age, life: ev.life, confidence: ev.confidence, live: ev.isLive)
        }
        let alertWire = alert.map { a in
            SceneAlertWire(id: a.eventID, kind: a.kind.rawValue, title: a.title, whereLine: a.whereLine, detailLine: a.detailLine,
                           hint: a.hint, urgency: a.urgency == .critical ? "critical" : "warning", bearing: a.bearing)
        }
        let arrowWire = ears.arrow.map { SceneArrowWire(bearing: $0.bearing, strength: $0.strength, devices: $0.devices, isSolid: $0.isSolid) }
        return SceneSnapshot(type: type, seq: seq, t: Date().timeIntervalSince1970, mode: mode.rawValue,
                             source: SceneRelay.shortName(UIDevice.current.name), events: wire, alert: alertWire, arrow: arrowWire,
                             podLevels: ears.podLevels.map { PodLevelsWire(left: $0.left, right: $0.right, rear: $0.rear,
                                                                           bearing: $0.bearing, strength: $0.strength, time: $0.time) },
                             nearby: nearby.map(SceneNearbyWire.init))
    }
}

extension Trend {
    var wireName: String {
        switch self {
        case .approaching: return "approaching"
        case .movingAway: return "movingAway"
        case .steady: return "steady"
        }
    }

    init(wireName: String) {
        switch wireName {
        case "approaching": self = .approaching
        case "movingAway": self = .movingAway
        default: self = .steady
        }
    }
}

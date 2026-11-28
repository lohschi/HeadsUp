import MultipeerConnectivity
import UIKit

/// What an ear sends to the hub about twice a second. Numbers only, never audio.
struct EarReading: Codable {
    let deviceID: String
    let name: String
    let position: EarPosition
    /// Seconds on the hub's clock (the ear's clock plus the synced offset).
    let hubTime: TimeInterval
    /// SoundKind raw value → classifier confidence.
    let detections: [String: Double]
    let level: Double
    let floor: Double
}

/// The sensor pod's latest packet, forwarded by the ear the pod is connected to (the "sensor box": an iPhone with the
/// pod next to it). 10 a second. The packet bytes are exactly what the pod sent over BLE (docs/sensor-pod-ble.md).
struct PodRelay: Codable {
    let deviceID: String
    let name: String
    /// When the ear received it, on the hub's clock.
    let hubTime: TimeInterval
    let packet: Data
}

/// What Google Gemini heard in the ear's last clip (the HeadsUp Sensor with a Gemini key set), about every 3 s.
/// Labels and text only, never audio. Sent once per answer; a display that doesn't know it drops it.
struct EarScene: Codable {
    struct Sound: Codable {
        /// Two to four words from Gemini, for example "Woman speaking" or "Siren wailing".
        let label: String
        /// One of the sensor's Gemini categories ("engine", "road", "siren_alarm", "speech", …).
        let category: String
        /// "faint", "clear" or "loud".
        let loudness: String
        /// A SoundKind raw value when the sound is one of HeadsUp's sounds, otherwise nil.
        let kind: String?
    }

    let deviceID: String
    let name: String
    /// When the answer arrived, on the hub's clock. The clip ended about one Gemini round trip (~1.3 s) earlier.
    let hubTime: TimeInterval
    /// Length of the clip in seconds.
    let clip: Double
    let sounds: [Sound]
    /// What was said, in the original language ("" without speech), and the language's name ("German").
    let transcript: String
    let language: String
    /// Gemini's driving detector on the sensor: an engine or road noise for most of the last two minutes.
    let driving: Bool
    let summary: String
}

private enum PeerMessage: Codable {
    case reading(EarReading)
    case ping(id: Int, sent: TimeInterval)
    case pong(id: Int, sent: TimeInterval, hubTime: TimeInterval)
    case pod(PodRelay)
    /// Hub → ears: a command for the sensor pod (PodCommand raw value).
    case podCommand(UInt8)
    /// Ear → hub: what Gemini heard (EarScene).
    case scene(EarScene)
}

/// Connects phones in the car without internet (Apple's MultipeerConnectivity: Wi-Fi and Bluetooth, peer to peer).
/// The hub advertises; ears find it, join on their own and rejoin after a drop.
/// Ears also sync their clock to the hub's with ping/pong, so readings from different phones can be lined up.
/// Callbacks arrive on the main queue.
///
/// An ear works with **every display** (`kind: display`) it finds, each over its own session and with its own clock:
/// every hub has its own clock, so each message is stamped with that hub's time when it is sent. (A Mac's EarHub,
/// which advertises the same role for its desk overlay, is joined only while no display is around.)
final class PeerLink: NSObject {
    static let serviceType = "headsup-ears"   // must match NSBonjourServices in Info.plist

    /// Hub: an ear's reading arrived.
    var onReading: ((EarReading) -> Void)?
    /// Hub: an ear forwarded a sensor pod packet.
    var onPod: ((PodRelay) -> Void)?
    /// Hub: an ear sent what Gemini heard.
    var onScene: ((EarScene) -> Void)?
    /// Ear: a hub sent a command for the sensor pod.
    var onPodCommand: ((UInt8) -> Void)?
    /// Connection count changed.
    var onChange: (() -> Void)?

    private(set) var role: DeviceRole?
    private(set) var connectedNames: [String] = []
    /// Ear: local clock + offset = the clock of the first synced hub (callers stamp `hubTime` with it; `send`
    /// re-stamps each message for every hub's own clock).
    private(set) var clockOffset: TimeInterval = 0
    /// Ear: at least one hub's clock is synced.
    private(set) var clockSynced = false

    private let peerID: MCPeerID
    /// Hub: the one session all ears join.
    private var session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var pingTimer: Timer?
    private var pingID = 0

    /// Ear: one session and one clock per hub it works with.
    private final class HubLink {
        let peer: MCPeerID
        let session: MCSession
        let isDisplay: Bool
        var connected = false
        var samples: [TimeInterval] = []
        var offset: TimeInterval = 0
        var synced = false
        init(peer: MCPeerID, session: MCSession, isDisplay: Bool) {
            self.peer = peer
            self.session = session
            self.isDisplay = isDisplay
        }
    }
    private var hubs: [MCPeerID: HubLink] = [:]
    /// Ear: Mac hubs seen while no display was around (joined after a few seconds if still none).
    private var otherHubs: Set<MCPeerID> = []

    /// Ear: the hubs it is sending to (connected and clock synced), for the UI and logs.
    var hubNames: [String] { hubs.values.filter { $0.connected && $0.synced }.map(\.peer.displayName).sorted() }
    /// Ear: the hubs as one line, or nil.
    var hubName: String? { hubNames.isEmpty ? nil : hubNames.joined(separator: ", ") }

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var hubTime: TimeInterval { Self.now + clockOffset }
    var isConnected: Bool { !connectedNames.isEmpty }

    override init() {
        // A short random suffix keeps two phones with the same name apart.
        let suffix = DeviceIdentity.id.prefix(4)
        peerID = MCPeerID(displayName: "\(UIDevice.current.name) \(suffix)")
        super.init()
    }

    func start(role: DeviceRole) {
        stop()
        self.role = role
        switch role {
        case .hub:
            let session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
            session.delegate = self
            self.session = session
            let advertiser = MCNearbyServiceAdvertiser(peer: peerID, discoveryInfo: ["role": "hub", "kind": "display"], serviceType: Self.serviceType)
            advertiser.delegate = self
            advertiser.startAdvertisingPeer()
            self.advertiser = advertiser
        case .ear:
            let browser = MCNearbyServiceBrowser(peer: peerID, serviceType: Self.serviceType)
            browser.delegate = self
            browser.startBrowsingForPeers()
            self.browser = browser
            let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.sendPings() }
            RunLoop.main.add(timer, forMode: .common)
            pingTimer = timer
        }
    }

    func stop() {
        pingTimer?.invalidate()
        pingTimer = nil
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        session?.disconnect()
        for link in hubs.values { link.session.disconnect() }
        hubs = [:]
        otherHubs = []
        advertiser = nil
        browser = nil
        session = nil
        role = nil
        connectedNames = []
        clockOffset = 0
        clockSynced = false
        onChange?()
    }

    /// Ear: send a reading to every hub. Unreliable mode: a lost reading is replaced half a second later anyway.
    func send(_ reading: EarReading) {
        let local = reading.hubTime - clockOffset
        for link in hubs.values where link.connected && link.synced {
            let stamped = EarReading(deviceID: reading.deviceID, name: reading.name, position: reading.position,
                                     hubTime: local + link.offset, detections: reading.detections,
                                     level: reading.level, floor: reading.floor)
            send(.reading(stamped), reliable: false, over: link.session, to: [link.peer])
        }
    }

    /// Ear: forward a sensor pod packet to every hub. Unreliable: the next one comes 100 ms later.
    func send(pod: PodRelay) {
        let local = pod.hubTime - clockOffset
        for link in hubs.values where link.connected && link.synced {
            let stamped = PodRelay(deviceID: pod.deviceID, name: pod.name, hubTime: local + link.offset, packet: pod.packet)
            send(.pod(stamped), reliable: false, over: link.session, to: [link.peer])
        }
    }

    /// Ear: send what Gemini heard to every hub. Reliable: one every few seconds, and each one counts.
    func send(scene: EarScene) {
        let local = scene.hubTime - clockOffset
        for link in hubs.values where link.connected && link.synced {
            let stamped = EarScene(deviceID: scene.deviceID, name: scene.name, hubTime: local + link.offset, clip: scene.clip,
                                   sounds: scene.sounds, transcript: scene.transcript, language: scene.language,
                                   driving: scene.driving, summary: scene.summary)
            send(.scene(stamped), reliable: true, over: link.session, to: [link.peer])
        }
    }

    /// Hub: ask the ears to pass a command on to their sensor pod.
    func sendPodCommand(_ raw: UInt8) {
        guard role == .hub, let session else { return }
        send(.podCommand(raw), reliable: true, over: session, to: session.connectedPeers)
    }

    // MARK: Messages

    private func send(_ message: PeerMessage, reliable: Bool, over session: MCSession, to peers: [MCPeerID]) {
        guard !peers.isEmpty, let data = try? encoder.encode(message) else { return }
        try? session.send(data, toPeers: peers, with: reliable ? .reliable : .unreliable)
    }

    private func sendPings() {
        guard role == .ear else { return }
        for link in hubs.values where link.connected { sendPing(link) }
    }

    private func sendPing(_ link: HubLink) {
        pingID += 1
        send(.ping(id: pingID, sent: Self.now), reliable: true, over: link.session, to: [link.peer])
    }

    private func handle(_ message: PeerMessage, from peer: MCPeerID, session: MCSession) {
        switch message {
        case .reading(let reading):
            if role == .hub { onReading?(reading) }
        case .pod(let relay):
            if role == .hub { onPod?(relay) }
        case .scene(let scene):
            if role == .hub { onScene?(scene) }
        case .podCommand(let raw):
            if role == .ear { onPodCommand?(raw) }
        case .ping(let id, let sent):
            if role == .hub { send(.pong(id: id, sent: sent, hubTime: Self.now), reliable: true, over: session, to: [peer]) }
        case .pong(_, let sent, let hubTime):
            guard role == .ear, let link = hubs[peer], link.session === session else { return }
            // NTP-style: the hub's clock read happened about halfway through the round trip.
            let now = Self.now, roundTrip = now - sent
            guard roundTrip >= 0, roundTrip < 0.5 else { return }
            link.samples.append(hubTime + roundTrip / 2 - now)
            if link.samples.count > 9 { link.samples.removeFirst() }
            link.offset = link.samples.sorted()[link.samples.count / 2]
            let wasSynced = link.synced
            link.synced = true
            updateEarClock()
            if !wasSynced { onChange?() }
        }
    }

    /// Ear: the reference clock is the first synced hub (by name, so it doesn't jump around).
    private func updateEarClock() {
        let synced = hubs.values.filter { $0.connected && $0.synced }.sorted { $0.peer.displayName < $1.peer.displayName }
        clockOffset = synced.first?.offset ?? 0
        clockSynced = !synced.isEmpty
    }

    private func updateConnections() {
        switch role {
        case .ear: connectedNames = hubs.values.filter(\.connected).map(\.peer.displayName).sorted()
        default: connectedNames = session?.connectedPeers.map(\.displayName).sorted() ?? []
        }
        onChange?()
    }

    // MARK: Ear: joining hubs

    private func join(_ hub: MCPeerID, isDisplay: Bool, browser: MCNearbyServiceBrowser) {
        guard hubs[hub] == nil else { return }
        let session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self
        hubs[hub] = HubLink(peer: hub, session: session, isDisplay: isDisplay)
        browser.invitePeer(hub, to: session, withContext: nil, timeout: 10)
    }

    /// A hub went away or the invitation failed: drop it and look again, so it is found when it comes back.
    private func drop(_ hub: MCPeerID) {
        guard let link = hubs.removeValue(forKey: hub) else { return }
        link.session.disconnect()
        updateEarClock()
        updateConnections()
        browser?.stopBrowsingForPeers()
        browser?.startBrowsingForPeers()
    }
}

extension PeerLink: MCSessionDelegate {
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.role == .ear {
                guard let link = self.hubs[peerID], link.session === session else { return }
                switch state {
                case .connected:
                    link.connected = true
                    self.updateConnections()
                    self.sendPing(link)
                case .notConnected:
                    self.drop(peerID)
                default:
                    break
                }
            } else {
                guard session === self.session else { return }
                self.updateConnections()
            }
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard let message = try? decoder.decode(PeerMessage.self, from: data) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard session === self.session || self.hubs[peerID]?.session === session else { return }
            self.handle(message, from: peerID, session: session)
        }
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}

extension PeerLink: MCNearbyServiceAdvertiserDelegate {
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?,
                    invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        // Any ear in range may join. Fine for a car; a shared pairing code would be the next step.
        invitationHandler(true, session)
    }

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {}
}

extension PeerLink: MCNearbyServiceBrowserDelegate {
    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, browser === self.browser, info?["role"] == "hub", self.hubs[peerID] == nil else { return }
            if info?["kind"] == "display" {
                // Every display gets the readings. A Mac hub joined while no display was around steps aside.
                for (peer, link) in self.hubs where !link.isDisplay { link.session.disconnect(); self.hubs[peer] = nil }
                self.otherHubs = []
                self.join(peerID, isDisplay: true, browser: browser)
                self.updateEarClock()
                self.updateConnections()
            } else {
                self.otherHubs.insert(peerID)
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                    guard let self, browser === self.browser, self.otherHubs.contains(peerID), self.hubs[peerID] == nil,
                          !self.hubs.values.contains(where: \.isDisplay) else { return }
                    self.join(peerID, isDisplay: false, browser: browser)
                }
            }
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.otherHubs.remove(peerID)
            if let link = self.hubs[peerID], !link.connected { self.drop(peerID) }
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {}
}

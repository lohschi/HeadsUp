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

private enum PeerMessage: Codable {
    case reading(EarReading)
    case ping(id: Int, sent: TimeInterval)
    case pong(id: Int, sent: TimeInterval, hubTime: TimeInterval)
    case pod(PodRelay)
    /// Hub → ears: a command for the sensor pod (PodCommand raw value).
    case podCommand(UInt8)
}

/// Connects phones in the car without internet (Apple's MultipeerConnectivity: Wi-Fi and Bluetooth, peer to peer).
/// The hub advertises; ears find it, join on their own and rejoin after a drop.
/// Ears also sync their clock to the hub's with ping/pong, so readings from different phones can be lined up.
/// Callbacks arrive on the main queue.
final class PeerLink: NSObject {
    static let serviceType = "headsup-ears"   // must match NSBonjourServices in Info.plist

    /// Hub: an ear's reading arrived.
    var onReading: ((EarReading) -> Void)?
    /// Hub: an ear forwarded a sensor pod packet.
    var onPod: ((PodRelay) -> Void)?
    /// Ear: the hub sent a command for the sensor pod.
    var onPodCommand: ((UInt8) -> Void)?
    /// Connection count changed.
    var onChange: (() -> Void)?

    private(set) var role: DeviceRole?
    private(set) var connectedNames: [String] = []
    /// Ear: local clock + offset = hub clock.
    private(set) var clockOffset: TimeInterval = 0
    private(set) var clockSynced = false

    private let peerID: MCPeerID
    private var session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var pingTimer: Timer?
    private var pingID = 0
    private var offsetSamples: [TimeInterval] = []
    /// Ear: hubs seen while browsing. An iPhone display (`kind: display`) wins over the Mac's EarHub, which advertises
    /// the same role for its desk overlay: an ear joins a Mac only when no iPhone display shows up within a few seconds.
    private var displayHubs: Set<MCPeerID> = []
    private var otherHubs: Set<MCPeerID> = []
    /// Ear: the one hub this ear works with. Every hub has its own clock, so an ear joined to two would mix their clock
    /// replies and stamp its readings wrong for both. Another hub is joined only when this one goes away.
    private var chosenHub: MCPeerID?
    /// Ear: name of the hub it works with, for the UI and logs.
    var hubName: String? { chosenHub?.displayName }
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
        let session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self
        self.session = session
        switch role {
        case .hub:
            let advertiser = MCNearbyServiceAdvertiser(peer: peerID, discoveryInfo: ["role": "hub", "kind": "display"], serviceType: Self.serviceType)
            advertiser.delegate = self
            advertiser.startAdvertisingPeer()
            self.advertiser = advertiser
        case .ear:
            let browser = MCNearbyServiceBrowser(peer: peerID, serviceType: Self.serviceType)
            browser.delegate = self
            browser.startBrowsingForPeers()
            self.browser = browser
            let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.sendPing() }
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
        advertiser = nil
        browser = nil
        session = nil
        role = nil
        connectedNames = []
        offsetSamples = []
        displayHubs = []
        otherHubs = []
        chosenHub = nil
        clockOffset = 0
        clockSynced = false
        onChange?()
    }

    /// Ear: send a reading to the hub. Unreliable mode: a lost reading is replaced half a second later anyway.
    func send(_ reading: EarReading) {
        send(.reading(reading), reliable: false)
    }

    /// Ear: forward a sensor pod packet to the hub. Unreliable: the next one comes 100 ms later.
    func send(pod: PodRelay) {
        send(.pod(pod), reliable: false)
    }

    /// Hub: ask the ears to pass a command on to their sensor pod.
    func sendPodCommand(_ raw: UInt8) {
        guard role == .hub else { return }
        send(.podCommand(raw), reliable: true)
    }

    // MARK: Messages

    private func send(_ message: PeerMessage, reliable: Bool, to peers: [MCPeerID]? = nil) {
        guard let session, !session.connectedPeers.isEmpty, let data = try? encoder.encode(message) else { return }
        try? session.send(data, toPeers: peers ?? session.connectedPeers, with: reliable ? .reliable : .unreliable)
    }

    private func sendPing() {
        guard role == .ear, isConnected else { return }
        pingID += 1
        send(.ping(id: pingID, sent: Self.now), reliable: true)
    }

    private func handle(_ message: PeerMessage, from peer: MCPeerID) {
        switch message {
        case .reading(let reading):
            if role == .hub { onReading?(reading) }
        case .pod(let relay):
            if role == .hub { onPod?(relay) }
        case .podCommand(let raw):
            if role == .ear { onPodCommand?(raw) }
        case .ping(let id, let sent):
            if role == .hub { send(.pong(id: id, sent: sent, hubTime: Self.now), reliable: true, to: [peer]) }
        case .pong(_, let sent, let hubTime):
            guard role == .ear else { return }
            // Only the chosen hub's clock counts.
            if let chosenHub, peer != chosenHub { return }
            // NTP-style: the hub's clock read happened about halfway through the round trip.
            let now = Self.now, roundTrip = now - sent
            guard roundTrip >= 0, roundTrip < 0.5 else { return }
            offsetSamples.append(hubTime + roundTrip / 2 - now)
            if offsetSamples.count > 9 { offsetSamples.removeFirst() }
            clockOffset = offsetSamples.sorted()[offsetSamples.count / 2]
            clockSynced = true
        }
    }

    private func updateConnections() {
        connectedNames = session?.connectedPeers.map(\.displayName).sorted() ?? []
        onChange?()
    }
}

extension PeerLink: MCSessionDelegate {
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async { [weak self] in
            guard let self, session === self.session else { return }
            self.updateConnections()
            if state == .connected, self.role == .ear { self.sendPing() }
            if state == .notConnected, self.role == .ear, peerID == self.chosenHub { self.forgetHub() }
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard let message = try? decoder.decode(PeerMessage.self, from: data) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, session === self.session else { return }
            self.handle(message, from: peerID)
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
            guard let self, let session = self.session, browser === self.browser, info?["role"] == "hub",
                  !session.connectedPeers.contains(peerID) else { return }
            if info?["kind"] == "display" {
                self.displayHubs.insert(peerID)
                // Keep the display already chosen; a display replaces a Mac hub joined while none was around.
                if let chosen = self.chosenHub, self.displayHubs.contains(chosen) { return }
                if let chosen = self.chosenHub { session.cancelConnectPeer(chosen) }
                self.choose(peerID, browser: browser, session: session)
            } else {
                self.otherHubs.insert(peerID)
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                    guard let self, let session = self.session, browser === self.browser, self.chosenHub == nil,
                          self.otherHubs.contains(peerID), !session.connectedPeers.contains(peerID) else { return }
                    self.choose(peerID, browser: browser, session: session)
                }
            }
        }
    }

    private func choose(_ hub: MCPeerID, browser: MCNearbyServiceBrowser, session: MCSession) {
        chosenHub = hub
        offsetSamples = []
        clockSynced = false
        browser.invitePeer(hub, to: session, withContext: nil, timeout: 10)
    }

    /// The chosen hub went away (or the invitation failed): look again, so the next hub nearby is found.
    private func forgetHub() {
        chosenHub = nil
        offsetSamples = []
        clockSynced = false
        displayHubs = []
        otherHubs = []
        browser?.stopBrowsingForPeers()
        browser?.startBrowsingForPeers()
        onChange?()
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.displayHubs.remove(peerID)
            self.otherHubs.remove(peerID)
            if peerID == self.chosenHub, self.session?.connectedPeers.contains(peerID) != true { self.forgetHub() }
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {}
}

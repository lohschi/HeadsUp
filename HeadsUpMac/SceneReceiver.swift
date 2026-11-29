import Combine
import Foundation
import MultipeerConnectivity
import SwiftUI

// MARK: Wire format
// Mirrors CarPilot/Engine/SceneRelay.swift, keep in sync: same type names, field names and string values, or the Mac
// can no longer read the iPhone. Swift's synthesized Codable is what both sides use. Documented in docs/scene-relay.md.

struct SceneSnapshot: Codable, Equatable {
    static let currentVersion = 1

    var v: Int = SceneSnapshot.currentVersion
    var type: String
    var seq: Int
    var t: TimeInterval
    var mode: String
    var source: String
    var events: [SceneEventWire]
    var alert: SceneAlertWire?
    var arrow: SceneArrowWire?
    var podLevels: PodLevelsWire?
}

struct SceneEventWire: Codable, Equatable {
    var id: Int
    var kind: String
    var bearing: Double?
    var distance: Double?
    var loudness: Double
    var prominence: Double
    var directionSolid: Bool
    var isInCabin: Bool
    var trend: String
    var age: Double
    var life: Double
    var confidence: Double
    var live: Bool
}

struct SceneAlertWire: Codable, Equatable {
    var id: Int
    var kind: String
    var title: String
    var whereLine: String
    var detailLine: String
    var hint: String
    var urgency: String
    var bearing: Double?
}

struct SceneArrowWire: Codable, Equatable {
    var bearing: Double?
    var strength: Double
    var devices: Int
    var isSolid: Bool
}

struct PodLevelsWire: Codable, Equatable {
    var left: Double
    var right: Double
    var rear: Double
    var bearing: Double?
    var strength: Double
    var time: TimeInterval
}

/// The iPhone app's sound kinds (CarPilot/Model/SoundKind.swift and CarPilot/Map/Palette.swift), for drawing.
/// Keep in sync with the iPhone: raw values, labels, symbols and colours.
enum SceneKind: String, CaseIterable {
    case siren, train, screech, horn, reversing, bike, shout, people
    case help
    case turnSignal, chime, engineKnock
    /// Only from the HeadsUp Sensor's "Fake fire alarm" demo button; not one of the iPhone app's kinds.
    case fireAlarm

    var label: String {
        switch self {
        case .siren: return "Siren"
        case .train: return "Train horn"
        case .screech: return "Screeching tyres"
        case .horn: return "Car horn"
        case .reversing: return "Reversing vehicle"
        case .bike: return "Bicycle bell"
        case .shout: return "Shout"
        case .people: return "People"
        case .help: return "Call for help"
        case .turnSignal: return "Turn signal on"
        case .chime: return "Warning chime"
        case .engineKnock: return "Engine knocking"
        case .fireAlarm: return "Fire alarm"
        }
    }

    var symbol: String {
        switch self {
        case .siren: return "light.beacon.max.fill"
        case .train: return "train.side.front.car"
        case .screech: return "car.rear.and.tire.marks"
        case .horn: return "horn.blast.fill"
        case .reversing: return "truck.box.fill"
        case .bike: return "bicycle"
        case .shout: return "megaphone.fill"
        case .people: return "person.2.fill"
        case .help: return "sos"
        case .turnSignal: return "arrowshape.left.arrowshape.right.fill"
        case .chime: return "bell.and.waves.left.and.right.fill"
        case .engineKnock: return "engine.combustion.fill"
        case .fireAlarm: return "flame.fill"
        }
    }

    var isCritical: Bool { self == .siren || self == .train || self == .screech || self == .help || self == .fireAlarm }
    var isInCabin: Bool { self == .turnSignal || self == .chime || self == .engineKnock }

    /// Palette.color(for: kind), dark variants: red for the most serious, orange, yellow, violet for the car itself.
    var color: Color {
        if isInCabin { return Color(hex: 0xBF5AF2) }
        switch self {
        case .siren, .screech, .train, .help, .fireAlarm: return Color(hex: 0xFF3B30)
        case .horn, .shout: return Color(hex: 0xFF8A00)
        default: return Color(hex: 0xFFD60A)
        }
    }

    static let sirenBlue = Color(hex: 0x2F7BFF)

    /// Dark text on orange and yellow, white on red, blue and violet.
    var ink: Color {
        switch self {
        case .horn, .shout, .reversing, .bike, .people: return Color(hex: 0x111111)
        default: return .white
        }
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

enum Compass {
    static let sectors = ["ahead", "ahead right", "right", "behind right", "behind", "behind left", "left", "ahead left"]
    static func sector(_ deg: Double) -> String { sectors[Int((deg / 45).rounded()) % 8] }
}

// MARK: Receiver

/// Finds the iPhone at the setup (the SceneRelay source) and receives what it shows. Also turns snapshots into
/// smoothly moving tracks with a short trail, for the surround view.
///
/// Same transport as the iPhone's mirror mode: MultipeerConnectivity, service `headsup-ears`, only peers that
/// advertise `role: scene-source` (the Mac's own EarHub advertises `role: hub` on the same service and is ignored).
/// `--fake-scene` replaces the iPhone with synthetic snapshots that go through the same JSON decoding.
final class SceneReceiver: NSObject, ObservableObject {
    enum Status: Equatable {
        case searching
        case connecting(String)
        case connected(String)
        case fake
    }

    struct TrailPoint {
        let time: Double
        let bearing: Double
        let loudness: Double
    }

    /// One sound as drawn: smoothed bearing and loudness, plus where it was over the last seconds.
    struct Track: Identifiable {
        let id: Int
        let kind: SceneKind?
        let rawKind: String
        var bearing: Double?
        var loudness: Double
        var trend: String
        var directionSolid: Bool
        var live: Bool
        var firstSeen: Double
        var lastSeen: Double
        var trail: [TrailPoint] = []
        var label: String { kind?.label ?? rawKind }
    }

    static let timeout = 3.0
    static let trailSeconds = 10.0

    @Published private(set) var status: Status = .searching
    /// Arrival time of the last snapshot, on `ProcessInfo.systemUptime`.
    @Published private(set) var lastPacket: TimeInterval?
    /// The last words the sensor's Gemini heard (direct from the sensor), for a small caption on the screen.
    @Published private(set) var words: (text: String, language: String, time: TimeInterval)?
    /// When a scene last came straight from a sensor (SensorListener). While that's fresh, scenes relayed by a
    /// display are ignored: the sensor itself is the better source, and no display needs to run.
    private var lastDirect: TimeInterval = -.infinity
    var receivingDirect: Bool { Self.now - lastDirect < 2 }
    private(set) var latest: SceneSnapshot?
    private(set) var tracks: [Int: Track] = [:]
    private(set) var packets = 0
    private var delays: [Double] = []

    let isFake: Bool
    private let peerID = MCPeerID(displayName: "\(Host.current().localizedName ?? "Mac") surround")
    private var session: MCSession?
    private var browser: MCNearbyServiceBrowser?
    private var sources: [MCPeerID: Bool] = [:] {
        didSet {
            let names = Array(Set(sources.keys.map { Self.shortName($0.displayName) })).sorted()
            if names != availableSources { availableSources = names }
        }
    }
    /// Displays (scene sources) nearby, by short name, for the menu.
    @Published private(set) var availableSources: [String] = []
    /// The display to show, by short name ("iPhone 17", "HeadsUp iPhone"). Nil: automatic (a real iPhone before a
    /// simulator, then by name). With a choice, only that display is joined; if it isn't there, the Mac waits for it.
    /// Remembered; `--source <name>` sets it for one launch.
    @Published var preferredSource: String? {
        didSet {
            guard preferredSource != oldValue else { return }
            if !isFake { UserDefaults.standard.set(preferredSource, forKey: "scene.preferredSource") }
            switchSource()
        }
    }
    private var invitedAt: [MCPeerID: Date] = [:]
    /// When the last invitation went out; cleared when it connects or fails.
    private var pendingInvite: Date?
    private var lastSeq: Int?
    private var timer: Timer?
    private var lastFrame: Double?
    private var fakeScene = FakeScene()
    private let decoder = JSONDecoder()
    private(set) var running = false

    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(fake: Bool) {
        isFake = fake
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--source"), i + 1 < args.count {
            preferredSource = args[i + 1]
        } else {
            preferredSource = UserDefaults.standard.string(forKey: "scene.preferredSource")
        }
        super.init()
    }

    func start() {
        guard !running else { return }
        running = true
        if isFake {
            status = .fake
            let start = Self.now
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                guard let self else { return }
                // Encode and decode like a real packet, so the fake scene also checks the wire format.
                let snapshot = self.fakeScene.snapshot(at: Self.now - start)
                if let data = try? JSONEncoder().encode(snapshot) { self.handle(data, from: nil) }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            return
        }
        let session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self
        self.session = session
        let browser = MCNearbyServiceBrowser(peer: peerID, serviceType: EarHub.serviceType)
        browser.delegate = self
        browser.startBrowsingForPeers()
        self.browser = browser
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.inviteBestSource() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        AppModel.log("surround: looking for an iPhone (scene-source)")
    }

    // MARK: Frames

    /// Called by the view every frame: ages the scene, glides the tracks towards the latest snapshot, records trails.
    func advance() {
        let now = Self.now
        let dt = min(0.2, now - (lastFrame ?? now))
        lastFrame = now
        if let last = lastPacket, now - last > Self.timeout, latest != nil {
            latest = nil
            tracks = [:]
            DispatchQueue.main.async { self.objectWillChange.send() }  // the alert banner and status read `latest`
            AppModel.log("surround: nothing from the iPhone for \(Int(Self.timeout)) s, cleared")
        }
        guard let snapshot = latest else { return }
        let k = 1 - exp(-dt * 10)
        let present = Set(snapshot.events.filter { $0.prominence >= 0 && $0.age >= 0 }.map(\.id))
        for e in snapshot.events where present.contains(e.id) {
            var tr = tracks[e.id] ?? Track(id: e.id, kind: SceneKind(rawValue: e.kind), rawKind: e.kind, bearing: e.bearing,
                                           loudness: e.loudness, trend: e.trend, directionSolid: e.directionSolid, live: e.live,
                                           firstSeen: now, lastSeen: now)
            if let target = e.bearing, !e.isInCabin {
                if let b = tr.bearing {
                    let delta = (target - b + 540).truncatingRemainder(dividingBy: 360) - 180
                    tr.bearing = (b + delta * k + 360).truncatingRemainder(dividingBy: 360)
                } else {
                    tr.bearing = target
                }
            } else {
                tr.bearing = nil
            }
            tr.loudness += (e.loudness - tr.loudness) * k
            tr.trend = e.trend
            tr.directionSolid = e.directionSolid
            tr.lastSeen = now
            if let b = tr.bearing, now - (tr.trail.last?.time ?? 0) >= 0.25 {
                tr.trail.append(TrailPoint(time: now, bearing: b, loudness: tr.loudness))
            }
            tracks[e.id] = tr
        }
        // Gone sounds stay a while so their trail can fade out.
        for (id, var tr) in tracks {
            tr.trail.removeAll { now - $0.time > Self.trailSeconds }
            if !present.contains(id) && (tr.trail.isEmpty || now - tr.lastSeen > Self.trailSeconds) {
                tracks[id] = nil
            } else {
                tracks[id] = tr
            }
        }
    }

    // MARK: Packets

    /// A scene built straight from a sensor's data (SensorListener), on the main queue.
    func ingestDirect(_ snapshot: SceneSnapshot, source: String) {
        guard !isFake else { return }
        if !receivingDirect { AppModel.log("surround: receiving straight from the sensor \(source)") }
        lastDirect = Self.now
        latest = snapshot
        lastPacket = Self.now
        let name = "\(source) (direct)"
        if status != .connected(name) { status = .connected(name) }
    }

    /// The sensor's Gemini heard words (direct from the sensor).
    func setWords(_ text: String, language: String) {
        guard SceneDisplay.shared.captions else { return }
        words = (text, language, Self.now)
    }

    /// Captions switched off in the menu bar: drop the last words at once.
    func clearWords() { words = nil }

    private func handle(_ data: Data, from peer: MCPeerID?) {
        guard let snapshot = try? decoder.decode(SceneSnapshot.self, from: data), snapshot.v <= SceneSnapshot.currentVersion else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Straight from the sensor wins over a display's relay of the same sounds.
            if self.receivingDirect && peer != nil { return }
            if snapshot.type != "hello", let last = self.lastSeq, snapshot.seq <= last { return }
            self.lastSeq = snapshot.seq
            if self.latest == nil { AppModel.log("surround: receiving from \(snapshot.source) (\(snapshot.mode))") }
            self.latest = snapshot
            self.packets += 1
            // --log: delay from the sender's clock. Exact for simulators on this Mac (same clock); for a real iPhone
            // it also contains the difference between the two clocks.
            self.delays.append(Date().timeIntervalSince1970 - snapshot.t)
            if self.delays.count >= 50 {
                let sorted = self.delays.sorted()
                AppModel.log(String(format: "surround: %d packets, delay median %.0f ms, max %.0f ms", self.packets,
                                    sorted[sorted.count / 2] * 1000, sorted.last! * 1000))
                self.delays = []
            }
            self.lastPacket = Self.now
            if let peer, self.status != .connected(Self.shortName(peer.displayName)) {
                self.status = .connected(Self.shortName(peer.displayName))
            }
        }
    }

    /// The display choice changed: leave the current one and join the chosen one.
    private func switchSource() {
        guard running, !isFake else { return }
        // Already on the chosen display (or automatic and connected): nothing to do.
        if let current = session?.connectedPeers.first,
           preferredSource == nil || Self.shortName(current.displayName) == preferredSource { return }
        session?.disconnect()
        let fresh = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        fresh.delegate = self
        session = fresh
        invitedAt = [:]
        lastSeq = nil
        latest = nil
        tracks = [:]
        status = .searching
        AppModel.log("surround: display choice: \(preferredSource ?? "automatic")")
        inviteBestSource()
    }

    private func inviteBestSource() {
        guard var session, let browser else { return }
        // Showing a simulator while a real iPhone is in sight (someone else's simulator on the same Wi-Fi): switch.
        let connected = session.connectedPeers
        if !connected.isEmpty, connected.allSatisfy({ sources[$0] == true }), let device = sources.first(where: { !$0.value })?.key {
            AppModel.log("surround: a real iPhone is in sight, leaving simulator \(connected[0].displayName)")
            session.disconnect()
            session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
            session.delegate = self
            self.session = session
            invitedAt[device] = nil
            pendingInvite = nil
            lastSeq = nil
            status = .searching
        }
        let now = Date()
        var candidates = sources.filter { now.timeIntervalSince(invitedAt[$0.key] ?? .distantPast) > 8 }
        if let preferredSource {
            candidates = candidates.filter { Self.shortName($0.key.displayName) == preferredSource }
            if candidates.isEmpty, status == .searching || sources.isEmpty { return }
        }
        // A real iPhone before a simulator.
        guard let best = candidates.min(by: { ($0.value ? 1 : 0, $0.key.displayName) < ($1.value ? 1 : 0, $1.key.displayName) })?.key
        else { return }
        invitedAt[best] = now
        pendingInvite = now
        status = .connecting(Self.shortName(best.displayName))
        browser.invitePeer(best, to: session, withContext: nil, timeout: 8)
    }

    /// "iPhone 12 3F2A" → "iPhone 12" (the iPhone adds 4 hex digits to keep phones with the same name apart).
    static func shortName(_ displayName: String) -> String {
        let parts = displayName.split(separator: " ")
        guard parts.count > 1, let last = parts.last, last.count == 4, last.allSatisfy(\.isHexDigit) else { return displayName }
        return parts.dropLast().joined(separator: " ")
    }
}

extension SceneReceiver: MCSessionDelegate {
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        let names = [MCSessionState.notConnected: "disconnected", .connecting: "connecting", .connected: "connected"]
        AppModel.log("surround: \(peerID.displayName) \(names[state] ?? "?")")
        DispatchQueue.main.async { [weak self] in
            guard let self, session === self.session else { return }
            if state != .connecting { self.pendingInvite = nil }
            switch state {
            case .connected: self.status = .connected(Self.shortName(peerID.displayName))
            case .connecting: self.status = .connecting(Self.shortName(peerID.displayName))
            case .notConnected:
                if session.connectedPeers.isEmpty { self.status = .searching; self.lastSeq = nil }
                self.invitedAt[peerID] = nil
                self.inviteBestSource()
            @unknown default: break
            }
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        handle(data, from: peerID)
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}

extension SceneReceiver: MCNearbyServiceBrowserDelegate {
    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, browser === self.browser, info?["role"] == "scene-source" else { return }
            AppModel.log("surround: found iPhone \(peerID.displayName)\(info?["sim"] == "1" ? " (simulator)" : "")")
            self.sources[peerID] = info?["sim"] == "1"
            // Peers are reported one by one: wait a moment so a real iPhone found right after a simulator still wins.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.inviteBestSource() }
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        DispatchQueue.main.async { [weak self] in
            self?.sources[peerID] = nil
            self?.invitedAt[peerID] = nil
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        AppModel.log("surround: can't browse: \(error.localizedDescription)")
    }
}

// MARK: Fake scene

/// `--fake-scene`: a 40 s loop without an iPhone. A siren circles the setup, a car horn honks from the left every
/// 9 s, people talk behind, the turn signal is left on for a while, and for the last 10 s only the pod hears a noise
/// from the right that the classifier can't name. Sensor pod levels are synthetic throughout.
struct FakeScene {
    private var seq = 0

    mutating func snapshot(at time: Double) -> SceneSnapshot {
        seq += 1
        let t = time.truncatingRemainder(dividingBy: 40)
        let loop = Int(time / 40)
        var events: [SceneEventWire] = []
        func add(_ id: Int, _ kind: SceneKind, bearing: Double?, loudness: Double, trend: String = "steady", age: Double, life: Double) {
            events.append(SceneEventWire(id: id, kind: kind.rawValue, bearing: kind.isInCabin ? nil : bearing, distance: nil,
                                         loudness: loudness, prominence: loudness * 30, directionSolid: true, isInCabin: kind.isInCabin,
                                         trend: trend, age: age, life: life, confidence: 0.9, live: true))
        }
        if t < 30 {
            let loud = 0.55 + 0.35 * sin(t * 0.45)
            add(1000 * loop + 1, .siren, bearing: (200 + t * 15).truncatingRemainder(dividingBy: 360), loudness: loud,
                trend: cos(t * 0.45) > 0.2 ? "approaching" : cos(t * 0.45) < -0.2 ? "movingAway" : "steady", age: t, life: t + 2.5)
            add(1000 * loop + 2, .people, bearing: 180 + 12 * sin(t * 0.3), loudness: 0.22 + 0.05 * sin(t), age: t, life: t + 2.5)
        }
        let hornPhase = time.truncatingRemainder(dividingBy: 9)
        if hornPhase > 4, hornPhase < 6.2, t < 30 {
            add(1000 * loop + 100 + Int(time / 9), .horn, bearing: 268 + 4 * sin(time * 3), loudness: 0.72, age: hornPhase - 4, life: 2.5)
        }
        if t > 18, t < 26 { add(1000 * loop + 3, .turnSignal, bearing: nil, loudness: 0.3, age: t - 18, life: 8) }

        // What each sensor hears: louder on the side facing the sound, plus a little noise.
        var sources: [(bearing: Double, db: Double)] = events.compactMap { e in e.bearing.map { ($0, e.loudness * 30) } }
        if t >= 30 { sources.append((90 + 10 * sin(time), 14 + 3 * sin(time * 2))) }  // unnamed noise from the right
        func level(facing: Double) -> Double {
            let energy = sources.reduce(0.0) { sum, s in
                let gain = 0.55 + 0.45 * cos((s.bearing - facing) * .pi / 180)
                return sum + pow(10, (s.db * gain) / 10)
            }
            return max(0, 10 * log10(max(energy, 1)) + 1.5 * sin(time * 7 + facing))
        }
        let l = level(facing: 270), r = level(facing: 90), b = level(facing: 180)
        let vx = pow(10, r / 20) - pow(10, l / 20), vy = -pow(10, b / 20) + 0.5 * (pow(10, l / 20) + pow(10, r / 20))
        let total = pow(10, l / 20) + pow(10, r / 20) + pow(10, b / 20)
        let strength = min(1, (vx * vx + vy * vy).squareRoot() / max(total, 1) * 1.6)
        let podBearing = strength > 0.12 ? (atan2(vx, vy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) : nil
        let pod = PodLevelsWire(left: l, right: r, rear: b, bearing: podBearing, strength: strength, time: time)

        let top = events.filter { $0.bearing != nil || $0.isInCabin }
            .max { a, b in
                let ka = (SceneKind(rawValue: a.kind)?.isCritical == true ? 1 : 0, a.loudness)
                let kb = (SceneKind(rawValue: b.kind)?.isCritical == true ? 1 : 0, b.loudness)
                return ka < kb
            }
        let alert = top.map { e -> SceneAlertWire in
            let kind = SceneKind(rawValue: e.kind)!
            let whereLine = kind.isInCabin ? "Inside the car" : e.bearing.map { b in
                let clock = Int((b / 30).rounded()) % 12
                let sector = Compass.sector(b)
                return "\(sector.prefix(1).uppercased() + sector.dropFirst()) · \(clock == 0 ? 12 : clock) o'clock"
            } ?? "Direction unknown"
            let hints: [SceneKind: String] = [.siren: "Make way: pull over to the right", .horn: "Someone is honking. Check your mirrors",
                                              .people: "People nearby. Watch for pedestrians", .turnSignal: "Indicator still on? Switch it off"]
            return SceneAlertWire(id: e.id, kind: e.kind, title: kind.label, whereLine: whereLine,
                                  detailLine: e.loudness > 0.66 ? "Very loud" : e.loudness > 0.33 ? "Loud" : "Faint",
                                  hint: hints[kind] ?? "", urgency: kind.isCritical ? "critical" : "warning", bearing: e.bearing)
        }
        return SceneSnapshot(type: "scene", seq: seq, t: Date().timeIntervalSince1970, mode: "demo", source: "Fake scene",
                             events: events, alert: alert, arrow: nil, podLevels: pod)
    }
}

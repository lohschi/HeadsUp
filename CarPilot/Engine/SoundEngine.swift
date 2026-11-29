import AVFoundation
import Combine
import UIKit

/// Holds every sound around the car and decides which one the driver should see. Shared by the iPhone screen and CarPlay.
/// Everything here runs on the main queue.
final class SoundEngine: ObservableObject {
    static let shared = SoundEngine()

    enum Mode: String, CaseIterable, Identifiable {
        case live, demo, replay
        /// Shows what another iPhone running HeadsUp shows (its scene, sent by SceneRelay). No microphone here.
        case mirror
        var id: String { rawValue }
        var title: String {
            switch self {
            case .live: return "Live microphone"
            case .demo: return "Demo drive"
            case .replay: return "Recorded drive"
            case .mirror: return "Mirror of another iPhone"
            }
        }
    }

    /// Mirror mode: whether another iPhone's scene is arriving.
    enum MirrorState: Equatable {
        case waiting
        case showing(source: String, mode: String)
    }

    enum ListenerState: Equatable {
        case off
        case needsPermission
        case denied
        case listening(stereo: Bool)
        case failed(String)
        /// Display only: the microphone is off, the ears (the sensor box) listen. See `EarsCoordinator.displayOnly`.
        case remote
    }

    @Published var mode: Mode {
        didSet {
            guard mode != oldValue else { return }
            UserDefaults.standard.set(mode.rawValue, forKey: "mode")
            applyMode()
        }
    }

    /// Use the iPhone's stereo microphones to guess left or right.
    @Published var estimateDirection: Bool {
        didSet {
            guard estimateDirection != oldValue else { return }
            UserDefaults.standard.set(estimateDirection, forKey: "estimateDirection")
            if mode == .live { startListening() }
        }
    }

    @Published private(set) var listenerState: ListenerState = .off
    @Published private(set) var alert: SoundAlert?
    /// What Gemini heard on the sensor box lately (GeminiNearby.swift), nil after `GeminiNearby.showFor` without news.
    @Published private(set) var nearby: GeminiNearby?
    /// The alert panel's line under "All clear": the last words said within 10 s, else the last other sounds Gemini
    /// named within 10 s. Kept apart from `nearby`, so words stay readable when the next answer has none.
    @Published private(set) var nearbyLine: String?
    private var lastWords: (text: String, time: Date)?
    private var lastOthers: (text: String, time: Date)?
    private var nearbyCount = 0
    /// Recorded drive: seconds into the recording (updated twice a second), and whether it is skipping a quiet stretch.
    @Published private(set) var replayClock: Double = 0
    @Published private(set) var replayFastForward = false
    /// Recorded drive: play the real recording (left = driver-side phone, right = front-right phone).
    @Published var replaySound: Bool {
        didSet { UserDefaults.standard.set(replaySound, forKey: "replaySound") }
    }
    /// Send what this iPhone shows to Macs and mirror iPhones nearby (SceneRelay source). Not in Mirror mode.
    @Published var shareScene: Bool {
        didSet {
            guard shareScene != oldValue else { return }
            UserDefaults.standard.set(shareScene, forKey: "scene.share")
            updateRelayRole()
        }
    }
    @Published private(set) var mirrorState: MirrorState = .waiting

    /// All current sounds. Read by the map views every frame.
    private(set) var events: [SoundEvent] = []
    /// Seconds since start, for animations.
    private(set) var time: Double = 0

    let location = LocationTracker()
    /// Several phones working together as the car's ears.
    let ears = EarsCoordinator()
    private let listener = LiveListener()
    private var sim = DemoSimulator()
    private var timer: Timer?
    private var lastTick = CACurrentMediaTime()
    private var alertClock = 0.0
    private var nextID = 1
    private var lastTopID: Int?
    /// [watch branch] Cabin sounds only count after a long run (turn signal > 20 s). See CabinSoundGate.swift.
    private var cabinGate = CabinSoundGate()
    private var started = false
    private var replay = DriveReplay.load().map(ReplayPlayer.init)
    /// Replay event index → SoundEvent id, so each recorded sound keeps one bubble.
    private var replayIDs: [Int: Int] = [:]
    /// Index of the next Gemini answer of the recorded drive to show.
    private var replayGeminiNext = 0
    private var replayRestartedAt: CFTimeInterval = -10
    private var replayHoldUntil: CFTimeInterval = 0
    static let replayLeadIn = 2.2
    private var replayLocationClock = 0.0
    private var replayAudio: AVAudioPlayer?
    /// Shares this iPhone's scene, or receives another one's in Mirror mode.
    let relay = SceneRelay()
    /// Mirror mode: where each sound should be (from the last snapshot); positions glide there every frame.
    private var mirrorTargets: [Int: SIMD2<Double>] = [:]
    /// Mirror mode: the event the source shows in its alert (nil: the source shows "All clear").
    private var mirrorTopID: Int?
    private var mirrorLastPacket: Double?
    private var wasMirror = false
    /// Mirror mode shows "Waiting for iPhone…" after this long without a snapshot.
    static let mirrorTimeout = 3.0

    private init() {
        #if targetEnvironment(simulator)
        let fallback = Mode.demo   // the simulator has no useful microphone in a car
        #else
        let fallback = Mode.live
        #endif
        mode = UserDefaults.standard.string(forKey: "mode").flatMap(Mode.init(rawValue:)) ?? fallback
        estimateDirection = UserDefaults.standard.object(forKey: "estimateDirection") as? Bool ?? true
        // The recorded drive plays its sound; there is no switch for it in the app any more, so a stored "off" from
        // the old developer tools doesn't count. `-replaySound NO` mutes it for one launch.
        let muteArg = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["replaySound"]
        replaySound = muteArg.map { v in (v as? Bool) ?? ["yes", "true", "1"].contains("\(v)".lowercased()) } ?? true
        // A real iPhone shares its scene unless switched off; a simulator only when asked (-source), so a developer's
        // simulator doesn't compete with the real iPhone at a demo.
        shareScene = UserDefaults.standard.object(forKey: "scene.share") as? Bool ?? !SceneRelay.isSimulator

        // Launch arguments for the demo Macs (Tools/demo/mac2.sh). They apply to this launch only.
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-mirror") { mode = .mirror } else if args.contains("-demo") { mode = .demo }
        if args.contains("-source") { shareScene = true }
        // -display: the demo's display on Mac 2. Live, shares its scene, and only shows what the sensor box hears.
        if args.contains("-display") { mode = .live; shareScene = true }
        // -cut arrive|depart: a short version of the recorded drive for a demo video (DriveReplay.cuts).
        if let name = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["cut"] as? String,
           let parts = replay?.replay.cuts?[name] {
            replay?.segments = parts
        }

        relay.makeSnapshot = { [weak self] type, seq in
            self?.sceneSnapshot(type: type, seq: seq)
                ?? SceneSnapshot(type: type, seq: seq, t: Date().timeIntervalSince1970, mode: "live", source: "", events: [])
        }
        relay.onSnapshot = { [weak self] in self?.applyMirror($0) }

        listener.onReading = { [weak self] in self?.handleReading($0) }
        ears.onFused = { [weak self] in self?.ingestFused($0) }
        ears.onScene = { [weak self] scene, bearing, solid in self?.ingestGemini(scene, bearing: bearing, solid: solid) }
        ears.onRoleChange = { [weak self] in self?.applyMode() }
        listener.onRestart = { [weak self] result in
            switch result {
            case .success(let stereo): self?.listenerState = .listening(stereo: stereo)
            case .failure(let error): self?.listenerState = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Lifecycle

    /// Starts the clock, location and (in Live mode) the microphone. Safe to call more than once.
    func start() {
        guard !started else { return }
        started = true
        location.start()
        ears.start()
        if mode == .demo { sim.playScene(events: &events, nextID: makeID) }
        lastTick = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        applyMode()
    }

    private func applyMode() {
        guard started else { return }
        UIApplication.shared.isIdleTimerDisabled = true
        updateRelayRole()
        // An ear only listens and sends; it shows no sounds itself, in either mode.
        if ears.role == .ear {
            events.removeAll()
            startListening()
            updateAlert()
            return
        }
        if mode != .replay && location.isSimulating { location.simulate(nil) }
        if mode != .replay { replayAudio?.stop(); replayAudio = nil }
        // Mirrored sounds belong to the other iPhone: never keep them in another mode.
        if wasMirror && mode != .mirror { events.removeAll() }
        wasMirror = mode == .mirror
        switch mode {
        case .live:
            events.removeAll { !$0.isLive }
            startListening()
        case .demo:
            stopListening()
            sim.playScene(events: &events, nextID: makeID)
        case .replay:
            stopListening()
            restartReplay()
        case .mirror:
            stopListening()
            clearMirror()
        }
        updateAlert()
    }

    /// Source while sharing, mirror in Mirror mode, otherwise off. An ear never shares: the hub does.
    private func updateRelayRole() {
        guard started else { return }
        let role: SceneRelay.Role = ears.role == .ear ? .off : mode == .mirror ? .mirror : shareScene ? .source : .off
        relay.setRole(role)
    }

    func startListening() {
        if ears.role == .hub && ears.displayOnly {
            listener.stop()
            listenerState = .remote
            return
        }
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            do {
                // Ears don't need stereo: direction comes from comparing phones.
                let stereo = try listener.start(stereo: ears.role == .hub && estimateDirection)
                listenerState = .listening(stereo: stereo)
            } catch {
                listenerState = .failed(error.localizedDescription)
            }
        case .denied:
            listenerState = .denied
        case .undetermined:
            listenerState = .needsPermission
            AVAudioApplication.requestRecordPermission { granted in
                DispatchQueue.main.async {
                    guard self.mode == .live || self.ears.role == .ear else { return }
                    if granted { self.startListening() } else { self.listenerState = .denied }
                }
            }
        @unknown default:
            listenerState = .denied
        }
    }

    func stopListening() {
        listener.stop()
        listenerState = .off
        events.removeAll { $0.isLive }
    }

    // MARK: Demo controls

    /// Adds one simulated sound. Works in both modes, so CarPlay can be tried without a real siren.
    func trigger(_ kind: SoundKind) {
        start()
        guard mode != .mirror else { return }  // the mirror shows the other iPhone's sounds only
        if kind == .siren || kind == .train { events.removeAll { !$0.isLive && $0.kind.urgency == .critical } }
        var ev = sim.make(kind, id: makeID())
        ev.age = 0.05
        events.append(ev)
        trimEvents()
        updateAlert()
    }

    func replayScene() {
        start()
        guard mode != .mirror else { return }
        sim.playScene(events: &events, nextID: makeID)
        updateAlert()
    }

    private func makeID() -> Int {
        defer { nextID += 1 }
        return nextID
    }

    // MARK: Clock

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(0.1, now - lastTick)
        lastTick = now
        time += dt
        if let n = nearby, !n.isFresh { nearby = nil }
        if nearbyLine != nil { updateNearbyLine() }

        if mode == .mirror && ears.role == .hub {
            tickMirror(dt: dt)
            return
        }
        sim.update(dt: dt, events: &events, spawning: mode == .demo && ears.role == .hub, nextID: makeID)
        if mode == .replay && ears.role == .hub { updateReplay(dt: dt) }
        for i in events.indices where events[i].isLive { events[i].age += dt }
        events.removeAll { $0.age >= $0.life }
        trimEvents()

        alertClock += dt
        if alertClock >= 0.2 {
            alertClock = 0
            updateAlert()
        }
    }

    // MARK: Recorded drive

    /// Starts the recorded drive from the beginning. Also when HeadsUp opens on CarPlay, so a screen recording of
    /// the CarPlay screen starts at the same point as one of the phone (Tools/demo/record-drive.sh waits for the line).
    func restartReplay() {
        // Not twice in a row: CarPlay reconnecting right after the app starts would otherwise restart it again.
        guard mode == .replay, ears.role == .hub, CACurrentMediaTime() - replayRestartedAt > 3 else { return }
        replayRestartedAt = CACurrentMediaTime()
        // The drive (and its sound) begins once the start screen has faded (LaunchSplash: 1.6 s + 0.5 s fade).
        replayHoldUntil = replayRestartedAt + Self.replayLeadIn
        events.removeAll()
        replayIDs = [:]
        ReplaySoundNames.byEvent = [:]
        replay?.restart()
        replayGeminiNext = 0
        updateReplay(dt: 0)
        // With the time on the Mac's clock, so record-drive.sh can line up the phone and CarPlay takes exactly.
        print("[HeadsUp] Recorded drive: started at \(String(format: "%.3f", Date().timeIntervalSince1970))")
        fflush(stdout)
    }

    /// Moves the car along the recorded route and shows the sounds that were playing at that moment.
    private func updateReplay(dt: Double) {
        guard var player = replay else { return }
        // Under the start screen: the car waits at the start, silent.
        if CACurrentMediaTime() < replayHoldUntil {
            let pose = player.replay.pose(at: player.time)
            location.simulate(pose.coordinate, heading: pose.heading)
            if replayAudio?.isPlaying == true {
                replayAudio?.pause()
                Self.logReplayAudio("pause")
            }
            return
        }
        let before = player.time
        player.advance(dt)
        replay = player
        let t = player.time
        if player.jumped || t < before {  // a cut or back to the start: the sounds on screen are from elsewhere
            events.removeAll()
            replayIDs = [:]
            ReplaySoundNames.byEvent = [:]
            replayGeminiNext = player.replay.gemini?.firstIndex { $0.t > t } ?? 0
        }

        // The map camera animates between positions, so a few updates a second are enough.
        replayLocationClock += dt
        // Every frame: the map follows without animation (SoundMapView), which stays smooth even while
        // fast-forwarding covers ~500 m a second. The status text only needs a few updates a second.
        let pose = player.replay.pose(at: t)
        location.simulate(pose.coordinate, heading: pose.heading)
        if dt == 0 || replayLocationClock >= 0.25 {
            replayLocationClock = 0
            replayClock = t
            replayFastForward = player.isFastForwarding
        }

        syncReplayAudio(player: player)

        for (index, e) in player.replay.active(at: t) {
            guard let kind = e.soundKind else { continue }
            let remaining = e.end - t
            if let id = replayIDs[index], let i = events.firstIndex(where: { $0.id == id }) {
                events[i].life = events[i].age + remaining + 0.3
                continue
            }
            var ev = SoundEvent(id: makeID(), kind: kind, isLive: true, life: remaining + 0.3, seed: Double.random(in: 0..<100))
            ev.prominence = max(2, e.prominence - 6)  // same scale as live: dB above background minus the 6 dB margin
            ev.confidence = 1
            ev.directionSolid = e.bearing != nil && e.strength >= 0.3
            if let b = e.bearing {
                let r = 60 - 45 * ev.loudness, a = b * .pi / 180
                ev.position = [r * sin(a), r * cos(a)]
            }
            replayIDs[index] = ev.id
            if let name = e.name { ReplaySoundNames.byEvent[ev.id] = name }
            events.append(ev)
        }
        playReplayGemini(at: t, player: player)
        // Live-style events age in tick(); replay events are live events, so nothing else to do here.
    }

    /// Off: on this recording Gemini added nothing right (see below), so the drive shows only what the phones heard.
    /// The answers stay in drive-replay.json; set this to true to play them.
    static let replayPlaysGemini = false

    /// Gemini's answers for the recorded drive, each when its clip ends, as if the sensor box had just sent it.
    /// Answers passed while fast-forwarding are skipped. A Gemini sound that one of the recording's sounds also is
    /// takes that sound's direction; others show without one.
    private func playReplayGemini(at t: Double, player: ReplayPlayer) {
        guard Self.replayPlaysGemini, let clips = player.replay.gemini else { return }
        while replayGeminiNext < clips.count, clips[replayGeminiNext].t <= t {
            let clip = clips[replayGeminiNext]
            replayGeminiNext += 1
            guard t - clip.t < 1.5 else { continue }
            // Everything the recording has during the clip's 3 s, not just at its end.
            let active = player.replay.events.filter { $0.end > clip.t - clip.clip && $0.start < clip.t }
            // On this recording Gemini called the reversing beeps a chime or a siren, missed the horns and called the
            // blinker a door. So it only confirms: a HeadsUp kind counts when the recording has it right then, and
            // its other sounds show only while the recording has nothing else going on.
            let sounds = clip.sounds.filter { s in
                if let kind = s.kind.flatMap(SoundKind.init) { return active.contains { $0.soundKind == kind } }
                return active.isEmpty
            }
            guard !sounds.isEmpty else { continue }
            let scene = EarScene(deviceID: "recorded-drive", name: "Recorded drive", hubTime: 0, clip: clip.clip, sounds: sounds,
                                 transcript: "", language: "", driving: true, summary: clip.summary ?? "")
            applyGemini(scene) { kind in
                guard let e = active.first(where: { $0.soundKind == kind && $0.bearing != nil }) else { return (nil, false) }
                return (e.bearing, e.strength >= 0.3)
            }
        }
    }

    /// Keeps the recorded sound in step with the replay: plays at normal speed, silent while fast-forwarding.
    private func syncReplayAudio(player: ReplayPlayer) {
        guard replaySound, !player.isFastForwarding, let offset = player.replay.audioOffset(at: player.time) else {
            if replayAudio?.isPlaying == true {
                replayAudio?.pause()
                Self.logReplayAudio("pause")
            }
            return
        }
        if replayAudio == nil, let file = player.replay.audio?.file,
           let url = Bundle.main.url(forResource: file, withExtension: "m4a") {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try? session.setActive(true)
            replayAudio = try? AVAudioPlayer(contentsOf: url)
            replayAudio?.prepareToPlay()
        }
        guard let audio = replayAudio else { return }
        let jumped = abs(audio.currentTime - offset) > 0.25
        if jumped { audio.currentTime = offset }
        if !audio.isPlaying || jumped {
            if !audio.isPlaying { audio.play() }
            Self.logReplayAudio("play \(String(format: "%.3f", offset))")
        }
    }

    /// For Tools/demo/record-drive.sh, which puts the drive's sound into the screen recordings: when the sound
    /// starts (and from where in the file) or stops, on the Mac's clock.
    private static func logReplayAudio(_ what: String) {
        print("[HeadsUp] Replay audio: \(what) at \(String(format: "%.3f", Date().timeIntervalSince1970))")
        fflush(stdout)
    }

    private func trimEvents() {
        if events.count > 6 { events.removeFirst(events.count - 6) }
    }

    // MARK: Live sounds

    private func handleReading(_ r: LiveListener.Reading) {
        ears.handleOwn(r)
        // With ears connected, the hub's own reading goes into the fusion instead (see ingestFused).
        if ears.role == .hub && !ears.hasActiveEars { ingest(r) }
    }

    /// One phone on its own: direction only from its stereo microphones, if at all.
    private func ingest(_ r: LiveListener.Reading) {
        guard mode == .live, ears.role == .hub else { return }
        let prominence = max(2, r.level - r.noiseFloor + 4)
        let bearing = estimateDirection ? r.pan.map { $0 * 75 } : nil
        for (kind, confidence) in cabinGate.filter(r.detections) {  // [watch branch] cabin sound gate
            guard isLoudEnough(kind, above: r.level - r.noiseFloor) else { continue }
            upsertLive(kind: kind, confidence: confidence, level: r.level, prominence: prominence, bearing: bearing, solid: false)
        }
        trimEvents()
        updateAlert()
    }

    /// Several phones: direction from comparing how loud each phone hears the sound.
    private func ingestFused(_ fused: [FusedSound]) {
        guard mode == .live, ears.role == .hub else { return }
        // Cabin sounds (turn signal, chime) pass the same gate as with one phone; they never get a position.
        let allowed = cabinGate.filter(Dictionary(fused.map { ($0.kind, $0.confidence) }, uniquingKeysWith: max))
        for f in fused where allowed[f.kind] != nil && isLoudEnough(f.kind, above: f.prominence) {
            upsertLive(kind: f.kind, confidence: f.confidence, level: f.prominence, prominence: max(2, f.prominence + 4),
                       bearing: f.bearing, solid: f.isSolid)
        }
        trimEvents()
        updateAlert()
    }

    /// What Gemini heard on the sensor box (EarScene, about every 3 s). Its sounds that are HeadsUp kinds show like
    /// the classifier's, with the pod's direction, and stay until the next answer is due; a sound the classifier
    /// already shows only lives on. Gemini names sounds even through engine noise, so its own loudness word replaces
    /// the 8 dB rule: "faint" only counts for critical sounds. Cabin sounds keep to the classifier and its gate.
    private func ingestGemini(_ scene: EarScene, bearing: Double?, solid: Bool) {
        guard mode == .live, ears.role == .hub else { return }
        applyGemini(scene) { _ in (bearing, solid) }
    }

    /// Shows one Gemini answer (live from the sensor box, or from the recorded drive). `direction` gives each sound
    /// kind's bearing and whether it is solid.
    private func applyGemini(_ scene: EarScene, direction: (SoundKind) -> (Double?, Bool)) {
        nearbyCount += 1
        noteNearby(GeminiNearby(scene, id: nearbyCount))
        let hold = scene.clip + 2
        for s in scene.sounds {
            guard let kind = s.kind.flatMap(SoundKind.init), !kind.isInCabin else { continue }
            guard s.loudness != "faint" || kind.urgency == .critical else { continue }
            let (bearing, solid) = direction(kind)
            if let i = events.firstIndex(where: { $0.isLive && $0.kind == kind }) {
                events[i].life = max(events[i].life, events[i].age + hold)
                if events[i].position == nil, bearing != nil {
                    events[i].position = livePosition(bearing: bearing, loudness: events[i].loudness, previous: nil)
                }
                continue
            }
            let prominence: Double = s.loudness == "loud" ? 24 : s.loudness == "clear" ? 14 : 9
            upsertLive(kind: kind, confidence: 0.8, level: prominence, prominence: prominence, bearing: bearing, solid: solid, hold: hold)
        }
        trimEvents()
        updateAlert()
    }

    private func noteNearby(_ n: GeminiNearby) {
        nearby = n
        if let q = n.quote { lastWords = (q, n.time) }
        if let o = n.othersLine { lastOthers = (o, n.time) }
        updateNearbyLine()
    }

    private func updateNearbyLine() {
        let now = Date()
        let fresh = { (e: (text: String, time: Date)?) in e.flatMap { now.timeIntervalSince($0.time) < GeminiNearby.showFor ? $0.text : nil } }
        let line = fresh(lastWords) ?? fresh(lastOthers)
        if line != nearbyLine { nearbyLine = line }
    }

    /// A new outside sound must be clearly louder than the background (300–3000 Hz) before it is shown; one already on
    /// screen may stay down to `keepAboveBackground`, so it doesn't flicker. On a real test drive this removed 59 of 60
    /// false alarms from road and engine noise and kept the three real horns. Cabin sounds have their own gate.
    static let showAboveBackground = 8.0
    static let keepAboveBackground = 4.0

    private func isLoudEnough(_ kind: SoundKind, above db: Double) -> Bool {
        if kind.isInCabin { return true }
        let showing = events.contains { $0.isLive && $0.kind == kind }
        return db >= (showing ? Self.keepAboveBackground : Self.showAboveBackground)
    }

    /// Adds a live sound or updates the one already showing. `level` is only used for the trend, so it just has to
    /// be measured the same way each time.
    private func upsertLive(kind: SoundKind, confidence: Double, level: Double, prominence: Double, bearing: Double?, solid: Bool,
                            hold: Double = 2.5) {
        if let i = events.firstIndex(where: { $0.isLive && $0.kind == kind }) {
            var ev = events[i]
            let dt = max(ev.age - ev.lastHeard, 0.2)
            // A sound that gets louder is coming closer.
            let slope = (level - ev.lastLevel) / dt
            ev.trendValue += (-slope * 0.5 - ev.trendValue) * 0.4
            ev.lastLevel = level
            ev.lastHeard = ev.age
            ev.life = max(ev.life, ev.age + hold)
            ev.prominence += (prominence - ev.prominence) * 0.5
            ev.confidence = confidence
            ev.position = livePosition(bearing: bearing, loudness: ev.loudness, previous: ev.position)
            ev.directionSolid = solid
            events[i] = ev
        } else {
            var ev = SoundEvent(id: makeID(), kind: kind, isLive: true, life: hold, seed: Double.random(in: 0..<100))
            ev.prominence = prominence
            ev.confidence = confidence
            ev.lastLevel = level
            ev.position = livePosition(bearing: bearing, loudness: ev.loudness, previous: nil)
            ev.directionSolid = solid
            events.append(ev)
        }
    }

    /// Turns a direction into a spot on the map around the car. Louder sounds are drawn closer.
    private func livePosition(bearing degrees: Double?, loudness: Double, previous: SIMD2<Double>?) -> SIMD2<Double>? {
        guard let degrees else { return nil }
        var bearing = degrees * .pi / 180
        if let p = previous {
            // Smooth along the shorter way round, so an arrow near "behind" doesn't spin through "ahead".
            let old = atan2(p.x, p.y)
            var delta = bearing - old
            delta = atan2(sin(delta), cos(delta))
            bearing = old + delta * 0.35
        }
        let r = 60 - 45 * loudness
        return [r * sin(bearing), r * cos(bearing)]
    }

    // MARK: Mirror

    /// Mirror mode: shows the other iPhone's sounds. Ids stay those of the source, so bubbles and rings keep animating
    /// smoothly; positions are rebuilt from bearing and loudness like `livePosition`, or from the distance when the
    /// source knows it (demo).
    private func applyMirror(_ s: SceneSnapshot) {
        guard mode == .mirror, ears.role == .hub else { return }
        mirrorLastPacket = CACurrentMediaTime()
        let incoming = Set(s.events.map(\.id))
        events.removeAll { !incoming.contains($0.id) }
        mirrorTargets = mirrorTargets.filter { incoming.contains($0.key) }

        for w in s.events {
            guard let kind = SoundKind(rawValue: w.kind) else { continue }
            let target: SIMD2<Double>? = kind.isInCabin ? nil : w.bearing.map { b in
                let r = w.distance ?? (60 - 45 * w.loudness), a = b * .pi / 180
                return [r * sin(a), r * cos(a)]
            }
            let trend = Trend(wireName: w.trend)
            let trendValue: Double = trend == .approaching ? -1 : trend == .movingAway ? 1 : 0
            if let i = events.firstIndex(where: { $0.id == w.id }) {
                var ev = events[i]
                ev.prominence = w.prominence
                ev.confidence = w.confidence
                ev.directionSolid = w.directionSolid
                ev.distance = w.distance
                ev.trendValue = trendValue
                ev.age = w.age
                ev.life = w.life
                // A sound that just got a direction jumps there; one that lost it shows as "around you".
                if target == nil || ev.position == nil { ev.position = target }
                events[i] = ev
            } else {
                var ev = SoundEvent(id: w.id, kind: kind, isLive: w.live, position: target, age: w.age, life: w.life,
                                    distance: w.distance, prominence: w.prominence, trendValue: trendValue, confidence: w.confidence,
                                    directionSolid: w.directionSolid, seed: Double(w.id % 100))
                ev.lastHeard = w.age
                events.append(ev)
            }
            mirrorTargets[w.id] = target
        }
        trimEvents()
        mirrorTopID = s.alert?.id
        if let n = s.nearby, n.id != nearby?.id { noteNearby(n.model) }
        let state = MirrorState.showing(source: s.source, mode: s.mode)
        if mirrorState != state { mirrorState = state }
        updateAlert()
    }

    /// Between snapshots: age the sounds, glide them to where the source has them, and give up after a silence.
    private func tickMirror(dt: Double) {
        if let last = mirrorLastPacket, CACurrentMediaTime() - last > Self.mirrorTimeout { clearMirror() }
        let k = 1 - exp(-dt * 10)
        for i in events.indices {
            events[i].age += dt
            guard let target = mirrorTargets[events[i].id], let p = events[i].position else { continue }
            // Along the shorter way round, so a sound near "behind" doesn't swing through "ahead".
            let a0 = atan2(p.x, p.y), a1 = atan2(target.x, target.y)
            let a = a0 + atan2(sin(a1 - a0), cos(a1 - a0)) * k
            let r0 = (p.x * p.x + p.y * p.y).squareRoot(), r1 = (target.x * target.x + target.y * target.y).squareRoot()
            let r = r0 + (r1 - r0) * k
            events[i].position = [r * sin(a), r * cos(a)]
        }
        events.removeAll { $0.age >= $0.life }
        alertClock += dt
        if alertClock >= 0.2 {
            alertClock = 0
            updateAlert()
        }
    }

    private func clearMirror() {
        events.removeAll()
        mirrorTargets = [:]
        mirrorTopID = nil
        mirrorLastPacket = nil
        if mirrorState != .waiting { mirrorState = .waiting }
        updateAlert()
    }

    // MARK: Alert

    /// Picks the sound to show in the big alert. Behind the car only an approaching siren or a horn (someone honking
    /// at you) counts.
    private func updateAlert() {
        var list = events.filter { $0.isVisible && $0.age >= 0 && (!$0.isBehind || ($0.kind == .siren && $0.trend == .approaching) || $0.kind == .horn) }
            .sorted { a, b in a.kind.urgency != b.kind.urgency ? a.kind.urgency > b.kind.urgency : a.prominence > b.prominence }

        // Keep the current alert unless something more urgent or clearly louder (4 dB) shows up.
        if let i = list.firstIndex(where: { $0.id == lastTopID }), i > 0,
           list[0].kind.urgency == list[i].kind.urgency, list[0].prominence < list[i].prominence + 4 {
            list.insert(list.remove(at: i), at: 0)
        }
        // A mirror shows the alert the source shows, so both screens always agree.
        if mode == .mirror {
            if let id = mirrorTopID, let i = list.firstIndex(where: { $0.id == id }) {
                list.insert(list.remove(at: i), at: 0)
            } else if mirrorTopID == nil {
                list = []
            }
        }

        guard let top = list.first else {
            lastTopID = nil
            if alert != nil { alert = nil }
            return
        }
        lastTopID = top.id
        let next = SoundAlert(top: top, others: Array(list.dropFirst().prefix(1)))
        if next != alert { alert = next }
    }
}

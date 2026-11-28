import AVFoundation
import Combine
import UIKit

/// Holds every sound around the car and decides which one the driver should see. Shared by the iPhone screen and CarPlay.
/// Everything here runs on the main queue.
final class SoundEngine: ObservableObject {
    static let shared = SoundEngine()

    enum Mode: String, CaseIterable, Identifiable {
        case live, demo
        var id: String { rawValue }
        var title: String { self == .live ? "Live microphone" : "Demo drive" }
    }

    enum ListenerState: Equatable {
        case off
        case needsPermission
        case denied
        case listening(stereo: Bool)
        case failed(String)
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

    /// All current sounds. Read by the map views every frame.
    private(set) var events: [SoundEvent] = []
    /// Seconds since start, for animations.
    private(set) var time: Double = 0

    let location = LocationTracker()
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

    private init() {
        #if targetEnvironment(simulator)
        let fallback = Mode.demo   // the simulator has no useful microphone in a car
        #else
        let fallback = Mode.live
        #endif
        mode = UserDefaults.standard.string(forKey: "mode").flatMap(Mode.init(rawValue:)) ?? fallback
        estimateDirection = UserDefaults.standard.object(forKey: "estimateDirection") as? Bool ?? true

        listener.onReading = { [weak self] in self?.ingest($0) }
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
        if mode == .demo { sim.playScene(events: &events, nextID: makeID) }
        lastTick = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        applyMode()
    }

    private func applyMode() {
        guard started else { return }
        switch mode {
        case .live:
            events.removeAll { !$0.isLive }
            startListening()
        case .demo:
            stopListening()
            sim.playScene(events: &events, nextID: makeID)
        }
        updateAlert()
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func startListening() {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            do {
                let stereo = try listener.start(stereo: estimateDirection)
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
                    guard self.mode == .live else { return }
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
        if kind == .siren || kind == .train { events.removeAll { !$0.isLive && $0.kind.urgency == .critical } }
        var ev = sim.make(kind, id: makeID())
        ev.age = 0.05
        events.append(ev)
        trimEvents()
        updateAlert()
    }

    func replayScene() {
        start()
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

        sim.update(dt: dt, events: &events, spawning: mode == .demo, nextID: makeID)
        for i in events.indices where events[i].isLive { events[i].age += dt }
        events.removeAll { $0.age >= $0.life }
        trimEvents()

        alertClock += dt
        if alertClock >= 0.2 {
            alertClock = 0
            updateAlert()
        }
    }

    private func trimEvents() {
        if events.count > 6 { events.removeFirst(events.count - 6) }
    }

    // MARK: Live sounds

    private func ingest(_ r: LiveListener.Reading) {
        guard mode == .live else { return }
        let prominence = max(2, r.level - r.noiseFloor + 4)

        for (kind, confidence) in cabinGate.filter(r.detections) {  // [watch branch] cabin sound gate
            if let i = events.firstIndex(where: { $0.isLive && $0.kind == kind }) {
                var ev = events[i]
                let dt = max(ev.age - ev.lastHeard, 0.2)
                // A sound that gets louder is coming closer.
                let slope = (r.level - ev.lastLevel) / dt
                ev.trendValue += (-slope * 0.5 - ev.trendValue) * 0.4
                ev.lastLevel = r.level
                ev.lastHeard = ev.age
                ev.life = ev.age + 2.5
                ev.prominence += (prominence - ev.prominence) * 0.5
                ev.confidence = confidence
                ev.position = livePosition(pan: r.pan, loudness: ev.loudness, previous: ev.position)
                events[i] = ev
            } else {
                var ev = SoundEvent(id: makeID(), kind: kind, isLive: true, life: 2.5, seed: Double.random(in: 0..<100))
                ev.prominence = prominence
                ev.confidence = confidence
                ev.lastLevel = r.level
                ev.position = livePosition(pan: r.pan, loudness: ev.loudness, previous: nil)
                events.append(ev)
            }
        }
        trimEvents()
        updateAlert()
    }

    /// Turns a left/right balance into a spot on the map in front of the car. Louder sounds are drawn closer.
    private func livePosition(pan: Double?, loudness: Double, previous: SIMD2<Double>?) -> SIMD2<Double>? {
        guard estimateDirection, let pan else { return nil }
        var bearing = pan * 75 * .pi / 180
        if let p = previous {
            let old = atan2(p.x, p.y)
            bearing = old + (bearing - old) * 0.35
        }
        let r = 60 - 45 * loudness
        return [r * sin(bearing), r * cos(bearing)]
    }

    // MARK: Alert

    /// Picks the sound to show in the big alert. Behind the car only an approaching siren counts.
    private func updateAlert() {
        var list = events.filter { $0.isVisible && $0.age >= 0 && (!$0.isBehind || ($0.kind == .siren && $0.trend == .approaching)) }
            .sorted { a, b in a.kind.urgency != b.kind.urgency ? a.kind.urgency > b.kind.urgency : a.prominence > b.prominence }

        // Keep the current alert unless something more urgent or clearly louder (4 dB) shows up.
        if let i = list.firstIndex(where: { $0.id == lastTopID }), i > 0,
           list[0].kind.urgency == list[i].kind.urgency, list[0].prominence < list[i].prominence + 4 {
            list.insert(list.remove(at: i), at: 0)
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

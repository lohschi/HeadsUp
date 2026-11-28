import AVFoundation
import Combine
import Security
import SwiftUI

enum DirectionMode: String, CaseIterable, Identifiable {
    case auto, array, iphones, off
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "Automatic (array, then iPhones)"
        case .array: return "Microphone array only"
        case .iphones: return "iPhones as ears only"
        case .off: return "Off"
        }
    }
}

enum KeyStatus: Equatable {
    case missing, unchecked, checking, ok, rejected(String), failed(String)

    var text: String {
        switch self {
        case .missing: return "No key: using on-device detection only"
        case .unchecked: return "Key saved"
        case .checking: return "Checking…"
        case .ok: return "Key works"
        case .rejected(let m): return "Key refused: \(m)"
        case .failed(let m): return "Could not check: \(m)"
        }
    }
}

/// Everything HeadsUp for Mac knows and decides. Runs on the main thread.
///
/// Flow: the microphone's on-device classifier proposes a sound → small rules (confidence, how long it lasts) →
/// Gemini listens to a 3.5 s clip and decides whether it is worth telling the user, and what exactly it is →
/// the overlay pops up a small circle at the screen edge in the direction found by the microphone array or the iPhones.
/// Without a key, or when Gemini can't be reached, the on-device result is used directly.
final class AppModel: ObservableObject {
    // MARK: Settings

    @Published var paused = UserDefaults.standard.bool(forKey: "paused") {
        didSet { UserDefaults.standard.set(paused, forKey: "paused"); restartAudio() }
    }
    @Published var deviceUID: String = UserDefaults.standard.string(forKey: "deviceUID") ?? "" {
        didSet { UserDefaults.standard.set(deviceUID, forKey: "deviceUID"); restartAudio() }
    }
    @Published var directionMode = DirectionMode(rawValue: UserDefaults.standard.string(forKey: "directionMode") ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(directionMode.rawValue, forKey: "directionMode"); applyDirectionMode() }
    }
    @Published var geometry: MicGeometry = AppModel.loadGeometry() {
        didSet {
            if let data = try? JSONEncoder().encode(geometry) { UserDefaults.standard.set(data, forKey: "geometry") }
            listener.updateGeometry(arrayGeometry, channels: audioStatus.channels)
        }
    }
    @Published var useGemini = UserDefaults.standard.object(forKey: "useGemini") as? Bool ?? true {
        didSet { UserDefaults.standard.set(useGemini, forKey: "useGemini") }
    }
    @Published var model = UserDefaults.standard.string(forKey: "geminiModel") ?? GeminiJudge.defaultModel {
        didSet { UserDefaults.standard.set(model, forKey: "geminiModel") }
    }
    @Published var maxCallsPerHour = UserDefaults.standard.object(forKey: "maxCallsPerHour") as? Int ?? 120 {
        didSet { UserDefaults.standard.set(maxCallsPerHour, forKey: "maxCallsPerHour") }
    }
    /// 0 = only very clear sounds, 1 = also faint or uncertain ones.
    @Published var sensitivity = UserDefaults.standard.object(forKey: "sensitivity") as? Double ?? 0.5 {
        didSet { UserDefaults.standard.set(sensitivity, forKey: "sensitivity") }
    }
    /// A small dot in the top-right corner while HeadsUp listens, so the user knows it is on.
    @Published var showListeningDot = UserDefaults.standard.object(forKey: "showListeningDot") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showListeningDot, forKey: "showListeningDot") }
    }

    /// Learn which sounds are normal where the user is, and stop showing them (see SceneBaseline).
    @Published var learnScene = UserDefaults.standard.object(forKey: "learnScene") as? Bool ?? true {
        didSet { UserDefaults.standard.set(learnScene, forKey: "learnScene"); if learnScene { scene.reset() } }
    }

    // MARK: State

    @Published private(set) var audioStatus = AudioListener.Status()
    @Published private(set) var devices: [AudioInputDevice] = []
    @Published private(set) var micPermission: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published private(set) var level = -90.0
    @Published private(set) var noiseFloor = -60.0
    @Published private(set) var alerts: [MacAlert] = []
    @Published private(set) var history: [MacAlert] = []
    @Published private(set) var ignored: [IgnoredSound] = []
    @Published private(set) var keyStatus: KeyStatus = .missing
    @Published private(set) var hasKey = false
    @Published private(set) var callsThisHour = 0
    @Published private(set) var lastGeminiNote: String?
    @Published private(set) var arrayPlace: SoundPlace?
    @Published private(set) var topLabels: [(String, Double)] = []
    /// "Dismiss alarm (2 min)": no fire or CO pop-up until then. If the alarm is still sounding afterwards, it comes back.
    @Published private(set) var alarmSnoozedUntil: Date?
    /// What SceneBaseline learned as usual here, for the menu.
    @Published private(set) var usualHere: [(label: String, presence: Double)] = []
    @Published private(set) var sceneLearningFast = true

    var emergency: MacAlert? { alerts.first { $0.urgency == .emergency } }

    let earHub = EarHub()
    private let listener = AudioListener()
    private let judge = GeminiJudge()
    private var apiKey: String?
    private var cancellables: Set<AnyCancellable> = []
    private var tick: Timer?
    private var activity: NSObjectProtocol?

    // Detection bookkeeping
    private struct Run { var start: Date; var last: Date; var best: Double; var label: String }
    private var runs: [SoundCategory: Run] = [:]
    /// The one Gemini request on its way: every category heard while it is pending, with its on-device confidence,
    /// and the classifier labels for the prompt. They belong to the same moment (a knock is also "door"; a baby
    /// crying first shows up as "a loud sound"), so one clip and one answer cover them all.
    private var inFlight: [SoundCategory: Double]?
    private var inFlightHints: [String] = []
    /// The clip has been taken and sent. Sounds heard after that are not in it, so they can't share its answer.
    private var inFlightSent = false
    private var verdictCache: [SoundCategory: (verdict: GeminiVerdict?, time: Date)] = [:]
    private var lastLoudUnknown = Date.distantPast
    private var lastRequest = Date.distantPast
    private var callTimes: [Date] = []
    private var geminiBlockedUntil = Date.distantPast
    private var arrayPlaceTime = Date.distantPast
    private var testIndex = 0
    /// Gemini said a fire/CO pattern came from the computer's own audio: don't ask again for a minute while it plays.
    private var alarmFromMedia: [SoundCategory: Date] = [:]
    private var alarmConfirming: Set<SoundCategory> = []
    let scene = SceneBaseline()
    /// Levels of the last second, for the peak that SceneBaseline compares against.
    private var recentLevels: [(time: Date, level: Double)] = []
    private var recentPeak: Double { recentLevels.map(\.level).max() ?? level }

    init() {
        // --no-keychain: test runs without the Keychain prompt that every new ad-hoc build triggers.
        apiKey = CommandLine.arguments.contains("--no-keychain") ? nil : Keychain.load()
        hasKey = apiKey != nil
        Self.log("Gemini key in Keychain: \(hasKey ? "yes" : "no")")
        keyStatus = hasKey ? .unchecked : .missing

        listener.onStatus = { [weak self] status in
            self?.audioStatus = status
            if !status.deviceName.isEmpty { Self.log("input: \(status.deviceName), \(status.channels) ch, running \(status.running)" + (status.error.map { ", \($0)" } ?? "")) }
        }
        listener.onLevel = { [weak self] level, floor in self?.levelChanged(level, floor) }
        listener.onClassification = { [weak self] in self?.classified($0) }
        listener.onAlarmPattern = { [weak self] in self?.alarmPattern($0) }
        listener.onArrayEstimate = { [weak self] estimate in
            guard let self else { return }
            if let e = estimate {
                self.arrayPlace = SoundPlace(bearing: e.bearing, confidence: e.confidence, frontBackAmbiguous: e.frontBackAmbiguous,
                                             source: "mic array")
                self.arrayPlaceTime = Date()
            }
        }
        earHub.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
    }

    /// Called once at launch.
    func start() {
        // Keep listening while other apps are in front: no App Nap throttling.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep], reason: "Listening for sounds")
        refreshDevices()
        applyDirectionMode()
        requestMicrophoneThenStart()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.onTick() }
        RunLoop.main.add(timer, forMode: .common)
        tick = timer
        if hasKey { checkKey() }
    }

    // MARK: Audio

    private static func loadGeometry() -> MicGeometry {
        guard let data = UserDefaults.standard.data(forKey: "geometry"), let g = try? JSONDecoder().decode(MicGeometry.self, from: data) else {
            return .respeaker
        }
        return g
    }

    var selectedDevice: AudioInputDevice? {
        devices.first { $0.uid == deviceUID } ?? devices.first { $0.id == AudioDevices.defaultInputID() }
    }

    /// The geometry, if the direction mode allows the array at all.
    private var arrayGeometry: MicGeometry? {
        directionMode == .auto || directionMode == .array ? geometry : nil
    }

    var arrayUsable: Bool { arrayGeometry != nil && audioStatus.channels >= geometry.neededChannels }

    func refreshDevices() { devices = AudioDevices.inputDevices() }

    /// `--listen-file <path>`: test with a recording instead of the microphone.
    private let testFile: URL? = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--listen-file"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[i + 1])
    }()

    private func requestMicrophoneThenStart() {
        if let testFile {
            listener.startFile(url: testFile, geometry: arrayGeometry)
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            micPermission = .authorized
            restartAudio()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async {
                    self.micPermission = granted ? .authorized : .denied
                    if granted { self.restartAudio() }
                }
            }
        default:
            micPermission = AVCaptureDevice.authorizationStatus(for: .audio)
        }
    }

    func restartAudio() {
        if let testFile {
            listener.startFile(url: testFile, geometry: arrayGeometry)
            return
        }
        guard micPermission == .authorized else { return }
        if paused || micOff {
            listener.stop()
            return
        }
        listener.start(deviceUID: deviceUID.isEmpty ? nil : deviceUID, geometry: arrayGeometry)
    }

    /// --no-mic: this Mac doesn't listen at all (the demo's Mac 1 only shows what the sensor box hears, through the
    /// iPhone overlay); its own pop-ups and the listening dot stay off.
    let micOff = CommandLine.arguments.contains("--no-mic")

    /// --no-ear-hub: don't offer this Mac as a hub for iPhone ears. The demo's Mac 1 uses it, so the sensor box
    /// (an iPhone in Ear mode) joins the display on Mac 2 and not this Mac.
    private let earHubAllowed = !CommandLine.arguments.contains("--no-ear-hub")

    private func applyDirectionMode() {
        if earHubAllowed && (directionMode == .auto || directionMode == .iphones) { earHub.start() } else { earHub.stop() }
        listener.updateGeometry(arrayGeometry, channels: audioStatus.channels)
        if arrayGeometry == nil { arrayPlace = nil }
    }

    private func levelChanged(_ level: Double, _ floor: Double) {
        self.level = level
        noiseFloor = floor
        let now = Date()
        recentLevels.append((now, level))
        recentLevels.removeAll { now.timeIntervalSince($0.time) > 1 }
        if earHub.running { earHub.addMacLevel(level: level, floor: floor) }
    }

    /// The best direction right now: the microphone array if it heard something clearly, else the iPhones.
    func currentPlace() -> SoundPlace {
        if arrayUsable, let p = arrayPlace, Date().timeIntervalSince(arrayPlaceTime) < 1.5, p.confidence >= 0.3 { return p }
        if directionMode == .auto || directionMode == .iphones, let p = earHub.direction() { return p }
        return SoundPlace()
    }

    /// "The last sound came from straight ahead": turns the array so its last bearing becomes 0°.
    func setArrayAhead() {
        guard let p = arrayPlace, let b = p.bearing else { return }
        var g = geometry
        g.rotation = ((g.rotation - b).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        geometry = g
    }

    // MARK: Detection

    private var confidenceShift: Double { (0.5 - sensitivity) * 0.3 }   // ±0.15

    private func classified(_ labels: [String: Double]) {
        topLabels = labels.sorted { $0.value > $1.value }.prefix(4).map { ($0.key, $0.value) }
        if learnScene {
            scene.update(labels: labels, peak: recentPeak, floor: noiseFloor)
            let usual = scene.usualLabels()
            if usual.map(\.label) != usualHere.map(\.label) {
                Self.log("usual here now: " + (usual.isEmpty ? "nothing" : usual.map { "\($0.label) \(Int($0.presence * 100)) %" }.joined(separator: ", ")))
            }
            usualHere = usual
            sceneLearningFast = scene.isLearningFast
        }
        if level - noiseFloor > 6, !topLabels.isEmpty {
            Self.log("heard " + topLabels.map { "\($0.0) \(Int($0.1 * 100))%" }.joined(separator: ", ")
                     + String(format: " (%.0f dB above background)", level - noiseFloor))
        }
        let now = Date()

        // Best confidence per category in this result.
        var found: [SoundCategory: (Double, String)] = [:]
        for (label, confidence) in labels {
            guard let category = SoundCategory.forClassifierLabel(label) else { continue }
            guard confidence >= min(0.95, max(0.3, category.minConfidence + confidenceShift)) else { continue }
            if (found[category]?.0 ?? 0) < confidence { found[category] = (confidence, label) }
        }

        for (category, (confidence, label)) in found {
            var run = runs[category] ?? Run(start: now, last: now, best: 0, label: label)
            if now.timeIntervalSince(run.last) > 2.5 { run = Run(start: now, last: now, best: 0, label: label) }
            run.last = now
            if confidence > run.best { run.best = confidence; run.label = label }
            runs[category] = run
            guard now.timeIntervalSince(run.start) >= category.minimumDuration else { continue }
            candidate(category, confidence: run.best, label: run.label)
        }

        // A loud sound the classifier has no useful name for: let Gemini have a listen.
        let prominence = level - noiseFloor
        let top = labels.max { $0.value < $1.value }?.key ?? "silence"
        if found.isEmpty, prominence >= 25 - sensitivity * 10, !Self.boringLabels.contains(top), !isUsualHere(top),
           now.timeIntervalSince(lastLoudUnknown) > 10, alerts.allSatisfy({ now.timeIntervalSince($0.lastHeard) > 3 }) {
            lastLoudUnknown = now
            if geminiReady && inFlight == nil {
                askGemini(about: .other, hint: "a loud sound (\(Int(prominence)) dB above the background), classifier guess: \(top)", localConfidence: 0)
            }
        }
    }

    /// Labels that never deserve a closer look on their own.
    private static let boringLabels: Set<String> = [
        "silence", "music", "typing", "typing_computer_keyboard", "typewriter", "click", "breathing", "mechanical_fan",
        "air_conditioner", "writing", "chewing", "cough", "sneeze", "sigh", "tap", "crumpling_crinkling", "zipper",
        "wind_noise_microphone", "speech", "singing", "humming", "whistling",
    ]

    private func assessment(_ label: String) -> SceneBaseline.Assessment {
        learnScene ? scene.assess(label: label, peak: recentPeak) : .warmingUp
    }

    private func isUsualHere(_ label: String) -> Bool {
        if case .usual = assessment(label) { return true }
        return false
    }

    private func candidate(_ category: SoundCategory, confidence: Double, label: String) {
        let now = Date()
        // A fire or CO alarm is already showing: its beeps are part of it, not a second pop-up.
        if category == .alarm || category == .appliance, let i = alerts.firstIndex(where: { $0.urgency == .emergency }) {
            alerts[i].lastHeard = now
            return
        }
        // Part of the usual background here (chatter in a bar, the office printer): not news, and not worth a
        // Gemini request. Checked before keeping a circle alive, so a circle from the first moments in a new place
        // fades once the place is learned.
        // A usual sound that is much louder than usual (someone talking right next to you) still counts.
        let verdict = assessment(label)
        if case .usual(let presence) = verdict {
            noteIgnored(label.replacingOccurrences(of: "_", with: " "), reason: "Usual here: heard \(Int(presence * 100)) % of the last minutes")
            return
        }
        let sceneNote: String
        switch verdict {
        case .standsOut(let by): sceneNote = String(format: ", %.0f dB louder than usual here", by)
        case .unusual where learnScene: sceneNote = ", not usual here"
        default: sceneNote = ""
        }
        // Already showing it: keep it alive and update the direction.
        if let i = alerts.firstIndex(where: { $0.category == category }) {
            if now.timeIntervalSince(alerts[i].lastHeard) > 4 { alerts[i].count += 1 }
            alerts[i].lastHeard = now
            alerts[i].place = merged(alerts[i].place, currentPlace())
            return
        }
        // Gemini decided about this kind of sound a moment ago: reuse that, don't ask again.
        if let cached = verdictCache[category], now.timeIntervalSince(cached.time) < 30 {
            if let verdict = cached.verdict {
                show(from: verdict, fallback: category, decidedBy: "Gemini")
            } else {
                noteIgnored(label, reason: "Gemini said not relevant (a moment ago)")
            }
            return
        }
        // A request for this moment is waiting to be sent: join it, the clip will contain this sound too.
        // If the clip has already gone, wait for its answer; the sound is reported again half a second later.
        if inFlight != nil {
            if !inFlightSent && inFlight?[category] == nil {
                inFlight?[category] = confidence
                inFlightHints.append("\(label) (\(Int(confidence * 100)) % sure)")
                Self.log("joins the pending Gemini request: \(label) (\(Int(confidence * 100)) %)")
            }
            if category.defaultUrgency == .urgent && confidence >= 0.8 && !alerts.contains(where: { $0.category == category }) {
                show(category: category, title: category.title, urgency: .urgent, decidedBy: "On device", reason: "\(label) \(Int(confidence * 100)) %")
            }
            return
        }

        if geminiReady {
            // Possible emergencies show right away; Gemini can still take them back a second later.
            if category.defaultUrgency == .urgent && confidence >= 0.8 {
                show(category: category, title: category.title, urgency: .urgent, decidedBy: "On device", reason: "\(label) \(Int(confidence * 100)) %")
            }
            askGemini(about: category, hint: "\(label) (\(Int(confidence * 100)) % sure\(sceneNote))", localConfidence: confidence)
        } else if category == .voice && label == "speech" && verdict == .warmingUp {
            // Without Gemini and without a learned baseline, ordinary speech nearby (or from a video) would pop up
            // all day. Only shouting counts.
            noteIgnored("Speech", reason: "On device: ordinary speech is only shown when Gemini is on or HeadsUp has learned this place")
        } else {
            // With a learned baseline, speech that gets here is unusual for this place (a quiet library) or stands out.
            show(category: category, title: category.title, urgency: category.defaultUrgency, decidedBy: "On device",
                 reason: "\(label) \(Int(confidence * 100)) %\(sceneNote)")
        }
    }

    private func merged(_ old: SoundPlace, _ new: SoundPlace) -> SoundPlace {
        var p = new.bearing != nil ? new : old
        p.distance = old.distance ?? new.distance
        return p
    }

    // MARK: Alarm patterns

    /// The beep rhythm of a fire, CO or smoke-battery alarm, or steady beeping, found by AlarmPatternDetector.
    private func alarmPattern(_ event: AlarmPatternDetector.Event) {
        let hz = Int(event.frequency.rounded())
        switch event.pattern {
        case .fire, .carbonMonoxide:
            let category: SoundCategory = event.pattern == .fire ? .fireAlarm : .coAlarm
            let rhythm = event.pattern == .fire ? "temporal-3 (3 beeps, pause)" : "temporal-4 (4 quick beeps, pause)"
            Self.log("alarm pattern: \(category.title), \(rhythm), \(hz) Hz\(event.isNew ? "" : " (still sounding)")")
            let now = Date()
            if let until = alarmSnoozedUntil, now < until { return }
            // Still sounding: keep the pop-up (and the glow) up.
            if let i = alerts.firstIndex(where: { $0.category == category }) {
                alerts[i].lastHeard = now
                alerts[i].place = merged(alerts[i].place, currentPlace())
                if alerts[i].urgency == .emergency || alarmConfirming.contains(category) { return }
            }
            // The rhythm is unmistakable, but a film or video can play it too. Only then ask Gemini first.
            if AudioDevices.isOutputPlaying(), geminiReady, let key = apiKey {
                if let t = alarmFromMedia[category], now.timeIntervalSince(t) < 60 { return }
                show(category: category, title: "Possible \(category.title.lowercased())", urgency: .urgent, decidedBy: "Alarm pattern",
                     reason: "\(rhythm) at \(hz) Hz; the Mac is playing audio, asking Gemini")
                confirmAlarm(category, hint: "a \(category.title.lowercased()) beep rhythm, \(rhythm), at \(hz) Hz", key: key)
            } else {
                raiseEmergency(category, reason: "\(rhythm) at \(hz) Hz", decidedBy: "Alarm pattern")
            }
        case .beeping(let period):
            // Many European smoke alarms beep steadily, but so do ovens and timers: Gemini decides, and without
            // Gemini it shows as an appliance beeping.
            candidate(.appliance, confidence: 0.6, label: String(format: "steady beeping every %.1f s at %d Hz", period, hz))
        case .lowBattery:
            if AudioDevices.isOutputPlaying() {
                noteIgnored("Chirp every half minute", reason: "Alarm pattern: the Mac is playing audio")
                return
            }
            show(category: .smokeBattery, title: SoundCategory.smokeBattery.title, urgency: .info, decidedBy: "Alarm pattern",
                 reason: "A short chirp at \(hz) Hz at a fixed interval")
        }
    }

    private func raiseEmergency(_ category: SoundCategory, reason: String, decidedBy: String) {
        // The fire alarm replaces any plain "alarm" or "beeping" pop-up for the same sound.
        alerts.removeAll { ($0.category == .alarm || $0.category == .appliance) && $0.urgency < .emergency }
        show(category: category, title: category.title, urgency: .emergency, decidedBy: decidedBy, reason: reason)
    }

    /// Asks Gemini whether a fire/CO rhythm is a real alarm or comes from the computer's own audio. Independent of
    /// the normal one-request-per-moment queue, so an alarm never waits behind a doorbell.
    private func confirmAlarm(_ category: SoundCategory, hint: String, key: String) {
        alarmConfirming.insert(category)
        let clip = listener.recentAudio(seconds: 3.5)
        let model = self.model
        callTimes.append(Date())
        callsThisHour = callTimes.count
        Self.log("asking Gemini (\(model)) whether the \(category.title.lowercased()) is real")
        Task {
            let result: Result<GeminiVerdict, Error>
            do {
                result = .success(try await judge.judge(samples: clip.samples, sampleRate: clip.sampleRate, localHint: hint,
                                                        outputPlaying: true, scene: nil, key: key, model: model))
            } catch {
                result = .failure(error)
            }
            await MainActor.run {
                self.alarmConfirming.remove(category)
                switch result {
                case .success(let v):
                    Self.log("Gemini on the alarm: relevant \(v.relevant), \(v.category), \"\(v.label)\": \(v.reason)")
                    if v.relevant {
                        self.raiseEmergency(category, reason: "Alarm pattern, confirmed by Gemini: \(v.reason)", decidedBy: "Alarm pattern + Gemini")
                    } else {
                        self.alarmFromMedia[category] = Date()
                        self.alerts.removeAll { $0.category == category && $0.urgency < .emergency }
                        self.noteIgnored(category.title, reason: "Gemini: \(v.reason)")
                    }
                case .failure(let error):
                    // Can't check: safety first.
                    Self.log("Gemini failed on the alarm (\(error.localizedDescription)): showing it")
                    self.raiseEmergency(category, reason: "Alarm pattern (Gemini unavailable)", decidedBy: "Alarm pattern")
                }
            }
        }
    }

    /// Hides fire and CO pop-ups for two minutes. If the alarm is still going after that, it shows again.
    func dismissAlarm() {
        alarmSnoozedUntil = Date().addingTimeInterval(120)
        alerts.removeAll { $0.category == .fireAlarm || $0.category == .coAlarm }
        Self.log("alarm dismissed for 2 minutes")
    }

    func undoDismissAlarm() { alarmSnoozedUntil = nil }

    // MARK: Gemini

    private var geminiReady: Bool {
        guard useGemini, apiKey != nil, Date() > geminiBlockedUntil else { return false }
        if case .rejected = keyStatus { return false }
        callTimes.removeAll { Date().timeIntervalSince($0) > 3600 }
        return callTimes.count < maxCallsPerHour
    }

    private func askGemini(about category: SoundCategory, hint: String, localConfidence: Double) {
        guard let key = apiKey else { return }
        inFlight = [category: localConfidence]
        inFlightHints = [hint]
        inFlightSent = false
        // Wait a moment so the clip contains the sound, not just its start; and space requests out.
        let wait = max(1.0, 2.5 - Date().timeIntervalSince(lastRequest))
        lastRequest = Date().addingTimeInterval(wait)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            let clip = self.listener.recentAudio(seconds: 3.5)
            self.inFlightSent = true
            let hint = self.inFlightHints.joined(separator: "; ")
            Self.log("asking Gemini (\(self.model)) about \(hint)")
            let playing = AudioDevices.isOutputPlaying()
            let model = self.model
            let place = self.learnScene ? self.scene.description() : nil
            self.callTimes.append(Date())
            self.callsThisHour = self.callTimes.count
            Task {
                let result: Result<GeminiVerdict, Error>
                do {
                    result = .success(try await self.judge.judge(samples: clip.samples, sampleRate: clip.sampleRate, localHint: hint,
                                                                  outputPlaying: playing, scene: place, key: key, model: model))
                } catch {
                    result = .failure(error)
                }
                await MainActor.run { self.geminiAnswered(category, result: result, localConfidence: localConfidence) }
            }
        }
    }

    private func geminiAnswered(_ category: SoundCategory, result: Result<GeminiVerdict, Error>, localConfidence: Double) {
        let covered = inFlight ?? [category: localConfidence]
        inFlight = nil
        inFlightHints = []
        inFlightSent = false
        switch result {
        case .success(let verdict):
            Self.log("Gemini: relevant \(verdict.relevant), \(verdict.category), \"\(verdict.label)\", \(verdict.urgency), \(verdict.distance), \(String(format: "%.2f", verdict.confidence)): \(verdict.reason)")
            keyStatus = .ok
            let shown = SoundCategory(rawValue: verdict.category) ?? category
            if verdict.relevant {
                // Every label from this moment now points at Gemini's answer, so none of them asks again.
                for c in covered.keys { verdictCache[c] = (verdict, Date()) }
                alerts.removeAll { covered[$0.category] != nil && $0.category != shown && $0.decidedBy == "On device" }
                show(from: verdict, fallback: category, decidedBy: "Gemini")
                lastGeminiNote = "\(verdict.label): \(verdict.reason)"
            } else {
                for c in covered.keys { verdictCache[c] = (nil, Date()) }
                // Gemini disagrees with an early on-device alert: take it back.
                alerts.removeAll { covered[$0.category] != nil && $0.decidedBy == "On device" }
                noteIgnored(verdict.label, reason: "Gemini: \(verdict.reason)")
                lastGeminiNote = "Ignored \(verdict.label): \(verdict.reason)"
            }
        case .failure(let error):
            Self.log("Gemini failed: \(error.localizedDescription)")
            let g = error as? GeminiError
            if g?.isKeyProblem == true {
                keyStatus = .rejected(error.localizedDescription)
            } else if g?.isRateLimit == true {
                geminiBlockedUntil = Date().addingTimeInterval(60)
                lastGeminiNote = "Gemini busy (rate limit), on-device only for a minute"
            } else {
                lastGeminiNote = "Gemini failed: \(error.localizedDescription)"
            }
            // Fall back to the on-device result so nothing important is lost.
            for (c, confidence) in covered where c != .other && confidence >= c.minConfidence && !alerts.contains(where: { $0.category == c }) {
                show(category: c, title: c.title, urgency: c.defaultUrgency, decidedBy: "On device", reason: "Gemini unavailable")
            }
        }
    }

    // MARK: Alerts

    private func show(from verdict: GeminiVerdict, fallback: SoundCategory, decidedBy: String) {
        let category = SoundCategory(rawValue: verdict.category) ?? fallback
        let urgency = Urgency(rawValue: verdict.urgency) ?? category.defaultUrgency
        let label = verdict.label.trimmingCharacters(in: .whitespacesAndNewlines)
        show(category: category, title: label.isEmpty ? category.title : label, urgency: urgency, decidedBy: decidedBy,
             reason: verdict.reason, distance: verdict.distance == "unknown" ? nil : verdict.distance)
    }

    private func show(category: SoundCategory, title: String, urgency: Urgency, decidedBy: String, reason: String?, distance: String? = nil) {
        let now = Date()
        var place = currentPlace()
        place.distance = distance
        if let i = alerts.firstIndex(where: { $0.category == category }) {
            alerts[i].title = title
            alerts[i].urgency = max(alerts[i].urgency, urgency)
            alerts[i].lastHeard = now
            alerts[i].decidedBy = decidedBy
            alerts[i].reason = reason
            alerts[i].place = merged(place, alerts[i].place)
            if distance != nil { alerts[i].place.distance = distance }
            return
        }
        let alert = MacAlert(id: UUID(), category: category, title: title, urgency: urgency, place: place, firstHeard: now,
                             lastHeard: now, count: 1, decidedBy: decidedBy, reason: reason)
        alerts.insert(alert, at: 0)
        // At most four circles; the least urgent, oldest goes first.
        while alerts.count > 4 {
            if let i = alerts.indices.min(by: { (alerts[$0].urgency, alerts[$0].lastHeard) < (alerts[$1].urgency, alerts[$1].lastHeard) }) {
                alerts.remove(at: i)
            }
        }
        Self.log("ALERT \(title) [\(category.rawValue), \(urgency.rawValue)] \(place.summary)"
                 + (place.bearing.map { String(format: " %.0f°", $0) } ?? "") + " · \(decidedBy) · \(reason ?? "")")
        history.insert(alert, at: 0)
        if history.count > 20 { history.removeLast() }
    }

    private func noteIgnored(_ label: String, reason: String) {
        if let first = ignored.first, first.label == label, Date().timeIntervalSince(first.time) < 10 { return }
        Self.log("IGNORED \(label) · \(reason)")
        ignored.insert(IgnoredSound(label: label, reason: reason, time: Date()), at: 0)
        if ignored.count > 20 { ignored.removeLast() }
    }

    private func onTick() {
        let now = Date()
        // Follow a moving sound with the arrow while it is still heard. The microphones give one direction for
        // the loudest sound, so only the most recently heard circle follows it.
        if let i = alerts.indices.filter({ alerts[$0].decidedBy != "Test" }).max(by: { alerts[$0].lastHeard < alerts[$1].lastHeard }),
           now.timeIntervalSince(alerts[i].lastHeard) < 1.5 {
            alerts[i].place = merged(alerts[i].place, currentPlace())
        }
        alerts.removeAll { now > $0.expiresAt }
        if let until = alarmSnoozedUntil, now > until { alarmSnoozedUntil = nil }
        callTimes.removeAll { now.timeIntervalSince($0) > 3600 }
        if callsThisHour != callTimes.count { callsThisHour = callTimes.count }
    }

    func clearAlerts() { alerts.removeAll() }

    /// "Relearn this place": forget the learned background, for example after moving to another room.
    func relearnScene() {
        scene.reset()
        usualHere = []
        Self.log("scene baseline reset")
    }

    /// `--log`: print alerts and filtered sounds to standard output, for testing.
    private static let logging = CommandLine.arguments.contains("--log")
    static func log(_ line: @autoclosure () -> String) {
        guard logging else { return }
        print("\(Date().formatted(date: .omitted, time: .standard)) \(line())")
        fflush(stdout)
    }

    /// Shows a sample pop-up, for trying out the overlay and the direction mapping.
    func showTestAlert() {
        let samples: [(SoundCategory, String, Urgency, SoundPlace)] = [
            (.doorbell, "Doorbell", .important, SoundPlace(bearing: 270, confidence: 0.8, distance: "another room", source: "test")),
            (.alarm, "Smoke alarm", .urgent, SoundPlace(bearing: 180, confidence: 0.7, distance: "another room", source: "test")),
            (.voice, "Someone calling you", .important, SoundPlace(bearing: 40, confidence: 0.6, distance: "in the room", source: "test")),
            (.cat, "Cat meowing", .info, SoundPlace(bearing: 200, confidence: 0.7, distance: "in the room", source: "test")),
            (.dog, "Dog barking", .important, SoundPlace(bearing: 135, confidence: 0.8, distance: "outside", source: "test")),
            (.phone, "Phone ringing", .important, SoundPlace(bearing: nil, distance: "in the room")),
        ]
        let s = samples[testIndex % samples.count]
        testIndex += 1
        alerts.removeAll { $0.category == s.0 }
        let now = Date()
        alerts.insert(MacAlert(id: UUID(), category: s.0, title: s.1, urgency: s.2, place: s.3, firstHeard: now, lastHeard: now,
                               count: 1, decidedBy: "Test", reason: nil), at: 0)
        if alerts.count > 4 { alerts.removeLast() }
    }

    // MARK: Key

    func saveKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            Keychain.delete()
            apiKey = nil
            hasKey = false
            keyStatus = .missing
            return
        }
        let status = Keychain.save(trimmed)
        apiKey = trimmed
        hasKey = true
        verdictCache.removeAll()
        if status == errSecSuccess {
            Self.log("Gemini key saved in the Keychain (\(trimmed.count) characters)")
            checkKey()
        } else {
            // Still use it for this session, but say it won't survive a restart.
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
            Self.log("Gemini key could not be saved in the Keychain: \(message)")
            keyStatus = .failed("Keychain: \(message). Using the key until HeadsUp quits.")
        }
    }

    func checkKey() {
        guard let key = apiKey else { keyStatus = .missing; return }
        keyStatus = .checking
        let model = self.model
        Task {
            let result = await judge.check(key: key, model: model)
            await MainActor.run {
                switch result {
                case .success:
                    self.keyStatus = .ok
                    Self.log("Gemini key check (\(model)): works")
                case .failure(let e):
                    self.keyStatus = e.isKeyProblem ? .rejected(e.localizedDescription) : .failed(e.localizedDescription)
                    Self.log("Gemini key check (\(model)): \(e.localizedDescription)")
                }
            }
        }
    }
}

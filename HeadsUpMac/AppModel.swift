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

    init() {
        apiKey = Keychain.load()
        hasKey = apiKey != nil
        Self.log("Gemini key in Keychain: \(hasKey ? "yes" : "no")")
        keyStatus = hasKey ? .unchecked : .missing

        listener.onStatus = { [weak self] status in
            self?.audioStatus = status
            if !status.deviceName.isEmpty { Self.log("input: \(status.deviceName), \(status.channels) ch, running \(status.running)" + (status.error.map { ", \($0)" } ?? "")) }
        }
        listener.onLevel = { [weak self] level, floor in self?.levelChanged(level, floor) }
        listener.onClassification = { [weak self] in self?.classified($0) }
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
        if paused {
            listener.stop()
            return
        }
        listener.start(deviceUID: deviceUID.isEmpty ? nil : deviceUID, geometry: arrayGeometry)
    }

    private func applyDirectionMode() {
        if directionMode == .auto || directionMode == .iphones { earHub.start() } else { earHub.stop() }
        listener.updateGeometry(arrayGeometry, channels: audioStatus.channels)
        if arrayGeometry == nil { arrayPlace = nil }
    }

    private func levelChanged(_ level: Double, _ floor: Double) {
        self.level = level
        noiseFloor = floor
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
        if found.isEmpty, prominence >= 25 - sensitivity * 10, !Self.boringLabels.contains(top),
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

    private func candidate(_ category: SoundCategory, confidence: Double, label: String) {
        let now = Date()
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
            askGemini(about: category, hint: "\(label) (\(Int(confidence * 100)) % sure)", localConfidence: confidence)
        } else if category == .voice && label == "speech" {
            // Without Gemini, ordinary speech nearby (or from a video) would pop up all day. Only shouting counts.
            noteIgnored("Speech", reason: "On device: ordinary speech is only shown when Gemini is on")
        } else {
            show(category: category, title: category.title, urgency: category.defaultUrgency, decidedBy: "On device",
                 reason: "\(label) \(Int(confidence * 100)) %")
        }
    }

    private func merged(_ old: SoundPlace, _ new: SoundPlace) -> SoundPlace {
        var p = new.bearing != nil ? new : old
        p.distance = old.distance ?? new.distance
        return p
    }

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
            self.callTimes.append(Date())
            self.callsThisHour = self.callTimes.count
            Task {
                let result: Result<GeminiVerdict, Error>
                do {
                    result = .success(try await self.judge.judge(samples: clip.samples, sampleRate: clip.sampleRate, localHint: hint,
                                                                  outputPlaying: playing, key: key, model: model))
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
        callTimes.removeAll { now.timeIntervalSince($0) > 3600 }
        if callsThisHour != callTimes.count { callsThisHour = callTimes.count }
    }

    func clearAlerts() { alerts.removeAll() }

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

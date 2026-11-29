import AVFoundation
import Combine
import Foundation
import os
import Speech
import UIKit

/// The sensor box: this iPhone's microphone says WHAT a sound is (Apple's on-device classifier), the ESP32 sensor pod
/// next to it says WHERE it comes from (three loudness levels over Bluetooth LE). Both go to the display (the driver's
/// iPhone running HeadsUp, in the demo a simulator on Mac 2) over the phones-as-ears link, as an ear does. Only sound
/// names and numbers go to the display, never audio. Everything here runs on the main queue.
///
/// With a Gemini API key set, the last few seconds of audio also go to Google Gemini every few seconds, which describes
/// every sound around (water running, people talking, music…) and what it is, and says whether an engine or road
/// noise is audible; an engine for most of two minutes means "Driving". Apple's classifier keeps running alongside.
///
/// Shared code from the HeadsUp app (CarPilot/): LiveListener (microphone + classifier), SensorPodLink (BLE),
/// SensorPodLevels (packet), Fusion (pod direction), PeerLink (link to the display).
final class SensorBox: ObservableObject {
    enum Microphone: Equatable {
        case starting, on, denied
        case failed(String)
    }

    struct Heard: Equatable, Identifiable {
        let kind: SoundKind
        let confidence: Double
        var id: SoundKind { kind }
    }

    @Published private(set) var microphone: Microphone = .starting
    /// What the classifier heard in its last window (about every half second), most confident first.
    @Published private(set) var heard: [Heard] = []
    /// dB above the microphone's background noise (300–3000 Hz), over the last second.
    @Published private(set) var loudness: Double = 0
    @Published private(set) var podState: SensorPodLink.State = .off
    /// The pod's latest levels, and the direction from its last second.
    @Published private(set) var pod: PodLevels?
    @Published private(set) var podFlags: PodPacket.Flags = []
    /// Connected to a display (HeadsUp in Display mode) and its clock is synced.
    @Published private(set) var displayConnected = false
    @Published private(set) var displaySynced = false
    /// The displays this box sends to (every HeadsUp display nearby, each with its own clock).
    @Published private(set) var displayNames: [String] = []
    /// Seconds left of the fake fire alarm (0 = off), and a problem with playing it, if any.
    @Published private(set) var fakeAlarmLeft = 0
    @Published private(set) var fakeAlarmProblem: String?

    // MARK: Gemini state

    /// A Gemini key is stored in the Keychain.
    @Published private(set) var geminiKeySet = SensorKeychain.load() != nil
    /// What the Gemini part is doing, in a few words.
    @Published private(set) var geminiStatus = ""
    /// The last answer, and when it came.
    @Published private(set) var scene: SceneReport?
    @Published private(set) var sceneTime: Date?
    @Published private(set) var driving = DrivingDetector()
    @Published private(set) var geminiRequests = 0
    @Published private(set) var geminiLatency: TimeInterval?
    /// Seconds of audio per request; one request per clip, so it's also the interval.
    @Published var geminiInterval: Double {
        didSet { UserDefaults.standard.set(geminiInterval, forKey: "gemini.interval") }
    }
    @Published var geminiModel: String {
        didSet { UserDefaults.standard.set(geminiModel, forKey: "gemini.model") }
    }
    /// 3 s is the default: an answer about every 3 s (Gemini needs ~1.3 s for a 3 s clip). Longer clips keep
    /// sentences whole and catch quiet background sounds more reliably.
    static let intervals: [Double] = [3, 6, 10, 15]

    // MARK: Live captions state

    struct CaptionLine: Identifiable, Equatable {
        let id = UUID()
        let time: Date
        let text: String
    }

    /// Finished caption lines, newest first (at most 40), and the line being spoken right now.
    @Published private(set) var captions: [CaptionLine] = []
    @Published private(set) var liveCaption = ""
    /// Language of the captions: "de-DE" or "en-US". Live results carry no confidence, so the language is chosen,
    /// not guessed. Gemini still transcribes any language.
    @Published var captionLocale: String {
        didSet {
            UserDefaults.standard.set(captionLocale, forKey: "captions.locale")
            if liveCaption.isEmpty == false { commitCaption() }
            captionRequest = -1
            // Recognition runs in one language at a time: restart it in the new one.
            listener.keywords.languages = [captionLocale]
            if microphone == .on { listener.keywords.start() }
        }
    }
    static let captionLocales = [("de-DE", "Deutsch"), ("en-US", "English")]

    private let listener = LiveListener()
    private let link = SensorPodLink()
    private let peers = PeerLink()
    private var podHistory: [(time: TimeInterval, levels: [Double])] = []
    private var fakeTimer: Timer?
    private let alarm = AlarmPlayer()
    private var fakeAlarmTimer: Timer?
    private var fakeAlarmUntil: TimeInterval = 0
    /// While the fake fire alarm runs, and a moment after, nothing real goes to the displays (no classifier readings,
    /// no Gemini answers, no captions): the microphone hears the alarm itself and would add "Siren" next to it.
    /// Only the pod's levels keep flowing, for the direction.
    private var realMutedSince: TimeInterval = 0
    private var realMutedUntil: TimeInterval = 0
    /// After the alarm stops: the classifier's 1 s window plus the Bluetooth speaker's delay.
    private static let realMutedTail: TimeInterval = 2
    /// How long one tap of "Fake fire alarm" plays and sends.
    static let fakeAlarmDuration: TimeInterval = 10
    private var started = false
    private let minimumStrength = Fusion().podMinimumStrength
    private let clips = AudioClipBuffer()
    private let gemini = GeminiScene()
    private var geminiKey = SensorKeychain.load()
    private var geminiTimer: Timer?
    private var geminiBusy = false
    private var geminiNext: TimeInterval = 0
    private var geminiPausedUntil: TimeInterval = 0
    private var geminiKeyRefused = false
    private var captionRequest = -1
    /// Words of the current request already turned into finished lines.
    private var captionCommitted = 0
    private var captionWordCount = 0
    private var captionUpdated: TimeInterval = 0
    /// Caption lines since the last Gemini answer; sent with it to the displays (words without Gemini tokens).
    private var captionsForDisplays: [String] = []
    /// What the speech recognition reports (language, on-device or not, last error).
    @Published private(set) var captionEngine = ""
    /// A pause this long between words ends a caption line.
    private static let captionGap: TimeInterval = 1.2

    init() {
        let defaults = UserDefaults.standard
        let interval = defaults.double(forKey: "gemini.interval")
        geminiInterval = Self.intervals.contains(interval) ? interval : 3
        geminiModel = defaults.string(forKey: "gemini.model").flatMap { GeminiScene.models.contains($0) ? $0 : nil } ?? GeminiScene.defaultModel
        let german = Locale.current.language.languageCode?.identifier == "de"
        captionLocale = defaults.string(forKey: "captions.locale").flatMap { id in Self.captionLocales.contains { $0.0 == id } ? id : nil }
            ?? (german ? "de-DE" : "en-US")
    }

    /// Name the display shows for this phone.
    static let name = "Sensor box"

    func start() {
        guard !started else { return }
        started = true
        UIApplication.shared.isIdleTimerDisabled = true

        peers.onChange = { [weak self] in
            guard let self else { return }
            let connected = self.peers.isConnected
            let names = self.peers.hubNames
            self.displaySynced = self.peers.clockSynced
            guard connected != self.displayConnected || names != self.displayNames else { return }
            let added = names.filter { !self.displayNames.contains($0) }, removed = self.displayNames.filter { !names.contains($0) }
            self.displayConnected = connected
            self.displayNames = names
            for n in added { Self.log("Display: sending to \(n)") }
            for n in removed { Self.log("Display: \(n) gone") }
            if names.isEmpty && !connected { Self.log("Display: none connected") }
        }
        // The display's Calibrate / Reset buttons reach the pod through this phone.
        peers.onPodCommand = { [weak self] raw in
            guard let cmd = PodCommand(rawValue: raw) else { return }
            self?.link.send(cmd)
        }
        peers.start(role: .ear)

        let args = ProcessInfo.processInfo.arguments
        link.useFake = args.contains("-fakeSensorPod")
        link.onStateChange = { [weak self] state in
            self?.podState = state
            Self.log("Sensor pod: \(state.title)")
        }
        link.onPacket = { [weak self] in self?.handle($0) }
        link.start()

        if args.contains("-fakePodSiren") {
            // Simulator: a siren twice a second instead of the microphone.
            microphone = .on
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                self?.handle(LiveListener.Reading(detections: [.siren: 0.85], level: -28, noiseFloor: -48, pan: nil))
            }
            RunLoop.main.add(timer, forMode: .common)
            fakeTimer = timer
        } else {
            startMicrophone()
        }
        startGemini()
        let captionTimer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.captionTick() }
        RunLoop.main.add(captionTimer, forMode: .common)
        // Keep the display's clock sync fresh in the UI.
        let sync = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.displaySynced != self.peers.clockSynced { self.displaySynced = self.peers.clockSynced }
        }
        RunLoop.main.add(sync, forMode: .common)
    }

    func calibratePod() { link.send(.calibrate) }

    // MARK: Fake fire alarm (demo button)

    /// Plays a building's fire alarm on the iPhone's audio output (a paired Bluetooth speaker) for 10 s and tells
    /// every display (Mac 2's HeadsUp, Mac 1) about it: a classifier-style reading with the kind `fireAlarm` twice a
    /// second, and once a scene sound "Fire alarm" with the same kind. `fireAlarm` isn't one of the app's `SoundKind`s
    /// (that file is shared and frozen): Mac 1 knows it and shows a red "Fire alarm" edge light from the pod's
    /// direction; the HeadsUp app ignores the reading and shows the scene sound as the text "Fire alarm".
    /// Put the speaker on the side the alarm should come from.
    /// A second tap stops it.
    func toggleFakeAlarm() {
        if fakeAlarmLeft > 0 { stopFakeAlarm(); return }
        fakeAlarmProblem = alarm.play(microphoneRunning: microphone == .on && fakeTimer == nil)
        fakeAlarmUntil = PeerLink.now + Self.fakeAlarmDuration
        realMutedSince = PeerLink.now
        realMutedUntil = .infinity
        fakeAlarmLeft = Int(Self.fakeAlarmDuration)
        Self.log("Fake fire alarm: on for \(Int(Self.fakeAlarmDuration)) s, playing on \(AlarmPlayer.outputName)\(fakeAlarmProblem.map { " (sound failed: \($0))" } ?? "")")
        sendFakeAlarm()
        if peers.clockSynced {
            let sound = EarScene.Sound(label: "Fire alarm", category: "siren_alarm", loudness: "loud", kind: Self.fireAlarmKind)
            peers.send(scene: EarScene(deviceID: DeviceIdentity.id, name: Self.name, hubTime: peers.hubTime, clip: Self.fakeAlarmDuration,
                                       sounds: [sound], transcript: "", language: "", driving: driving.isDriving,
                                       summary: "A fire alarm is ringing"))
        }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard PeerLink.now < self.fakeAlarmUntil else { self.stopFakeAlarm(); return }
            self.fakeAlarmLeft = Int((self.fakeAlarmUntil - PeerLink.now).rounded(.up))
            self.sendFakeAlarm()
        }
        RunLoop.main.add(timer, forMode: .common)
        fakeAlarmTimer = timer
    }

    private func stopFakeAlarm() {
        fakeAlarmTimer?.invalidate()
        fakeAlarmTimer = nil
        alarm.stop()
        fakeAlarmLeft = 0
        fakeAlarmUntil = 0
        realMutedUntil = PeerLink.now + Self.realMutedTail
        Self.log("Fake fire alarm: off")
    }

    /// Real sounds are held back from the displays right now (see `realMutedUntil`).
    private var realMuted: Bool { PeerLink.now < realMutedUntil }

    /// A Gemini clip that covers any part of the fake alarm (or its tail) would report the alarm as a siren.
    private func clipOverlapsFakeAlarm(endingAt end: TimeInterval) -> Bool {
        realMutedUntil > 0 && end >= realMutedSince && end - geminiInterval <= realMutedUntil
    }

    /// Raw kind of the fake fire alarm on the wire (Mac 1's `SceneKind.fireAlarm`).
    static let fireAlarmKind = "fireAlarm"

    /// A classifier-style reading: fire alarm, 28 dB above the background (well over the displays' 8 dB gate).
    private func sendFakeAlarm() {
        guard peers.clockSynced else { return }
        peers.send(EarReading(deviceID: DeviceIdentity.id, name: Self.name, position: .center, hubTime: peers.hubTime,
                              detections: [Self.fireAlarmKind: 0.9], level: -22, floor: -50))
    }
    func resetPodCalibration() { link.send(.resetCalibration) }

    // MARK: Microphone

    private func startMicrophone() {
        listener.onReading = { [weak self] in self?.handle($0) }
        // Called on the listener's analysis queue; the clip buffer has its own lock.
        listener.onAudio = { [clips] in clips.append($0) }
        // Live captions from the speech recognition that also spots "Help!" (called on its own queue). One language
        // at a time (two recognizers at once don't run reliably), on the iPhone if it has the model, else Apple's service.
        listener.keywords.languages = [captionLocale]
        listener.keywords.allowServer = true
        listener.keywords.onTranscription = { [weak self] locale, words, request in
            DispatchQueue.main.async { self?.handleTranscription(locale: locale, words: words, request: request) }
        }
        listener.onRestart = { [weak self] result in
            switch result {
            case .success: self?.microphone = .on
            case .failure(let error): self?.microphone = .failed(error.localizedDescription)
            }
        }
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            do {
                try listener.start(stereo: false)
                microphone = .on
            } catch {
                microphone = .failed(error.localizedDescription)
            }
        case .undetermined:
            AVAudioApplication.requestRecordPermission { granted in
                DispatchQueue.main.async {
                    if granted { self.startMicrophone() } else { self.microphone = .denied }
                }
            }
        default:
            microphone = .denied
        }
    }

    private func handle(_ r: LiveListener.Reading) {
        heard = r.detections.sorted { $0.value > $1.value }.map { Heard(kind: $0.key, confidence: $0.value) }
        loudness = max(0, r.level - r.noiseFloor)

        // While the fake fire alarm runs (and shortly after), its readings replace the microphone's.
        if peers.clockSynced && !realMuted {
            peers.send(EarReading(deviceID: DeviceIdentity.id, name: Self.name, position: .center, hubTime: peers.hubTime,
                                  detections: Dictionary(uniqueKeysWithValues: r.detections.map { ($0.key.rawValue, $0.value) }),
                                  level: r.level, floor: r.noiseFloor))
        }
        if !heard.isEmpty { Self.log(describe()) }
    }

    // MARK: Sensor pod

    private func handle(_ packet: PodPacket) {
        let now = PeerLink.now
        podFlags = packet.flags
        // Direction from the last second, the same span the classifier judges.
        podHistory.append((now, packet.prominence))
        podHistory.removeAll { now - $0.time > 1 }
        let mean = (0..<3).map { i in podHistory.map { $0.levels[i] }.reduce(0, +) / Double(podHistory.count) }
        let (dir, strength) = Fusion.podDirection(mean, minimumStrength: minimumStrength)
        pod = PodLevels(left: packet.prominence[PodSensor.left.rawValue], right: packet.prominence[PodSensor.right.rawValue],
                        rear: packet.prominence[PodSensor.rear.rawValue],
                        bearing: dir.map { (atan2($0.x, $0.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) },
                        strength: strength, time: now)

        guard peers.clockSynced else { return }
        peers.send(pod: PodRelay(deviceID: DeviceIdentity.id, name: Self.name, hubTime: peers.hubTime, packet: packet.encoded()))
    }

    // MARK: Live captions

    /// Permission problems for the captions (the recognition's own state is in `captionEngine`).
    var captionsStatus: String? {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .denied, .restricted: return "Speech recognition is off: allow it in Settings › HeadsUp Sensor"
        case .notDetermined: return "Waiting for speech recognition permission"
        default: return nil
        }
    }

    private func handleTranscription(locale: String, words: [KeywordSpotter.Word], request: Int) {
        guard locale == captionLocale else { return }
        if request != captionRequest {
            // A new recognition request starts with an empty transcription: finish the old line first.
            commitCaption()
            captionRequest = request
            captionCommitted = 0
        }
        captionWordCount = words.count
        captionUpdated = PeerLink.now
        guard captionCommitted < words.count else { liveCaption = ""; return }
        // Split the words not yet committed at pauses; every group but the last is a finished line.
        var groups: [[KeywordSpotter.Word]] = [[]]
        for (i, w) in words[captionCommitted...].enumerated() {
            if i > 0, let prev = groups.last?.last, w.start - prev.end > Self.captionGap { groups.append([]) }
            groups[groups.count - 1].append(w)
        }
        for group in groups.dropLast() {
            addCaption(group.map(\.text).joined(separator: " "))
            captionCommitted += group.count
        }
        liveCaption = groups.last?.map(\.text).joined(separator: " ") ?? ""
    }

    /// A line also ends after 2.5 s without new words. Also keeps the recognition status on screen and in the console.
    private func captionTick() {
        let engine = listener.keywords.status
        if engine != captionEngine {
            captionEngine = engine
            Self.log(engine, tag: "Caption")
        }
        guard !liveCaption.isEmpty, PeerLink.now - captionUpdated > 2.5 else { return }
        commitCaption()
    }

    private func commitCaption() {
        guard !liveCaption.isEmpty else { return }
        addCaption(liveCaption)
        liveCaption = ""
        captionCommitted = captionWordCount
    }

    private func addCaption(_ text: String) {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        captions.insert(CaptionLine(time: Date(), text: line), at: 0)
        // Words heard during the fake fire alarm stay on this screen only.
        if !realMuted { captionsForDisplays.append(line) }
        if captionsForDisplays.count > 6 { captionsForDisplays.removeFirst(captionsForDisplays.count - 6) }
        if captions.count > 40 { captions.removeLast(captions.count - 40) }
        Self.log("(\(captionLocale)) \(line)", tag: "Caption")
    }

    // MARK: Gemini

    /// Saves a pasted or typed key (copy it on the Mac; Universal Clipboard brings it to the iPhone) and checks it.
    func saveGeminiKey(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 20, !text.contains(" ") else {
            geminiStatus = "That doesn't look like an API key"
            return
        }
        guard SensorKeychain.save(text) else {
            geminiStatus = "Couldn't store the key in the Keychain"
            return
        }
        geminiKey = text
        geminiKeySet = true
        geminiKeyRefused = false
        checkGeminiKey()
    }

    func removeGeminiKey() {
        SensorKeychain.delete()
        geminiKey = nil
        geminiKeySet = false
        geminiStatus = "Off: no Gemini key"
        Self.log("Gemini: key removed")
    }

    func checkGeminiKey() {
        guard let key = geminiKey else { return }
        geminiStatus = "Checking the key…"
        let model = geminiModel
        Task { [gemini] in
            let result = await gemini.check(key: key, model: model)
            DispatchQueue.main.async {
                switch result {
                case .success:
                    self.geminiKeyRefused = false
                    self.geminiStatus = "Key works"
                    Self.log("Gemini: key works (\(model))")
                case .failure(let error):
                    self.geminiKeyRefused = error.isKeyProblem
                    self.geminiStatus = error.isKeyProblem ? "Key refused: \(error.localizedDescription)" : "Check failed: \(error.localizedDescription)"
                    Self.log("Gemini: \(self.geminiStatus)")
                }
            }
        }
    }

    private func startGemini() {
        geminiStatus = geminiKey == nil ? "Off: no Gemini key" : "Starting…"
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.geminiTick() }
        RunLoop.main.add(timer, forMode: .common)
        geminiTimer = timer
    }

    /// One clip per interval, never two requests at once; a minute's pause after a rate limit.
    private func geminiTick() {
        let now = PeerLink.now
        guard let key = geminiKey, !geminiKeyRefused, !geminiBusy, now >= geminiNext, now >= geminiPausedUntil else { return }
        guard microphone == .on, let clip = clips.last(geminiInterval) else {
            if microphone != .on { geminiStatus = "Waiting for the microphone" }
            return
        }
        geminiBusy = true
        geminiNext = now + geminiInterval
        let started = now, model = geminiModel, previous = scene?.summary
        Task { [gemini] in
            do {
                let report = try await gemini.analyze(samples: clip.samples, sampleRate: clip.sampleRate, previous: previous, key: key, model: model)
                DispatchQueue.main.async { self.handle(report, latency: PeerLink.now - started, clipEnd: started) }
            } catch {
                let failure = error as? GeminiScene.Failure ?? .network(error.localizedDescription)
                DispatchQueue.main.async { self.handle(failure) }
            }
        }
    }

    private func handle(_ report: SceneReport, latency: TimeInterval, clipEnd: TimeInterval) {
        geminiBusy = false
        geminiRequests += 1
        geminiLatency = latency
        scene = report
        sceneTime = Date()
        geminiStatus = "Listening: a \(Int(geminiInterval)) s clip every \(Int(geminiInterval)) s"
        let wasDriving = driving.isDriving
        driving.add(engine: report.engineOrRoadNoise, at: PeerLink.now)
        if driving.isDriving != wasDriving { Self.log(driving.isDriving ? "Driving: started" : "Driving: stopped") }
        Self.log(describe(report, latency: latency), tag: "Gemini")
        // Nothing real while the fake fire alarm runs: drop answers that arrive meanwhile or heard the alarm.
        if realMuted || clipOverlapsFakeAlarm(endingAt: clipEnd) {
            Self.log("Gemini: not sent (fake fire alarm)", tag: "Gemini")
            return
        }
        // The display shows Gemini's sounds too (labels and text only, never audio).
        if peers.clockSynced {
            let sounds = report.sounds.map {
                EarScene.Sound(label: $0.label, category: $0.category, loudness: $0.loudness,
                               kind: SoundKind(rawValue: $0.kind)?.rawValue)
            }
            // Words come from the live captions since the last answer (Gemini doesn't transcribe).
            let words = captionsForDisplays.joined(separator: " ")
            captionsForDisplays = []
            let language = Self.captionLocales.first { $0.0 == captionLocale }.map { $0.0.hasPrefix("de") ? "German" : "English" } ?? ""
            peers.send(scene: EarScene(deviceID: DeviceIdentity.id, name: Self.name, hubTime: peers.hubTime, clip: geminiInterval,
                                       sounds: sounds, transcript: words, language: words.isEmpty ? "" : language,
                                       driving: driving.isDriving, summary: report.summary))
        }
    }

    private func handle(_ failure: GeminiScene.Failure) {
        geminiBusy = false
        if failure.isKeyProblem {
            geminiKeyRefused = true
            geminiStatus = "Key refused: \(failure.localizedDescription)"
        } else if failure.isRateLimit {
            geminiPausedUntil = PeerLink.now + 60
            geminiStatus = "Rate limit reached: pausing for a minute"
        } else {
            geminiStatus = "Error: \(failure.localizedDescription)"
        }
        Self.log(geminiStatus, tag: "Gemini")
    }

    /// "Driving 3:12" or "Not driving (engine in 40 % of the last 1:20)".
    var drivingText: String {
        let now = PeerLink.now
        if let since = driving.since { return "Driving · \(Self.minutes(now - since))" }
        guard scene != nil else { return "Not driving" }
        return "Not driving (engine in \(Int((driving.engineShare * 100).rounded())) % of the last \(Self.minutes(driving.covered(now: now))))"
    }

    static func minutes(_ t: TimeInterval) -> String {
        let s = max(0, Int(t.rounded()))
        return "\(s / 60):\(String(format: "%02d", s % 60))"
    }

    private func describe(_ r: SceneReport, latency: TimeInterval) -> String {
        let sounds = r.sounds.map { "\($0.label) (\($0.loudness), \($0.distance))" }.joined(separator: ", ")
        var line = sounds.isEmpty ? "Quiet" : sounds
        line += " · engine \(r.engineOrRoadNoise ? "yes" : "no") · \(drivingText)"
        if let b = pod?.bearing { line += " · pod \(Int(b.rounded()))° \(Direction.sector(b))" }
        line += " · \(String(format: "%.1f", latency)) s"
        return line
    }

    // MARK: Text

    /// "Siren 85 % · 18 dB above background · 270° Left (pod, solid) · pod L 14 R 3 Rear 8 dB"
    func describe() -> String {
        let what = heard.map { "\($0.kind.label) \(Int(($0.confidence * 100).rounded())) %" }.joined(separator: ", ")
        var line = "\(what.isEmpty ? "Nothing important" : what) · \(Int(loudness.rounded())) dB above background"
        if let p = pod {
            if let b = p.bearing {
                line += " · \(Int(b.rounded()))° \(Direction.sector(b)) (pod, \(p.strength >= Fusion.podSolidStrength ? "solid" : "weak"))"
            } else {
                line += " · no direction (pod levels too similar)"
            }
            line += " · pod L \(Int(p.left.rounded())) R \(Int(p.right.rounded())) Rear \(Int(p.rear.rounded())) dB"
        } else {
            line += " · no pod"
        }
        return line
    }

    /// One line on the console (`xcrun devicectl device process launch --console …` or Xcode) and in the system log.
    private static func log(_ text: String, tag: String = "Sensor") {
        print("[\(tag) \(clock.string(from: Date()))] \(text)")
        fflush(stdout)
        logger.notice("\(text, privacy: .public)")
    }

    private static let logger = Logger(subsystem: "de.hackatum.carpilot.sensor", category: "sensor")
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

/// All state is read and written on the main queue; background work (Gemini requests) hands its results back there.
extension SensorBox: @unchecked Sendable {}

import AVFoundation
import SoundAnalysis
import UIKit

/// Listens to the iPhone microphone, recognises sounds with Apple's on-device classifier and measures how loud they are.
///
/// Direction: when the iPhone supports stereo capture from its built-in microphones, the level difference between the
/// left and right channel gives a rough left/right estimate. It cannot tell front from back, so live sounds with a
/// direction are placed in front of the car and labelled as approximate.
final class LiveListener: NSObject {
    struct Reading {
        /// Recognised sounds with the classifier's confidence (0...1).
        let detections: [SoundKind: Double]
        /// Level over the last second, dBFS.
        let level: Double
        /// Slowly tracked background noise level, dBFS.
        let noiseFloor: Double
        /// -1 (left) to 1 (right). Nil without stereo.
        let pan: Double?
    }

    enum Failure: LocalizedError {
        case noInput
        var errorDescription: String? { "No microphone input is available." }
    }

    /// Called on the main queue for every classifier window (about twice a second).
    var onReading: ((Reading) -> Void)?
    /// Called on the main queue when the audio route changed and listening restarted (or could not).
    var onRestart: ((Result<Bool, Error>) -> Void)?
    /// Every mono microphone buffer, called on the analysis queue (not the main queue). Set it before `start`.
    /// The HeadsUp Sensor app keeps the last seconds of audio for Gemini.
    var onAudio: ((AVAudioPCMBuffer) -> Void)?

    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "carpilot.sound-analysis", qos: .userInitiated)
    private var analyzer: SNAudioStreamAnalyzer?
    private var framePosition: AVAudioFramePosition = 0
    private let meter = Meter()
    /// Spots "Help!" / "Hilfe!" in the same microphone audio (on-device speech recognition).
    let keywords = KeywordSpotter()
    private(set) var isRunning = false
    private(set) var isStereo = false
    private var wantsStereo = true
    private var observers: [NSObjectProtocol] = []
    /// One band-pass per input channel, for the loudness meter only (the classifier gets the full sound).
    private var bandFilters: [BandPass] = []

    // MARK: Start / stop

    /// Starts listening. Returns whether stereo direction is available. Call on the main queue.
    @discardableResult
    func start(stereo: Bool) throws -> Bool {
        if isRunning { stop() }
        wantsStereo = stereo

        let session = AVAudioSession.sharedInstance()
        // Mix with other audio so music or navigation prompts in the car keep playing.
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .allowBluetoothA2DP, .defaultToSpeaker])
        try session.setActive(true)
        configureInput(session, stereo: stereo)

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1) else { throw Failure.noInput }
        isStereo = stereo && format.channelCount >= 2

        let analyzer = SNAudioStreamAnalyzer(format: mono)
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = Self.windowDuration(for: request, preferred: 1.0)
        request.overlapFactor = 0.5
        try analyzer.add(request, withObserver: self)
        // [watch branch] Our own Create ML chime model, only when it is bundled. See ChimeClassifier.swift.
        if let chime = ChimeClassifier.makeRequest() { try? analyzer.add(chime, withObserver: self) }
        self.analyzer = analyzer
        framePosition = 0
        meter.reset(stereo: isStereo, sampleRate: format.sampleRate)

        let stereoNow = isStereo
        // Loudness is measured between 300 and 3000 Hz: horns, sirens and beeps are there, while most engine, tyre
        // and road rumble is below. Measured on a real drive, this lifts a horn far more clearly above the background.
        bandFilters = (0..<Int(format.channelCount)).map { _ in BandPass(sampleRate: format.sampleRate) }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self, let monoBuffer = Self.downmix(buffer, to: mono) else { return }
            let power = self.bandPower(buffer, stereo: stereoNow)
            self.keywords.append(buffer)
            self.queue.async {
                self.meter.add(power, frames: Int(monoBuffer.frameLength))
                analyzer.analyze(monoBuffer, atAudioFramePosition: self.framePosition)
                self.framePosition += AVAudioFramePosition(monoBuffer.frameLength)
                self.onAudio?(monoBuffer)
            }
        }
        engine.prepare()
        try engine.start()
        isRunning = true
        KeywordSpotter.requestPermission { [weak self] granted in
            guard granted, let self, self.isRunning else { return }
            self.keywords.start()
        }
        observeSession()
        return isStereo
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard isRunning else { return }
        keywords.stop()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        let analyzer = self.analyzer
        queue.async { analyzer?.completeAnalysis() }
        self.analyzer = nil
        isRunning = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: Session handling

    /// Connecting CarPlay, a phone call or Siri changes the audio route; restart so listening carries on.
    private func observeSession() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.restart()
        })
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
            self?.restart()
        })
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            self?.restart()
        })
    }

    private func restart() {
        guard isRunning else { return }
        stop()
        do { onRestart?(.success(try start(stereo: wantsStereo))) } catch { onRestart?(.failure(error)) }
    }

    /// Prefers the iPhone's own microphones (not the car's hands-free mic) and, when asked, stereo capture
    /// aligned with how the phone is held, so left and right match the driver's view.
    private func configureInput(_ session: AVAudioSession, stereo: Bool) {
        guard let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else { return }
        try? session.setPreferredInput(mic)
        guard stereo else { return }
        guard let source = mic.dataSources?.first(where: { $0.supportedPolarPatterns?.contains(.stereo) == true }) else { return }
        do {
            try source.setPreferredPolarPattern(.stereo)
            try mic.setPreferredDataSource(source)
            try session.setPreferredInputNumberOfChannels(2)
            try session.setPreferredInputOrientation(Self.stereoOrientation())
        } catch {
            // Stereo is a bonus. Mono still recognises sounds.
        }
    }

    private static func stereoOrientation() -> AVAudioSession.StereoOrientation {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        switch scene?.interfaceOrientation {
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        case .portraitUpsideDown: return .portraitUpsideDown
        default: return .portrait
        }
    }

    private static func windowDuration(for request: SNClassifySoundRequest, preferred: Double) -> CMTime {
        switch request.windowDurationConstraint {
        case .durationRange(let r):
            let s = clamp(preferred, r.start.seconds, r.end.seconds)
            return CMTime(seconds: s, preferredTimescale: 48_000)
        case .enumeratedDurations(let options):
            let best = options.min { a, b in abs(a.seconds - preferred) < abs(b.seconds - preferred) }
            return best ?? request.windowDuration
        @unknown default:
            return request.windowDuration
        }
    }

    // MARK: Buffers

    private static func downmix(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let src = buffer.floatChannelData,
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
              let dst = out.floatChannelData?[0] else { return nil }
        let n = Int(buffer.frameLength), channels = Int(buffer.format.channelCount)
        out.frameLength = buffer.frameLength
        let scale = 1 / Float(channels)
        for i in 0..<n {
            var s: Float = 0
            for c in 0..<channels { s += src[c][i] }
            dst[i] = s * scale
        }
        return out
    }

    /// Mean square between 300 and 3000 Hz of all channels, and of the left and right channel when stereo.
    /// Called only from the microphone tap, which owns `bandFilters`.
    private func bandPower(_ buffer: AVAudioPCMBuffer, stereo: Bool) -> Meter.Power {
        guard let src = buffer.floatChannelData else { return .init(all: 0, left: 0, right: 0) }
        let n = Int(buffer.frameLength), channels = min(Int(buffer.format.channelCount), bandFilters.count)
        guard n > 0, channels > 0 else { return .init(all: 0, left: 0, right: 0) }
        var sums = [Double](repeating: 0, count: channels)
        for c in 0..<channels {
            var s: Double = 0
            let p = src[c], filter = bandFilters[c]
            for i in 0..<n { let v = filter.process(Double(p[i])); s += v * v }
            sums[c] = s / Double(n)
        }
        let all = sums.reduce(0, +) / Double(channels)
        return stereo && channels >= 2 ? .init(all: all, left: sums[0], right: sums[1]) : .init(all: all, left: all, right: all)
    }
}

extension LiveListener: SNResultsObserving {
    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        var detections: [SoundKind: Double] = [:]
        for c in result.classifications {
            guard let kind = SoundKind.byClassifierLabel[c.identifier], c.confidence >= kind.minConfidence else { continue }
            detections[kind] = max(detections[kind] ?? 0, c.confidence)
        }
        // A call for help heard by the speech recogniser in the last 1.5 s counts like a recognised sound.
        if keywords.heard(within: 1.5) { detections[.help] = max(detections[.help] ?? 0, 0.9) }
        let m = meter.snapshot()
        let reading = Reading(detections: detections, level: m.level, noiseFloor: m.floor, pan: m.pan)
        DispatchQueue.main.async { [weak self] in self?.onReading?(reading) }
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {
        DispatchQueue.main.async { [weak self] in self?.onRestart?(.failure(error)) }
    }
}

/// Level, background noise and left/right balance over the last second. Used from the analysis queue only.
private final class Meter {
    struct Power { let all: Double; let left: Double; let right: Double }
    struct Snapshot { let level: Double; let floor: Double; let pan: Double? }

    private var recent: [(power: Power, frames: Int)] = []
    private var framesPerWindow = 48_000
    private var floor: Double?
    private var stereo = false

    func reset(stereo: Bool, sampleRate: Double) {
        recent = []
        floor = nil
        self.stereo = stereo
        framesPerWindow = Int(sampleRate)
    }

    func add(_ p: Power, frames: Int) {
        recent.append((p, frames))
        var total = recent.reduce(0) { $0 + $1.frames }
        while total - (recent.first?.frames ?? 0) >= framesPerWindow, recent.count > 1 {
            total -= recent.removeFirst().frames
        }
        // Background noise: follows quiet moments right away and rises slowly (about 0.4 dB per second).
        let db = Self.db(p.all)
        let seconds = Double(frames) / Double(max(framesPerWindow, 1))
        if let f = floor { floor = db < f ? db : f + 0.4 * seconds } else { floor = db }
    }

    func snapshot() -> Snapshot {
        let total = Double(max(recent.reduce(0) { $0 + $1.frames }, 1))
        var all = 0.0, l = 0.0, r = 0.0
        for (p, f) in recent {
            let w = Double(f) / total
            all += p.all * w; l += p.left * w; r += p.right * w
        }
        var pan: Double?
        if stereo, l + r > 1e-12 {
            let al = l.squareRoot(), ar = r.squareRoot()
            // The microphones sit a few centimetres apart, so level differences are small: amplify them.
            pan = clamp((ar - al) / (ar + al) * 3, -1, 1)
        }
        let level = Self.db(all)
        return Snapshot(level: level, floor: floor ?? level, pan: pan)
    }

    private static func db(_ meanSquare: Double) -> Double { 10 * log10(max(meanSquare, 1e-12)) }
}

/// 300–3000 Hz band-pass: a 2nd-order high-pass at 300 Hz followed by a 2nd-order low-pass at 3000 Hz (RBJ biquads).
private final class BandPass {
    private var hp: Biquad, lp: Biquad
    init(sampleRate: Double) {
        hp = Biquad(highPass: true, frequency: 300, sampleRate: sampleRate)
        lp = Biquad(highPass: false, frequency: 3000, sampleRate: sampleRate)
    }
    func process(_ x: Double) -> Double { lp.process(hp.process(x)) }

    private struct Biquad {
        var b0 = 0.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        init(highPass: Bool, frequency: Double, sampleRate: Double) {
            let w = 2 * Double.pi * frequency / sampleRate, cosw = cos(w), alpha = sin(w) / (2 * 0.7071)
            let a0 = 1 + alpha
            if highPass {
                b0 = (1 + cosw) / 2 / a0; b1 = -(1 + cosw) / a0; b2 = b0
            } else {
                b0 = (1 - cosw) / 2 / a0; b1 = (1 - cosw) / a0; b2 = b0
            }
            a1 = -2 * cosw / a0; a2 = (1 - alpha) / a0
        }
        mutating func process(_ x: Double) -> Double {
            let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return y
        }
    }
}

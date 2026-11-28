import AVFoundation
import CoreAudio
import SoundAnalysis

/// An audio input the user can pick: the built-in microphone, a USB microphone array, an audio interface.
struct AudioInputDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let channels: Int
}

enum AudioDevices {
    static func inputDevices() -> [AudioInputDevice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            let channels = inputChannels(id)
            guard channels > 0 else { return nil }
            return AudioInputDevice(id: id, uid: string(id, kAudioDevicePropertyDeviceUID) ?? "\(id)",
                                    name: string(id, kAudioObjectPropertyName) ?? "Input \(id)", channels: channels)
        }
    }

    static func defaultInputID() -> AudioDeviceID? { defaultDevice(kAudioHardwarePropertyDefaultInputDevice) }

    /// True while any app is playing sound through the default output (a video, music, a call).
    /// Passed to Gemini, because sounds from the Mac's own speakers are usually not worth an alert.
    static func isOutputPlaying() -> Bool {
        guard let id = defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return false }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }

    private static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    private static func inputChannels(_ id: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

/// Listens to the chosen input continuously. On its own queue it:
/// - measures the level and tracks the background noise,
/// - runs Apple's on-device sound classifier (cheap, private, no network),
/// - keeps the last few seconds of audio, so a short clip can be sent to Gemini when something interesting happens,
/// - feeds a microphone array's channels to the direction estimator.
/// Callbacks arrive on the main queue.
final class AudioListener: NSObject {
    struct Status: Equatable {
        var deviceName = ""
        var channels = 0
        var sampleRate = 0.0
        var running = false
        var error: String?
    }

    /// Classifier labels with their confidence, about twice a second.
    var onClassification: (([String: Double]) -> Void)?
    /// Level and background noise in dBFS, about ten times a second.
    var onLevel: ((_ level: Double, _ floor: Double) -> Void)?
    /// Direction from the microphone array, while something loud enough is heard.
    var onArrayEstimate: ((ArrayDirectionEstimator.Estimate?) -> Void)?
    var onStatus: ((Status) -> Void)?
    /// A fire, CO, beeping or low-battery rhythm (see AlarmPatternDetector).
    var onAlarmPattern: ((AlarmPatternDetector.Event) -> Void)?

    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "headsup.audio", qos: .userInitiated)
    private var analyzer: SNAudioStreamAnalyzer?
    private var alarmDetector: AlarmPatternDetector?
    private var framePosition: AVAudioFramePosition = 0
    private var monoFormat: AVAudioFormat?
    private var ring: [Float] = []
    private var ringCapacity = 0
    private var sampleRate = 48000.0
    private var level = -90.0
    private var floor = -60.0
    private var floorStarted = false
    private var estimator: ArrayDirectionEstimator?
    private var geometry: MicGeometry?
    private var lastEstimateSent: ArrayDirectionEstimator.Estimate?
    private var configObserver: NSObjectProtocol?
    private var wantedUID: String?

    // MARK: Start and stop

    /// Starts listening on the device with this UID (nil = the system's default input).
    /// `geometry` is used for direction only when the device has enough channels for it.
    func start(deviceUID: String?, geometry: MicGeometry?) {
        stop()
        wantedUID = deviceUID
        let devices = AudioDevices.inputDevices()
        let device = devices.first { $0.uid == deviceUID } ?? devices.first { $0.id == AudioDevices.defaultInputID() }
        var status = Status(deviceName: device?.name ?? "Default input")

        let input = engine.inputNode
        if let device, deviceUID != nil, var id = Optional(device.id), let unit = input.audioUnit {
            let err = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                           &id, UInt32(MemoryLayout<AudioDeviceID>.size))
            if err != noErr { status.error = "Could not open \(device.name) (\(err))" }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            status.error = "No microphone input"
            report(status)
            return
        }
        sampleRate = format.sampleRate
        status.channels = Int(format.channelCount)
        status.sampleRate = format.sampleRate

        queue.sync {
            self.monoFormat = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1)
            self.ringCapacity = Int(format.sampleRate * 6)
            self.ring = []
            self.ring.reserveCapacity(self.ringCapacity + 8192)
            self.framePosition = 0
            self.floorStarted = false
            self.setUpAnalyzer()
            self.geometry = nil
            self.estimator = nil
            if let geometry, geometry.neededChannels <= Int(format.channelCount) {
                self.geometry = geometry
                self.estimator = ArrayDirectionEstimator(geometry: geometry, sampleRate: format.sampleRate)
            }
        }

        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self, let data = buffer.floatChannelData else { return }
            let n = Int(buffer.frameLength), channels = Int(buffer.format.channelCount)
            // Copy out of the tap's buffer; it is reused after this block returns.
            let copy = (0..<channels).map { Array(UnsafeBufferPointer(start: data[$0], count: n)) }
            self.queue.async { self.process(copy) }
        }
        do {
            engine.prepare()
            try engine.start()
            status.running = true
        } catch {
            input.removeTap(onBus: 0)
            status.error = "Microphone could not start: \(error.localizedDescription)"
        }
        report(status)

        // The input device changed (unplugged, new default): start again with the same choice.
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self else { return }
            let geometry = self.queue.sync { self.geometry }
            self.start(deviceUID: self.wantedUID, geometry: geometry)
        }
    }

    func stop() {
        fileTimer?.cancel()
        fileTimer = nil
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        queue.sync {
            self.analyzer = nil
            self.alarmDetector = nil
            self.estimator = nil
        }
        report(Status(running: false))
    }

    private var fileTimer: DispatchSourceTimer?

    /// Plays an audio file through the same processing instead of the microphone, in real time: for testing and
    /// demos without a microphone (launch with `--listen-file <path>`). Multi-channel files exercise the array.
    func startFile(url: URL, geometry: MicGeometry?) {
        stop()
        var status = Status(deviceName: "File: \(url.lastPathComponent)")
        guard let file = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil, let data = buffer.floatChannelData else {
            status.error = "Could not read \(url.path)"
            report(status)
            return
        }
        let sr = file.processingFormat.sampleRate, channels = Int(buffer.format.channelCount), n = Int(buffer.frameLength)
        // Two seconds of quiet first, so the background level settles before the sound starts.
        let lead = Int(sr * 2)
        var samples = (0..<channels).map { c -> [Float] in
            (0..<lead).map { _ in Float.random(in: -0.001...0.001) } + Array(UnsafeBufferPointer(start: data[c], count: n))
        }
        for c in samples.indices { samples[c] += (0..<Int(sr * 3)).map { _ in Float.random(in: -0.001...0.001) } }
        sampleRate = sr
        status.channels = channels
        status.sampleRate = sr
        status.running = true
        queue.sync {
            self.monoFormat = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1)
            self.ringCapacity = Int(sr * 6)
            self.ring = []
            self.framePosition = 0
            self.floorStarted = false
            self.setUpAnalyzer()
            if let geometry, geometry.neededChannels <= channels {
                self.geometry = geometry
                self.estimator = ArrayDirectionEstimator(geometry: geometry, sampleRate: sr)
            }
        }
        report(status)
        var offset = 0
        let chunk = 4096
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: Double(chunk) / sr)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard offset + chunk <= samples[0].count else { self.fileTimer?.cancel(); return }
            self.process(samples.map { Array($0[offset..<(offset + chunk)]) })
            offset += chunk
        }
        fileTimer = timer
        timer.resume()
    }

    /// Changes the array layout without restarting the microphone.
    func updateGeometry(_ geometry: MicGeometry?, channels: Int) {
        queue.async {
            if let geometry, geometry.neededChannels <= channels {
                self.geometry = geometry
                self.estimator = ArrayDirectionEstimator(geometry: geometry, sampleRate: self.sampleRate)
            } else {
                self.geometry = nil
                self.estimator = nil
            }
        }
    }

    /// The last `seconds` of audio (mono) and its sample rate.
    func recentAudio(seconds: Double) -> (samples: [Float], sampleRate: Double) {
        queue.sync {
            let n = min(ring.count, Int(seconds * sampleRate))
            return (Array(ring.suffix(n)), sampleRate)
        }
    }

    // MARK: Processing (audio queue)

    private func setUpAnalyzer() {
        guard let monoFormat else { return }
        alarmDetector = AlarmPatternDetector(sampleRate: monoFormat.sampleRate)
        let analyzer = SNAudioStreamAnalyzer(format: monoFormat)
        do {
            let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
            request.overlapFactor = 0.5
            try analyzer.add(request, withObserver: self)
            self.analyzer = analyzer
        } catch {
            self.analyzer = nil
        }
    }

    private func process(_ channels: [[Float]]) {
        guard let first = channels.first, !first.isEmpty, let monoFormat else { return }
        let n = first.count

        // Mono mix of the microphones (for an array: only its microphone channels).
        let micChannels: [[Float]]
        if let geometry, geometry.neededChannels <= channels.count {
            micChannels = geometry.channels.map { channels[$0] }
        } else {
            micChannels = channels
        }
        var mono = micChannels[0]
        if micChannels.count > 1 {
            for c in micChannels.dropFirst() { for i in 0..<n { mono[i] += c[i] } }
            let scale = 1 / Float(micChannels.count)
            for i in 0..<n { mono[i] *= scale }
        }

        // Level and background noise. The floor drops quickly and rises slowly (about half a minute).
        var sum: Float = 0
        for x in mono { sum += x * x }
        let rms = Double((sum / Float(n)).squareRoot())
        level = 20 * log10(max(rms, 1e-6))
        if !floorStarted { floor = level; floorStarted = true }
        floor += (level < floor ? 0.3 : 0.003) * (level - floor)
        let prominence = level - floor

        ring.append(contentsOf: mono)
        if ring.count > ringCapacity { ring.removeFirst(ring.count - ringCapacity) }

        if let alarmDetector {
            let events = alarmDetector.process(mono)
            if !events.isEmpty { DispatchQueue.main.async { events.forEach { self.onAlarmPattern?($0) } } }
        }

        if let analyzer, let buffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(n)) {
            buffer.frameLength = AVAudioFrameCount(n)
            mono.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: n) }
            analyzer.analyze(buffer, atAudioFramePosition: framePosition)
        }
        framePosition += AVAudioFramePosition(n)

        var estimate: ArrayDirectionEstimator.Estimate?
        if let estimator {
            estimator.process(micChannels, prominence: prominence)
            estimate = estimator.estimate()
        }

        let level = self.level, floor = self.floor
        let sendEstimate = estimate != lastEstimateSent
        lastEstimateSent = estimate
        DispatchQueue.main.async {
            self.onLevel?(level, floor)
            if sendEstimate { self.onArrayEstimate?(estimate) }
        }
    }

    private func report(_ status: Status) {
        DispatchQueue.main.async { self.onStatus?(status) }
    }
}

extension AudioListener: SNResultsObserving {
    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        var labels: [String: Double] = [:]
        for c in result.classifications.prefix(8) where c.confidence >= 0.25 {
            labels[c.identifier] = c.confidence
        }
        DispatchQueue.main.async { self.onClassification?(labels) }
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {}
}

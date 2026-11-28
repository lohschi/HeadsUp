import AVFoundation
import OSLog
import Speech

private let log = Logger(subsystem: "de.hackatum.carpilot", category: "keywords")

/// Listens for someone calling for help ("Help!", "Hilfe!") with Apple's speech recognition, on the iPhone only.
///
/// Apple's sound classifier hears a shouted "Help!" as plain speech, which HeadsUp ignores on purpose (passengers,
/// radio). So the word itself is spotted here, in English and German, and reported to `LiveListener` as a `.help`
/// detection; from there it goes the usual way (direction, loudness filter, alert).
///
/// Privacy: recognition is only started where it can run entirely on the device (`requiresOnDeviceRecognition`).
/// Nothing is recorded, stored or sent.
final class KeywordSpotter {
    /// Words that count as a call for help, matched as whole words in the running transcription.
    static let pattern = try! NSRegularExpression(pattern: "\\b(help|hilfe)\\b", options: [.caseInsensitive])
    static let locales = ["en-US", "de-DE"]

    private struct Channel {
        let recognizer: SFSpeechRecognizer
        var request: SFSpeechAudioBufferRecognitionRequest
        var task: SFSpeechRecognitionTask?
        var count = 0
    }

    private var channels: [Channel] = []
    private let lock = NSLock()
    private var lastHeard: TimeInterval = 0
    private var restartTimer: Timer?

    /// Whether at least one language is listening.
    var isActive: Bool { lock.withLock { !channels.isEmpty } }

    /// Asks for speech recognition permission once; calls back on the main queue.
    static func requestPermission(_ done: @escaping (Bool) -> Void) {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: done(true)
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization { status in DispatchQueue.main.async { done(status == .authorized) } }
        default: done(false)
        }
    }

    /// Starts listening. Call on the main queue, after the microphone is running.
    func start() {
        stop()
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { return }
        var made: [Channel] = []
        for id in Self.locales {
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: id)), recognizer.isAvailable,
                  recognizer.supportsOnDeviceRecognition else { continue }
            made.append(Channel(recognizer: recognizer, request: Self.makeRequest()))
        }
        lock.withLock { channels = made }
        log.info("listening for help in: \(made.map(\.recognizer.locale.identifier).joined(separator: ", "), privacy: .public) (on-device only)")
        if made.isEmpty { log.info("no on-device speech recognition available here; help words are off") }
        for i in made.indices { begin(i) }
        // A recognition request runs for about a minute at most, so start fresh ones regularly.
        let timer = Timer(timeInterval: 45, repeats: true) { [weak self] _ in self?.renew() }
        RunLoop.main.add(timer, forMode: .common)
        restartTimer = timer
    }

    func stop() {
        restartTimer?.invalidate()
        restartTimer = nil
        let old = lock.withLock { () -> [Channel] in let c = channels; channels = []; return c }
        for c in old {
            c.request.endAudio()
            c.task?.cancel()
        }
    }

    /// Feed microphone audio. Called from the microphone tap.
    func append(_ buffer: AVAudioPCMBuffer) {
        lock.withLock { for c in channels { c.request.append(buffer) } }
    }

    /// Whether "help" / "hilfe" was heard in the last `seconds`.
    func heard(within seconds: TimeInterval) -> Bool {
        lock.withLock { lastHeard > 0 && ProcessInfo.processInfo.systemUptime - lastHeard <= seconds }
    }

    // MARK: Private

    private static func makeRequest() -> SFSpeechAudioBufferRecognitionRequest {
        let r = SFSpeechAudioBufferRecognitionRequest()
        r.shouldReportPartialResults = true
        r.requiresOnDeviceRecognition = true
        r.taskHint = .search
        r.contextualStrings = ["help", "Hilfe"]
        return r
    }

    private func begin(_ index: Int) {
        guard let channel = lock.withLock({ index < channels.count ? channels[index] : nil }) else { return }
        let request = channel.request
        let task = channel.recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if let result {
                let text = result.bestTranscription.formattedString
                let n = Self.pattern.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
                self.lock.withLock {
                    guard index < self.channels.count, self.channels[index].request === request else { return }
                    if n > self.channels[index].count {
                        self.lastHeard = ProcessInfo.processInfo.systemUptime
                        log.info("heard a call for help")
                    }
                    self.channels[index].count = n
                }
            }
            // Only renew if this is still the live request: cancelling an old one also lands here with an error.
            let current = self.lock.withLock { index < self.channels.count && self.channels[index].request === request }
            if current && (error != nil || result?.isFinal == true) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.renew(index) }
            }
        }
        lock.withLock { if index < channels.count, channels[index].request === request { channels[index].task = task } }
    }

    /// Replaces one language's request (or all of them) with a fresh one.
    private func renew(_ only: Int? = nil) {
        let count = lock.withLock { channels.count }
        for i in 0..<count where only == nil || only == i {
            let old = lock.withLock { () -> Channel? in
                guard i < channels.count else { return nil }
                let c = channels[i]
                channels[i].request = Self.makeRequest()
                channels[i].task = nil
                channels[i].count = 0
                return c
            }
            old?.request.endAudio()
            old?.task?.cancel()
            begin(i)
        }
    }
}

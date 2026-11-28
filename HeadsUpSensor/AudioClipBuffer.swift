import AVFoundation
import Foundation

/// The last few seconds of microphone audio (mono, the microphone's own sample rate), for sending to Gemini.
/// Filled from LiveListener's analysis queue, read from the main queue; a lock keeps the two apart.
final class AudioClipBuffer {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var rate: Double = 48_000
    private let maxSeconds: Double

    init(maxSeconds: Double = 16) {
        self.maxSeconds = maxSeconds
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData?[0] else { return }
        let n = Int(buffer.frameLength)
        lock.lock()
        defer { lock.unlock() }
        if buffer.format.sampleRate != rate {
            rate = buffer.format.sampleRate
            samples.removeAll()
        }
        samples.append(contentsOf: UnsafeBufferPointer(start: data, count: n))
        // Trim in steps of 2 s rather than on every block, so the array isn't shifted 10 times a second.
        let limit = Int(maxSeconds * rate)
        if samples.count > limit + Int(2 * rate) { samples.removeFirst(samples.count - limit) }
    }

    /// The last `seconds` of audio, or nil if there isn't that much yet.
    func last(_ seconds: Double) -> (samples: [Float], sampleRate: Double)? {
        lock.lock()
        defer { lock.unlock() }
        let n = Int(seconds * rate)
        guard samples.count >= n, n > 0 else { return nil }
        return (Array(samples.suffix(n)), rate)
    }
}

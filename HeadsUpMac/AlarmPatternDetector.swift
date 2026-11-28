import Accelerate
import Foundation

/// Recognises the beep rhythms that safety alarms use, straight from the audio: no AI, no network, a few
/// microseconds per frame.
///
/// - **Fire / smoke alarm, "temporal-three"** (ISO 8201, NFPA 72): three beeps of about 0.5 s with 0.5 s gaps, then
///   1.5 s of quiet, repeating every 4 s.
/// - **Carbon monoxide alarm, "temporal-four"** (NFPA 720): four beeps of about 0.1 s with 0.1 s gaps, then about
///   5 s of quiet.
/// - **Steady beeping:** the same high pitch at a regular rhythm. Many European smoke alarms (EN 14604 doesn't
///   prescribe temporal-three), but also timers and appliances, so the app lets Gemini decide.
/// - **Low battery:** one short chirp every 30–60 s, like a clock, with nothing else around it.
///
/// A beep is a tone between 2 and 4.5 kHz (where alarm sounders sit) that stands far above the rest of that band.
/// A pattern counts only when it repeats: two full groups for fire and CO, so a microwave's single "beep beep beep"
/// never sets it off. Detection takes about 7 s for both: two groups, from the first beep.
///
/// Not thread-safe: feed it from one queue.
final class AlarmPatternDetector {
    enum Pattern: Equatable {
        case fire
        case carbonMonoxide
        case beeping(period: Double)
        case lowBattery

        var key: String {
            switch self {
            case .fire: return "fire"
            case .carbonMonoxide: return "co"
            case .beeping: return "beeping"
            case .lowBattery: return "battery"
            }
        }
    }

    struct Event: Equatable {
        let pattern: Pattern
        /// Pitch of the beeps in Hz.
        let frequency: Double
        /// False when this pattern was already reported in the last 15 s (the alarm is still going).
        let isNew: Bool
    }

    struct Beep: Equatable {
        var start: Double
        var end: Double
        var frequency: Double
        var duration: Double { end - start }
    }

    let sampleRate: Double
    private let frameSize = 1024
    private let hop = 512
    private let dft: vDSP.DiscreteFourierTransform<Float>
    private let window: [Float]
    private let zeros: [Float]
    private let binRange: ClosedRange<Int>

    private var pending: [Float] = []
    /// Time in seconds of the first sample in `pending`.
    private var pendingTime = 0.0
    /// Slowly tracked level of the 2–4.5 kHz band when no tone is present, in dB.
    private var bandFloor: Float?
    private var tonalRun = 0
    private var quietRun = 0
    private var current: (start: Double, lastTonal: Double, freqs: [Double])?
    private(set) var beeps: [Beep] = []
    private var lastReported: [String: Double] = [:]

    init?(sampleRate: Double) {
        guard sampleRate >= 16000,
              let dft = try? vDSP.DiscreteFourierTransform(previous: nil, count: 1024, direction: .forward,
                                                            transformType: .complexComplex, ofType: Float.self) else { return nil }
        self.sampleRate = sampleRate
        self.dft = dft
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: frameSize, isHalfWindow: false)
        zeros = [Float](repeating: 0, count: frameSize)
        let lo = Int((2000 * Double(frameSize) / sampleRate).rounded(.down))
        let hi = Int((4500 * Double(frameSize) / sampleRate).rounded(.up))
        binRange = lo...min(hi, frameSize / 2 - 2)
    }

    /// Feeds mono audio; returns any patterns confirmed in it.
    func process(_ samples: [Float]) -> [Event] {
        pending.append(contentsOf: samples)
        var events: [Event] = []
        var offset = 0
        while pending.count - offset >= frameSize {
            let t = pendingTime + Double(offset) / sampleRate
            if let beep = analyseFrame(Array(pending[offset..<(offset + frameSize)]), time: t) {
                beeps.append(beep)
                events += evaluate(now: beep.end)
            }
            offset += hop
        }
        pending.removeFirst(offset)
        pendingTime += Double(offset) / sampleRate
        beeps.removeAll { pendingTime - $0.end > 200 }
        return events
    }

    // MARK: Tones

    /// Returns a beep when one just ended.
    private func analyseFrame(_ frame: [Float], time: Double) -> Beep? {
        let windowed = vDSP.multiply(frame, window)
        var re = [Float](repeating: 0, count: frameSize), im = re
        dft.transform(inputReal: windowed, inputImaginary: zeros, outputReal: &re, outputImaginary: &im)
        var db: [Float] = []
        db.reserveCapacity(binRange.count)
        for b in binRange { db.append(10 * log10(re[b] * re[b] + im[b] * im[b] + 1e-12)) }

        var peak: Float = -.greatestFiniteMagnitude, peakIndex = 0
        for (i, v) in db.enumerated() where v > peak { peak = v; peakIndex = i }
        let median = db.sorted()[db.count / 2]
        let floor = bandFloor ?? median
        // A tone: one bin far above the rest of the band, and well above the band's usual level.
        let tonal = peak - median >= 18 && peak - floor >= 15

        if !tonal {
            // Follow the background: fall quickly, rise slowly.
            bandFloor = floor + (median < floor ? 0.2 : 0.01) * (median - floor)
        } else if bandFloor == nil {
            bandFloor = median
        }

        // Exact pitch by parabolic interpolation around the peak bin.
        var frequency = Double(binRange.lowerBound + peakIndex) * sampleRate / Double(frameSize)
        if peakIndex > 0 && peakIndex < db.count - 1 {
            let a = Double(db[peakIndex - 1]), b = Double(db[peakIndex]), c = Double(db[peakIndex + 1])
            let denom = a - 2 * b + c
            if abs(denom) > 1e-9 { frequency += 0.5 * (a - c) / denom * sampleRate / Double(frameSize) }
        }

        let frameCentre = time + Double(frameSize) / 2 / sampleRate
        if tonal {
            tonalRun += 1
            quietRun = 0
            if var c = current {
                let mean = c.freqs.reduce(0, +) / Double(c.freqs.count)
                if abs(frequency - mean) / mean > 0.1 {
                    // A different pitch: the previous beep ended, a new one starts.
                    let ended = finishBeep(c)
                    current = (frameCentre, frameCentre, [frequency])
                    return ended
                }
                c.lastTonal = frameCentre
                c.freqs.append(frequency)
                current = c
            } else if tonalRun >= 2 {
                current = (frameCentre - Double(hop) / sampleRate, frameCentre, [frequency])
            }
            return nil
        }
        tonalRun = 0
        quietRun += 1
        if let c = current, quietRun >= 2 {
            current = nil
            return finishBeep(c)
        }
        return nil
    }

    private func finishBeep(_ c: (start: Double, lastTonal: Double, freqs: [Double])) -> Beep? {
        let end = c.lastTonal + Double(hop) / 2 / sampleRate
        let freqs = c.freqs.sorted()
        let beep = Beep(start: c.start, end: end, frequency: freqs[freqs.count / 2])
        return beep.duration >= 0.04 ? beep : nil
    }

    // MARK: Patterns

    private func samePitch(_ a: Double, _ b: Double, tolerance: Double = 0.08) -> Bool { abs(a - b) / max(a, b) <= tolerance }

    private func evaluate(now: Double) -> [Event] {
        var events: [Event] = []
        if let f = repeatedGroups(count: 3, on: 0.25...0.85, gap: 0.25...0.85, pause: 1.0...2.8) {
            events.append(report(.fire, frequency: f, now: now))
        } else if let f = repeatedGroups(count: 4, on: 0.04...0.3, gap: 0.04...0.3, pause: 3.0...8.0) {
            events.append(report(.carbonMonoxide, frequency: f, now: now))
        } else if let (f, period) = steadyBeeping(now: now) {
            if now - (lastReported["beeping"] ?? -.infinity) >= 1 || lastReported["beeping"] == nil {
                events.append(report(.beeping(period: period), frequency: f, now: now))
            }
        } else if let f = lowBatteryChirp() {
            events.append(report(.lowBattery, frequency: f, now: now))
        }
        return events
    }

    private func report(_ pattern: Pattern, frequency: Double, now: Double) -> Event {
        let last = lastReported[pattern.key]
        lastReported[pattern.key] = now
        return Event(pattern: pattern, frequency: frequency, isNew: last.map { now - $0 > 15 } ?? true)
    }

    /// Two groups of `count` beeps in a row, ending with the newest beep: same pitch, beep and gap lengths in range,
    /// a pause between the groups, and nothing else glued on. Returns the pitch.
    private func repeatedGroups(count: Int, on: ClosedRange<Double>, gap: ClosedRange<Double>, pause: ClosedRange<Double>) -> Double? {
        let need = 2 * count
        guard beeps.count >= need else { return nil }
        let recent = Array(beeps.suffix(need + 1))
        // The beep before the first group (if any) must be separated by at least a pause.
        let groups = Array(recent.suffix(need))
        if recent.count > need, groups[0].start - recent[0].end < pause.lowerBound * 0.8 { return nil }
        let pitch = groups[0].frequency
        for (i, b) in groups.enumerated() {
            guard on.contains(b.duration), samePitch(b.frequency, pitch) else { return nil }
            guard i > 0 else { continue }
            let g = b.start - groups[i - 1].end
            if i == count {
                guard pause.contains(g) else { return nil }
            } else {
                guard gap.contains(g) else { return nil }
            }
        }
        return pitch
    }

    /// At least five beeps in the last 12 s at the same pitch and a regular rhythm (0.3–3 s apart).
    /// Temporal-three and -four are not regular (their gaps alternate), so they never land here.
    private func steadyBeeping(now: Double) -> (Double, Double)? {
        let recent = beeps.filter { now - $0.start <= 12 }
        guard recent.count >= 5 else { return nil }
        let last = Array(recent.suffix(6))
        let pitch = last.last!.frequency
        guard last.allSatisfy({ samePitch($0.frequency, pitch) }) else { return nil }
        let intervals = zip(last.dropFirst(), last).map { $0.start - $1.start }
        let mean = intervals.reduce(0, +) / Double(intervals.count)
        guard (0.3...3.0).contains(mean) else { return nil }
        let sd = (intervals.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(intervals.count)).squareRoot()
        guard sd / mean < 0.2 else { return nil }
        let durations = last.map(\.duration)
        let dMean = durations.reduce(0, +) / Double(durations.count)
        let dSd = (durations.map { ($0 - dMean) * ($0 - dMean) }.reduce(0, +) / Double(durations.count)).squareRoot()
        guard dSd / dMean < 0.35 else { return nil }
        return (pitch, mean)
    }

    /// Three short, lone chirps at the same pitch and a fixed interval of 20–90 s: a smoke alarm asking for a new
    /// battery chirps like a clock. Two chirps aren't enough; wind, clicks and knocks produce pairs by chance.
    private func lowBatteryChirp() -> Double? {
        guard beeps.count >= 3 else { return nil }
        let n = beeps.count
        let chirps = Array(beeps[(n - 3)...])
        let pitch = chirps[2].frequency
        guard chirps.allSatisfy({ $0.duration <= 0.3 && samePitch($0.frequency, pitch, tolerance: 0.05) }) else { return nil }
        let a = chirps[1].start - chirps[0].start, b = chirps[2].start - chirps[1].start
        guard (20...90).contains(a), (20...90).contains(b), abs(a - b) / max(a, b) <= 0.1 else { return nil }
        // Lone: nothing within 5 s before the first chirp (the gaps between the chirps are already 20 s or more).
        if n > 3, chirps[0].start - beeps[n - 4].end < 5 { return nil }
        return pitch
    }
}

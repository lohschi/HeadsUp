import Accelerate
import Foundation

/// Where the microphones of a USB microphone array (or a stereo mic) sit, so the direction of a sound can be
/// worked out from the tiny differences in when it reaches each microphone.
///
/// Coordinates in metres as seen from the user sitting at the Mac: x to the right, y ahead (towards the screen).
/// Bearings are degrees clockwise from ahead.
struct MicGeometry: Codable, Equatable {
    enum Layout: String, Codable, CaseIterable, Identifiable {
        case stereo, circular
        var id: String { rawValue }
        var title: String { self == .stereo ? "Stereo pair (left / right only)" : "Circular array (all around)" }
    }

    var layout: Layout = .circular
    /// Stereo: distance between the two microphones.
    var stereoSpacing: Double = 0.14
    /// Circular: number of microphones on the circle and its radius.
    var micCount: Int = 4
    var radius: Double = 0.032
    /// Input channel of the first microphone (channel 0 is the first one). Further mics use the following channels.
    var firstChannel: Int = 1
    /// Angle of the first microphone, clockwise from ahead, and the direction in which the others follow.
    var firstMicAngle: Double = 0
    var clockwise: Bool = true
    /// Added to every bearing; set with "The last sound came from ahead" to line the array up with the desk.
    var rotation: Double = 0

    /// Seeed ReSpeaker USB Mic Array v2.0 with the 6-channel firmware: channel 0 is processed audio,
    /// channels 1–4 are the four raw microphones on a 32 mm radius.
    static let respeaker = MicGeometry(layout: .circular, micCount: 4, radius: 0.032, firstChannel: 1, firstMicAngle: 0)
    static let stereoDefault = MicGeometry(layout: .stereo, stereoSpacing: 0.14, firstChannel: 0)

    var micTotal: Int { layout == .stereo ? 2 : max(2, micCount) }
    var channels: [Int] { (0..<micTotal).map { firstChannel + $0 } }
    var neededChannels: Int { firstChannel + micTotal }
    var coversFullCircle: Bool { layout == .circular && micTotal >= 3 }

    var positions: [SIMD2<Double>] {
        switch layout {
        case .stereo:
            return [[-stereoSpacing / 2, 0], [stereoSpacing / 2, 0]]
        case .circular:
            return (0..<micTotal).map { i in
                let step = 360.0 / Double(micTotal) * (clockwise ? 1 : -1)
                let a = (firstMicAngle + Double(i) * step) * .pi / 180
                return [radius * sin(a), radius * cos(a)]
            }
        }
    }
}

/// Sound direction from a microphone array with SRP-PHAT (steered response power with phase transform).
///
/// Every frame, each microphone pair's cross-spectrum is reduced to pure phase (PHAT), which keeps only the timing
/// information. Those are averaged over the last half second, weighted by how loud the frame was above the
/// background. For every candidate direction the expected delay between each pair is undone, and the direction where
/// the phases line up best wins. Frequencies from 200 Hz to 5 kHz are used.
///
/// Not thread-safe: feed it from one queue.
final class ArrayDirectionEstimator {
    struct Estimate: Equatable {
        /// Degrees clockwise from ahead, rotation already applied.
        var bearing: Double
        /// 0 to 1: how well the phases line up in that direction (1 = one clear source).
        var confidence: Double
        var frontBackAmbiguous: Bool
    }

    let geometry: MicGeometry
    let sampleRate: Double
    let frameSize = 1024
    /// Frames quieter than this (dB above the background) don't change the estimate.
    var minimumProminence = 6.0
    /// How quickly old frames fade out.
    var timeConstant = 0.5

    private let pairs: [(Int, Int)]
    private let binRange: Range<Int>
    private let angles: [Double]
    /// cos and sin of the phase correction, laid out [angle][pair][bin].
    private let steerCos: [Float]
    private let steerSin: [Float]
    private let dft: vDSP.DiscreteFourierTransform<Float>
    private let window: [Float]

    private var pending: [[Float]]
    private var accRe: [[Float]]
    private var accIm: [[Float]]
    private var accWeight: Float = 0
    private var framesSinceStrong = Int.max / 2

    init?(geometry: MicGeometry, sampleRate: Double) {
        guard sampleRate > 8000,
              let dft = try? vDSP.DiscreteFourierTransform(previous: nil, count: 1024, direction: .forward,
                                                            transformType: .complexComplex, ofType: Float.self)
        else { return nil }
        self.geometry = geometry
        self.sampleRate = sampleRate
        self.dft = dft
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: frameSize, isHalfWindow: false)

        let mics = geometry.positions
        var p: [(Int, Int)] = []
        for i in 0..<mics.count { for j in (i + 1)..<mics.count { p.append((i, j)) } }
        pairs = p

        let lo = Int((200 * Double(frameSize) / sampleRate).rounded(.up))
        let hi = Int((5000 * Double(frameSize) / sampleRate).rounded(.down))
        binRange = lo..<max(lo + 1, hi)

        // A stereo pair only resolves the front half; a circle resolves all around.
        angles = geometry.coversFullCircle ? stride(from: 0.0, to: 360, by: 2).map { $0 } : stride(from: -90.0, through: 90, by: 2).map { $0 }

        let c = 343.0
        var cosT: [Float] = [], sinT: [Float] = []
        cosT.reserveCapacity(angles.count * pairs.count * binRange.count)
        sinT.reserveCapacity(angles.count * pairs.count * binRange.count)
        for a in angles {
            let u = SIMD2(sin(a * .pi / 180), cos(a * .pi / 180))
            for (i, j) in pairs {
                // Arrival time of mic i minus mic j for a plane wave from direction u.
                let d = mics[j] - mics[i]
                let delay = (d.x * u.x + d.y * u.y) / c
                for b in binRange {
                    let phi = 2 * Double.pi * Double(b) * sampleRate / Double(frameSize) * delay
                    cosT.append(Float(cos(phi)))
                    sinT.append(Float(sin(phi)))
                }
            }
        }
        steerCos = cosT
        steerSin = sinT

        pending = Array(repeating: [], count: mics.count)
        accRe = Array(repeating: Array(repeating: 0, count: binRange.count), count: pairs.count)
        accIm = accRe
    }

    func reset() {
        for i in pending.indices { pending[i].removeAll(keepingCapacity: true) }
        for p in accRe.indices {
            vDSP.fill(&accRe[p], with: 0)
            vDSP.fill(&accIm[p], with: 0)
        }
        accWeight = 0
        framesSinceStrong = Int.max / 2
    }

    /// Adds audio for each microphone (same length per channel, in geometry order) with its loudness above the
    /// background noise in dB.
    func process(_ mics: [[Float]], prominence: Double) {
        guard mics.count == pending.count else { return }
        for i in mics.indices { pending[i].append(contentsOf: mics[i]) }
        while pending[0].count >= frameSize {
            let frame = pending.map { Array($0.prefix(frameSize)) }
            for i in pending.indices { pending[i].removeFirst(frameSize) }
            addFrame(frame, prominence: prominence)
        }
    }

    private func addFrame(_ frame: [[Float]], prominence: Double) {
        let decay = Float(exp(-Double(frameSize) / sampleRate / timeConstant))
        for p in accRe.indices {
            vDSP.multiply(decay, accRe[p], result: &accRe[p])
            vDSP.multiply(decay, accIm[p], result: &accIm[p])
        }
        accWeight *= decay
        framesSinceStrong += 1
        guard prominence >= minimumProminence else { return }
        framesSinceStrong = 0

        // Spectrum of each microphone, only the bins we use.
        let zeros = [Float](repeating: 0, count: frameSize)
        var specRe: [[Float]] = [], specIm: [[Float]] = []
        for samples in frame {
            let windowed = vDSP.multiply(samples, window)
            var outRe = [Float](repeating: 0, count: frameSize), outIm = [Float](repeating: 0, count: frameSize)
            dft.transform(inputReal: windowed, inputImaginary: zeros, outputReal: &outRe, outputImaginary: &outIm)
            specRe.append(Array(outRe[binRange]))
            specIm.append(Array(outIm[binRange]))
        }

        // Louder frames count more, but capped so one bang doesn't drown everything else.
        let w = Float(min(prominence, 30) / 30)
        accWeight += w
        for (p, (i, j)) in pairs.enumerated() {
            for b in 0..<binRange.count {
                // X_i * conj(X_j), normalised to unit length (PHAT).
                let re = specRe[i][b] * specRe[j][b] + specIm[i][b] * specIm[j][b]
                let im = specIm[i][b] * specRe[j][b] - specRe[i][b] * specIm[j][b]
                let mag = (re * re + im * im).squareRoot()
                guard mag > 1e-12 else { continue }
                accRe[p][b] += w * re / mag
                accIm[p][b] += w * im / mag
            }
        }
    }

    /// The current direction, or nil when nothing loud enough was heard in the last second.
    func estimate() -> Estimate? {
        let framesPerSecond = sampleRate / Double(frameSize)
        guard accWeight > 0.05, Double(framesSinceStrong) < framesPerSecond else { return nil }

        let bins = binRange.count, pairCount = pairs.count
        var norm: Float = 0
        for p in 0..<pairCount {
            for b in 0..<bins { norm += (accRe[p][b] * accRe[p][b] + accIm[p][b] * accIm[p][b]).squareRoot() }
        }
        guard norm > 0 else { return nil }

        var best = -Float.greatestFiniteMagnitude, bestIndex = 0
        for a in angles.indices {
            var power: Float = 0
            for p in 0..<pairCount {
                let base = (a * pairCount + p) * bins
                steerCos.withUnsafeBufferPointer { cosB in
                    steerSin.withUnsafeBufferPointer { sinB in
                        let c = UnsafeBufferPointer(rebasing: cosB[base..<(base + bins)])
                        let s = UnsafeBufferPointer(rebasing: sinB[base..<(base + bins)])
                        // Re(R * e^{j phi}) = Re cos - Im sin
                        power += vDSP.dot(accRe[p], c) - vDSP.dot(accIm[p], s)
                    }
                }
            }
            if power > best { best = power; bestIndex = a }
        }
        let confidence = Double(max(0, min(1, best / norm)))
        var bearing = angles[bestIndex] + geometry.rotation
        bearing = (bearing.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return Estimate(bearing: bearing, confidence: confidence, frontBackAmbiguous: !geometry.coversFullCircle)
    }
}

// Live check on a Mac: listens to the microphone the way HeadsUp does and prints what it hears.
// Same classifier, same label mapping and thresholds, same 300–3000 Hz loudness and 8 dB rule as the app.
//
//   swiftc -O -o listen Tools/live-check/listen.swift && ./listen        (Ctrl-C to stop)
//
// Each line (about twice a second): dB above the background, the top labels, and ✅ when the app would show a sound.
import AVFoundation
import Foundation
import SoundAnalysis

let kinds: [(name: String, labels: [String], minConfidence: Double)] = [
    ("Siren", ["siren", "ambulance_siren", "police_siren", "fire_engine_siren", "civil_defense_siren", "emergency_vehicle"], 0.45),
    ("Train", ["train_horn", "train_whistle"], 0.45),
    ("Brakes", ["vehicle_skidding"], 0.45),
    ("Horn", ["car_horn", "air_horn"], 0.6),
    ("Reversing", ["reverse_beeps"], 0.6),
    ("Bike", ["bicycle_bell"], 0.6),
    ("Shout", ["shout", "yell", "screaming", "children_shouting"], 0.6),
    ("People", ["crowd", "chatter", "cheering"], 0.6),
]
let showAbove = 8.0

final class BandPass {
    struct BQ { var b0 = 0.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0, x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        init(hp: Bool, f: Double, fs: Double) {
            let w = 2 * Double.pi * f / fs, c = cos(w), a = sin(w) / (2 * 0.7071), a0 = 1 + a
            if hp { b0 = (1 + c) / 2 / a0; b1 = -(1 + c) / a0 } else { b0 = (1 - c) / 2 / a0; b1 = (1 - c) / a0 }
            b2 = b0; a1 = -2 * c / a0; a2 = (1 - a) / a0 }
        mutating func run(_ x: Double) -> Double { let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2; x2 = x1; x1 = x; y2 = y1; y1 = y; return y }
    }
    var hp: BQ, lp: BQ
    init(fs: Double) { hp = BQ(hp: true, f: 300, fs: fs); lp = BQ(hp: false, f: 3000, fs: fs) }
    func run(_ x: Double) -> Double { lp.run(hp.run(x)) }
}

final class Listener: NSObject, SNResultsObserving {
    var recent: [(ms: Double, frames: Int)] = []
    var floorDB: Double?
    var sampleRate = 48_000.0
    let lock = NSLock()

    func add(ms: Double, frames: Int) {
        lock.lock(); defer { lock.unlock() }
        recent.append((ms, frames))
        while recent.reduce(0, { $0 + $1.frames }) - (recent.first?.frames ?? 0) >= Int(sampleRate), recent.count > 1 { recent.removeFirst() }
        let db = 10 * log10(max(ms, 1e-12))
        if let f = floorDB { floorDB = db < f ? db : f + 0.4 * Double(frames) / sampleRate } else { floorDB = db }
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let r = result as? SNClassificationResult else { return }
        lock.lock()
        let total = Double(max(recent.reduce(0) { $0 + $1.frames }, 1))
        let level = 10 * log10(max(recent.reduce(0) { $0 + $1.ms * Double($1.frames) / total }, 1e-12))
        let above = level - (floorDB ?? level)
        lock.unlock()
        var shown: [String] = []
        for c in r.classifications {
            if let k = kinds.first(where: { $0.labels.contains(c.identifier) }), c.confidence >= k.minConfidence, above >= showAbove, !shown.contains(k.name) {
                shown.append(k.name)
            }
        }
        let top = r.classifications.prefix(3).map { "\($0.identifier) \(Int($0.confidence * 100))%" }.joined(separator: ", ")
        let bar = String(repeating: "█", count: max(0, min(30, Int(above))))
        let verdict = shown.isEmpty ? (above >= showAbove ? "   (loud, but not a sound the app shows)" : "") : "   ✅ app shows: \(shown.joined(separator: ", "))"
        print(String(format: "%5.1f dB above background %@  | %@%@", above, bar.padding(toLength: 30, withPad: " ", startingAt: 0), top, verdict))
        fflush(stdout)
    }
}

let engine = AVAudioEngine()
let input = engine.inputNode
let format = input.outputFormat(forBus: 0)
guard format.sampleRate > 0, let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1) else {
    print("No microphone input. Check System Settings > Privacy & Security > Microphone."); exit(1)
}
let listener = Listener(); listener.sampleRate = format.sampleRate
let analyzer = SNAudioStreamAnalyzer(format: mono)
let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
request.windowDuration = CMTime(seconds: 1.0, preferredTimescale: 48_000)
request.overlapFactor = 0.5
try analyzer.add(request, withObserver: listener)
let filter = BandPass(fs: format.sampleRate)
let queue = DispatchQueue(label: "analysis")
var position: AVAudioFramePosition = 0
input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
    guard let src = buffer.floatChannelData, let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength),
          let dst = out.floatChannelData?[0] else { return }
    let n = Int(buffer.frameLength), ch = Int(buffer.format.channelCount)
    out.frameLength = buffer.frameLength
    var ms = 0.0
    for i in 0..<n {
        var s: Float = 0; for c in 0..<ch { s += src[c][i] }; s /= Float(ch)
        dst[i] = s
        let v = filter.run(Double(s)); ms += v * v
    }
    listener.add(ms: ms / Double(max(n, 1)), frames: n)
    queue.async { analyzer.analyze(out, atAudioFramePosition: position); position += AVAudioFramePosition(n) }
}
try engine.start()
print("Listening… make a sound (yell \"Help!\", honk, play a siren video). Ctrl-C to stop.\n")
if CommandLine.arguments.count > 1, let secs = Double(CommandLine.arguments[1]) {
    DispatchQueue.main.asyncAfter(deadline: .now() + secs) { exit(0) }
}
RunLoop.main.run()

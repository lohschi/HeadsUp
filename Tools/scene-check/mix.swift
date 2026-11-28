// Mixes recordings into one 48 kHz mono test file: mix <out.wav> <seconds> <noise-amp> file@offset:gain[:loop[:until]] ...
import AVFoundation
let a = CommandLine.arguments, sr = 48000.0
let total = Int(Double(a[2])! * sr), noise = Float(a[3])!
var out = (0..<total).map { _ in Float.random(in: -noise...noise) }
func load(_ p: String) -> [Float] {
    let f = try! AVAudioFile(forReading: URL(fileURLWithPath: p))
    let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
    try! f.read(into: b)
    let x = UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))
    let r = sr / f.processingFormat.sampleRate
    return (0..<Int(Double(x.count) * r)).map { i in let t = Double(i) / r; let k = Int(t), fr = Float(t - Double(k)); return k + 1 < x.count ? x[k] * (1 - fr) + x[k + 1] * fr : x[x.count - 1] }
}
for spec in a.dropFirst(4) {
    let parts = spec.split(separator: "@"); let rest = parts[1].split(separator: ":")
    let x = load(String(parts[0])), off = Int(Double(rest[0])! * sr), g = Float(rest[1])!
    let loop = rest.count > 2 && rest[2] == "loop"
    let until = rest.count > 3 ? Int(Double(rest[3])! * sr) : total
    var i = off, k = 0
    while i < min(total, until) { if k >= x.count { if loop { k = 0 } else { break } }; out[i] += g * x[k]; i += 1; k += 1 }
}
let peak = out.map(abs).max()!; if peak > 0.99 { out = out.map { $0 * 0.99 / peak } }
let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1)!
let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(total))!; buf.frameLength = AVAudioFrameCount(total)
out.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: total) }
do { let f = try AVAudioFile(forWriting: URL(fileURLWithPath: a[1]), settings: fmt.settings); try f.write(from: buf) }
print("wrote \(a[1]) peak \(peak)")

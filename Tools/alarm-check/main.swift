// Checks HeadsUpMac/AlarmPatternDetector.swift on synthetic alarms, tricky look-alikes and (optionally) every
// ESC-50 recording, which must never be mistaken for a fire or CO alarm.
//
//   xcrun swiftc -O -o /tmp/alarm-check Tools/alarm-check/main.swift HeadsUpMac/AlarmPatternDetector.swift
//   /tmp/alarm-check [path/to/ESC-50-master] [--write-wav <dir>]
//
// --write-wav also saves the synthetic fire and CO alarms as WAV files, to test the whole app with
// `HeadsUpMac --listen-file <file> --log`.

import AVFoundation
import Foundation

let sr = 48000.0
var failures = 0

// MARK: Signal building

struct Gen: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s }
}
var rng = Gen(s: 7)

func silence(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * sr)) }

/// A beep with soft edges, a slight pitch wobble and the odd harmonics a piezo sounder has.
func tone(_ freq: Double, _ seconds: Double, amp: Float = 0.2) -> [Float] {
    let n = Int(seconds * sr), ramp = Int(0.005 * sr)
    return (0..<n).map { i in
        let t = Double(i) / sr
        let f = freq + 15 * sin(2 * .pi * 6 * t)
        let x = sin(2 * .pi * f * t) + 0.3 * sin(2 * .pi * 3 * f * t)
        let edge = min(1, Double(min(i, n - 1 - i)) / Double(ramp))
        return amp * Float(x * edge)
    }
}

func pattern(_ freq: Double, on: Double, gap: Double, count: Int, pause: Double, cycles: Int) -> [Float] {
    var out: [Float] = []
    for _ in 0..<cycles {
        for k in 0..<count {
            out += tone(freq, on)
            out += silence(k == count - 1 ? pause : gap)
        }
    }
    return out
}

func addNoise(_ x: [Float], amp: Float) -> [Float] {
    x.map { $0 + Float.random(in: -amp...amp, using: &rng) }
}

// MARK: Running

func run(_ samples: [Float]) -> [AlarmPatternDetector.Event] {
    let d = AlarmPatternDetector(sampleRate: sr)!
    var events: [AlarmPatternDetector.Event] = []
    var i = 0
    while i < samples.count {
        let j = min(samples.count, i + 4096)
        events += d.process(Array(samples[i..<j]))
        i = j
    }
    return events
}

func describe(_ e: [AlarmPatternDetector.Event]) -> String {
    let kinds = e.map { ev -> String in
        switch ev.pattern {
        case .fire: return "fire"
        case .carbonMonoxide: return "CO"
        case .beeping(let p): return String(format: "beeping/%.1fs", p)
        case .lowBattery: return "battery"
        }
    }
    var seen: [String] = []
    for k in kinds where !seen.contains(k) { seen.append(k) }
    return seen.isEmpty ? "nothing" : seen.joined(separator: ", ") + " (\(e.count) events)"
}

func check(_ name: String, _ samples: [Float], expect: String?, forbid: [String] = ["fire", "CO"]) {
    let events = run(samples)
    let text = describe(events)
    var ok = true
    if let expect { ok = text.hasPrefix(expect) }
    else { ok = !forbid.contains { text.contains($0) } }
    if !ok { failures += 1 }
    print(String(format: "%@ %-52@ → %@", ok ? "✓" : "✗", name as NSString, text))
}

/// Seconds until the first event of a kind, for the timing line.
func firstEventTime(_ samples: [Float]) -> Double? {
    let d = AlarmPatternDetector(sampleRate: sr)!
    var i = 0
    while i < samples.count {
        let j = min(samples.count, i + 4096)
        if !d.process(Array(samples[i..<j])).isEmpty { return Double(j) / sr }
        i = j
    }
    return nil
}

print("Synthetic alarms")
let fire = pattern(3150, on: 0.5, gap: 0.5, count: 3, pause: 1.5, cycles: 4)
let co = pattern(3300, on: 0.1, gap: 0.1, count: 4, pause: 5.0, cycles: 3)
check("Fire alarm (temporal-3, 3.15 kHz)", silence(1) + fire, expect: "fire")
check("Fire alarm, sloppy timing (0.42 on, 0.6 off, 1.8 pause)", silence(1) + pattern(2950, on: 0.42, gap: 0.6, count: 3, pause: 1.8, cycles: 3), expect: "fire")
check("Fire alarm under loud noise (noise as loud as the tone)", addNoise(silence(1) + fire, amp: 0.25), expect: "fire")
check("CO alarm (temporal-4, 3.3 kHz)", silence(1) + co, expect: "CO")
check("CO alarm under noise", addNoise(silence(1) + co, amp: 0.15), expect: "CO")
check("Steady beeping (0.5 s on/off, 3 kHz)", silence(1) + pattern(3000, on: 0.5, gap: 0.5, count: 1, pause: 0.5, cycles: 10), expect: "beeping")
check("Smoke alarm low battery (3 chirps 40 s apart)", silence(2) + tone(3500, 0.08) + silence(40) + tone(3500, 0.08) + silence(40) + tone(3500, 0.08) + silence(2), expect: "battery")
if let t = firstEventTime(silence(1) + fire) { print(String(format: "  fire alarm recognised %.1f s after the first beep", t - 1)) }
if let t = firstEventTime(silence(1) + co) { print(String(format: "  CO alarm recognised %.1f s after the first beep", t - 1)) }

print("Look-alikes that must not be a fire or CO alarm")
check("Microwave done (3 beeps once)", silence(1) + pattern(2400, on: 0.3, gap: 0.3, count: 3, pause: 0.1, cycles: 1) + silence(8), expect: nil)
check("Microwave reminder (3 beeps every 20 s)", silence(1) + (0..<3).flatMap { _ in pattern(2400, on: 0.3, gap: 0.3, count: 3, pause: 0.1, cycles: 1) + silence(19) }, expect: nil)
let melody: [Float] = (0..<40).flatMap { k -> [Float] in tone([2093, 2349, 2637, 2794, 3136, 3520, 3951][(k * 5 + k / 3) % 7], 0.25) + silence(0.1) }
check("Melody in the alarm range", silence(1) + melody, expect: nil)
check("Loud white noise only", addNoise(silence(20), amp: 0.5), expect: "nothing")
check("Two chirps at random times (not a battery)", silence(2) + tone(3500, 0.08) + silence(31) + tone(3500, 0.08) + silence(55) + tone(3500, 0.08) + silence(2), expect: nil, forbid: ["fire", "CO", "battery"])
check("Two tones alternating (doorbell ding-dong x5)", silence(1) + (0..<5).flatMap { _ in tone(2600, 0.4) + tone(2100, 0.6) + silence(2) }, expect: nil)

var args = Array(CommandLine.arguments.dropFirst())
var wavDir: String?
if let i = args.firstIndex(of: "--write-wav"), i + 1 < args.count { wavDir = args[i + 1]; args.removeSubrange(i...(i + 1)) }

if let esc = args.first {
    print("ESC-50: every recording, 40 at a time per category played back to back (fire/CO must never appear)")
    let csv = (try? String(contentsOfFile: esc + "/meta/esc50.csv", encoding: .utf8)) ?? ""
    var byCategory: [String: [String]] = [:]
    for line in csv.split(separator: "\n").dropFirst() {
        let c = line.split(separator: ",")
        if c.count >= 4 { byCategory[String(c[3]), default: []].append(String(c[0])) }
    }
    var fireCO = 0, other: [String: String] = [:]
    for (category, files) in byCategory.sorted(by: { $0.key < $1.key }) {
        var stream: [Float] = []
        for f in files {
            guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: esc + "/audio/" + f)) else { continue }
            let fmt = AVAudioFormat(standardFormatWithSampleRate: file.fileFormat.sampleRate, channels: 1)!
            let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(file.length))!
            try? file.read(into: buf)
            let x = UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength))
            let ratio = sr / file.fileFormat.sampleRate
            stream += (0..<Int(Double(x.count) * ratio)).map { i in let t = Double(i) / ratio; let k = min(Int(t), x.count - 1); return x[k] }
        }
        let text = describe(run(stream))
        if text.contains("fire") || text.contains("CO") { fireCO += 1; failures += 1; print("  ✗ \(category): \(text)") }
        else if text != "nothing" { other[category] = text }
    }
    print("  fire/CO false alarms: \(fireCO) of \(byCategory.count) categories")
    for (c, t) in other.sorted(by: { $0.key < $1.key }) { print("  (beeping/battery, Gemini decides) \(c): \(t)") }
}

if let dir = wavDir {
    func write(_ x: [Float], _ name: String) {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1)!
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(x.count))!
        buf.frameLength = AVAudioFrameCount(x.count)
        x.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: x.count) }
        do {
            let f = try AVAudioFile(forWriting: URL(fileURLWithPath: dir + "/" + name), settings: fmt.settings)
            try f.write(from: buf)
        } catch { print("could not write \(name): \(error)") }
    }
    write(addNoise(silence(1) + pattern(3150, on: 0.5, gap: 0.5, count: 3, pause: 1.5, cycles: 5), amp: 0.03), "fire-alarm.wav")
    write(addNoise(silence(1) + pattern(3300, on: 0.1, gap: 0.1, count: 4, pause: 5.0, cycles: 3), amp: 0.03), "co-alarm.wav")
    write(addNoise(silence(1) + pattern(2400, on: 0.3, gap: 0.3, count: 3, pause: 0.1, cycles: 1) + silence(8), amp: 0.03), "microwave.wav")
    print("wrote fire-alarm.wav, co-alarm.wav, microwave.wav to \(dir)")
}

print(failures == 0 ? "All checks passed" : "\(failures) check(s) FAILED")
exit(failures == 0 ? 0 : 1)

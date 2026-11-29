// Puts the recorded drive's sound into a screen recording of the drive (Tools/demo/record-drive.sh calls this).
// The Simulator records video only; the app logs when it starts, moves or stops the drive's sound
// ("Replay audio: play <offset> at <time>", "Replay audio: pause at <time>"), and this lays exactly those parts of the
// sound file onto the video's timeline.
//
//   swift Tools/demo/add-sound.swift <video.mp4> <cues.txt> <sound.m4a> <out.mp4>
//
// cues.txt: "rec <unix time the recording started>", then the app's lines "play <offset> <time>" / "pause <time>".
import AVFoundation
import Foundation

let args = CommandLine.arguments
guard args.count == 5 else {
    print("usage: add-sound.swift <video.mp4> <cues.txt> <sound.m4a> <out.mp4>")
    exit(2)
}
let video = AVURLAsset(url: URL(fileURLWithPath: args[1]))
let sound = AVURLAsset(url: URL(fileURLWithPath: args[3]))
let out = URL(fileURLWithPath: args[4])

var recStart: Double?
var cues: [(time: Double, offset: Double?)] = []  // offset nil = pause
for line in try String(contentsOfFile: args[2], encoding: .utf8).split(separator: "\n") {
    let p = line.split(separator: " ").map(String.init)
    if p.first == "rec", p.count == 2 { recStart = Double(p[1]) }
    if p.first == "play", p.count == 3, let o = Double(p[1]), let t = Double(p[2]) { cues.append((t, o)) }
    if p.first == "pause", p.count == 2, let t = Double(p[1]) { cues.append((t, nil)) }
}
guard let recStart else { print("no recording start in the cues"); exit(1) }

let videoTrack = try await video.loadTracks(withMediaType: .video).first!
let videoDuration = try await video.load(.duration)
let soundTrack = try await sound.loadTracks(withMediaType: .audio).first!
let soundDuration = try await sound.load(.duration).seconds

let composition = AVMutableComposition()
let v = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
try v.insertTimeRange(CMTimeRange(start: .zero, duration: videoDuration), of: videoTrack, at: .zero)
v.preferredTransform = try await videoTrack.load(.preferredTransform)
let a = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!

let end = videoDuration.seconds
var pieces = 0
for (i, cue) in cues.enumerated() {
    guard let offset = cue.offset else { continue }
    var at = cue.time - recStart                      // where it goes in the video
    let until = i + 1 < cues.count ? cues[i + 1].time - recStart : end
    var from = offset
    if at < 0 { from -= at; at = 0 }                  // started before the recording did
    let length = min(until, end) - at
    guard length > 0.05, from < soundDuration else { continue }
    let range = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600),
                            duration: CMTime(seconds: min(length, soundDuration - from), preferredTimescale: 600))
    try a.insertTimeRange(range, of: soundTrack, at: CMTime(seconds: at, preferredTimescale: 600))
    pieces += 1
}

try? FileManager.default.removeItem(at: out)
guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
    print("can't export"); exit(1)
}
try await export.export(to: out, as: .mp4)
print("\(out.lastPathComponent): \(pieces) pieces of sound over \(Int(end)) s of video")

// Trains HeadsUp's own sound classifier for one specific car chime (for example the seatbelt warning).
//
// Usage (on a Mac with Xcode):
//   swift Tools/ChimeModel/train.swift <data-dir> [esc50-dir] [output.mlmodel]
//
// <data-dir> must contain:
//   seatbelt_chime/   recordings of the chime (wav, m4a, caf, aiff). 20+ clips of 1–3 s, phone mic inside the car.
//   background/       the same car without the chime: engine idling, driving, indicator, radio, talking. A few minutes.
// [esc50-dir]  optional: the unzipped ESC-50 dataset (github.com/karolpiczak/ESC-50, CC BY-NC 3.0). Some of its
//              categories are added to `background` so the model also learns what the chime is NOT.
// [output]     default: CarPilot/Engine/SeatbeltChime.mlmodel. Xcode compiles it into the app automatically and
//              ChimeClassifier.swift picks it up.
//
// 20 % of the chime and background files are held back and only used for the test at the end.

import CreateML
import Foundation

let fm = FileManager.default
let args = CommandLine.arguments
guard args.count >= 2 else {
    print("usage: swift train.swift <data-dir> [esc50-dir] [output.mlmodel]")
    exit(1)
}
let dataDir = URL(fileURLWithPath: args[1])
let escDir = args.count >= 3 && !args[2].isEmpty ? URL(fileURLWithPath: args[2]) : nil
let output = URL(fileURLWithPath: args.count >= 4 ? args[3] : "CarPilot/Engine/SeatbeltChime.mlmodel")

let chimeLabel = "seatbelt_chime", backgroundLabel = "background"
let audioExtensions: Set<String> = ["wav", "m4a", "caf", "aif", "aiff", "mp3", "flac"]

/// ESC-50 categories that sound like a car cabin or could be confused with a chime.
let escCategories: Set<String> = [
    "engine", "rain", "wind", "clock_tick", "clock_alarm", "church_bells", "keyboard_typing", "mouse_click",
    "door_wood_knock", "breathing", "coughing", "laughing", "footsteps", "car_horn", "siren", "train", "crickets",
]

func audioFiles(in dir: URL) -> [URL] {
    guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
    return items.filter { audioExtensions.contains($0.pathExtension.lowercased()) }.sorted { $0.path < $1.path }
}

var chimes = audioFiles(in: dataDir.appendingPathComponent(chimeLabel))
var backgrounds = audioFiles(in: dataDir.appendingPathComponent(backgroundLabel))
guard chimes.count >= 5 else {
    print("Need at least 5 chime recordings in \(dataDir.appendingPathComponent(chimeLabel).path) (found \(chimes.count)).")
    exit(1)
}

var esc: [URL] = []
if let escDir {
    let csv = (try? String(contentsOf: escDir.appendingPathComponent("meta/esc50.csv"), encoding: .utf8)) ?? ""
    for line in csv.split(separator: "\n").dropFirst() {
        let cols = line.split(separator: ",")
        guard cols.count >= 4, escCategories.contains(String(cols[3])) else { continue }
        esc.append(escDir.appendingPathComponent("audio").appendingPathComponent(String(cols[0])))
    }
}

// Deterministic shuffle, so runs are repeatable.
struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state }
}
var seeded = SeededRNG(state: 42)
chimes.shuffle(using: &seeded)
backgrounds.shuffle(using: &seeded)
esc.shuffle(using: &seeded)
// Keep the classes roughly balanced: at most 4 ESC-50 clips per chime recording.
esc = Array(esc.prefix(max(60, chimes.count * 4)))

func split(_ files: [URL]) -> (train: [URL], test: [URL]) {
    let n = files.count >= 5 ? max(1, files.count / 5) : 0
    return (Array(files.dropFirst(n)), Array(files.prefix(n)))
}
let (chimeTrain, chimeTest) = split(chimes)
let (bgTrain, bgTest) = split(backgrounds)
let (escTrain, escTest) = split(esc)

// Lay out labelled folders for Create ML.
let work = fm.temporaryDirectory.appendingPathComponent("headsup-chime-\(UUID().uuidString)")
func stage(_ files: [URL], label: String, into root: URL) throws {
    let dir = root.appendingPathComponent(label)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    for (i, f) in files.enumerated() {
        try fm.copyItem(at: f, to: dir.appendingPathComponent("\(i)-\(f.lastPathComponent)"))
    }
}
let trainDir = work.appendingPathComponent("train"), testDir = work.appendingPathComponent("test")
try stage(chimeTrain, label: chimeLabel, into: trainDir)
try stage(bgTrain + escTrain, label: backgroundLabel, into: trainDir)
try stage(chimeTest, label: chimeLabel, into: testDir)
try stage(bgTest + escTest, label: backgroundLabel, into: testDir)
defer { try? fm.removeItem(at: work) }

print("Training: \(chimeTrain.count) chime, \(bgTrain.count) car background, \(escTrain.count) ESC-50 background files")
print("Test:     \(chimeTest.count) chime, \(bgTest.count + escTest.count) background files")

let parameters = MLSoundClassifier.ModelParameters(
    validation: .split(strategy: .automatic),
    maxIterations: 40,
    overlapFactor: 0.5
)
let classifier = try MLSoundClassifier(trainingData: .labeledDirectories(at: trainDir), parameters: parameters)
print(String(format: "Training accuracy:   %.1f %%", (1 - classifier.trainingMetrics.classificationError) * 100))
print(String(format: "Validation accuracy: %.1f %%", (1 - classifier.validationMetrics.classificationError) * 100))

if !chimeTest.isEmpty {
    let test = classifier.evaluation(on: .labeledDirectories(at: testDir))
    print(String(format: "Test accuracy:       %.1f %%  (files never seen in training)", (1 - test.classificationError) * 100))
    print(test.confusion)
}

let metadata = MLModelMetadata(
    author: "HeadsUp team",
    shortDescription: "Recognises one specific car chime (\(chimeLabel)) versus background. For SNClassifySoundRequest(mlModel:).",
    version: "1")
try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
try classifier.write(to: output, metadata: metadata)
print("Wrote \(output.path)")

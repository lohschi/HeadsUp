#!/usr/bin/env swift
// HeadsUp accuracy check: runs Apple's built-in sound classifier on labelled audio clips and reports, as Markdown,
// how often each sound is detected and how often background clips cause false alarms.
//
// Usage:
//   swift Tools/accuracy/accuracy.swift <clips-folder> [--out report.md]
//
// <clips-folder> holds one subfolder per expected sound, named after SoundKind's raw values
// (siren, train, screech, horn, reversing, bike, shout, people) plus "background" for clips that should trigger
// nothing (traffic, speech, music, rain, ...). Any audio format Core Audio reads works (wav, aiff, m4a, mp3, caf).
//
// It uses the same rule as the app: a clip counts as "detected as X" if at least one 1-second analysis window
// (50% overlap) has a classifier label that maps to X with confidence at or above X's threshold.
// This runs on the Mac with clean recordings, not through an iPhone microphone in a moving car, so treat the
// numbers as an upper bound for in-car performance.

import AVFoundation
import Foundation
import SoundAnalysis

// MARK: Copied from CarPilot/Model/SoundKind.swift (classifierLabels, urgency, minConfidence).
// Keep in sync with the app: if those change there, change them here.

enum Kind: String, CaseIterable {
    case siren, train, screech, horn, reversing, bike, shout, people

    var critical: Bool { [.siren, .train, .screech].contains(self) }

    var labels: [String] {
        switch self {
        case .siren: return ["siren", "ambulance_siren", "police_siren", "fire_engine_siren", "civil_defense_siren", "emergency_vehicle"]
        case .train: return ["train_horn", "train_whistle"]
        case .screech: return ["vehicle_skidding"]
        case .horn: return ["car_horn", "air_horn"]
        case .reversing: return ["reverse_beeps"]
        case .bike: return ["bicycle_bell"]
        case .shout: return ["shout", "yell", "screaming", "children_shouting"]
        case .people: return ["crowd", "chatter", "cheering"]
        }
    }

    /// Critical sounds show earlier (0.45), the rest at 0.6.
    var minConfidence: Double { critical ? 0.45 : 0.6 }

    static let byLabel: [String: Kind] = {
        var m: [String: Kind] = [:]
        for k in allCases { for l in k.labels { m[l] = k } }
        return m
    }()
}

// MARK: Analysis

final class Collector: NSObject, SNResultsObserving {
    var fired: [Kind: Double] = [:]   // best confidence per kind over the clip
    var windows = 0
    var error: Error?

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let r = result as? SNClassificationResult else { return }
        windows += 1
        for c in r.classifications {
            guard let k = Kind.byLabel[c.identifier], c.confidence >= k.minConfidence else { continue }
            fired[k] = max(fired[k] ?? 0, c.confidence)
        }
    }
    func request(_ request: SNRequest, didFailWithError error: Error) { self.error = error }
}

/// Same window choice as LiveListener: about 1 s, 50% overlap.
func makeRequest() throws -> SNClassifySoundRequest {
    let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
    switch request.windowDurationConstraint {
    case .durationRange(let r):
        let s = min(max(1.0, r.start.seconds), r.end.seconds)
        request.windowDuration = CMTime(seconds: s, preferredTimescale: 48_000)
    case .enumeratedDurations(let options):
        if let best = options.min(by: { abs($0.seconds - 1) < abs($1.seconds - 1) }) { request.windowDuration = best }
    @unknown default: break
    }
    request.overlapFactor = 0.5
    return request
}

func analyze(_ url: URL) throws -> Collector {
    let analyzer = try SNAudioFileAnalyzer(url: url)
    let collector = Collector()
    try analyzer.add(try makeRequest(), withObserver: collector)
    analyzer.analyze()
    if let e = collector.error { throw e }
    return collector
}

// MARK: Main

var args = Array(CommandLine.arguments.dropFirst())

// --check-labels: list mapping labels that Apple's classifier doesn't know (they would never fire).
if args.first == "--check-labels" {
    let known = Set((try makeRequest()).knownClassifications)
    print("Classifier knows \(known.count) labels.")
    var missing = 0
    for k in Kind.allCases {
        for l in k.labels where !known.contains(l) { print("  \(k.rawValue): \"\(l)\" is not a classifier label"); missing += 1 }
    }
    print(missing == 0 ? "All mapping labels exist." : "\(missing) mapping label(s) don't exist.")
    exit(0)
}
var outPath: String?
if let i = args.firstIndex(of: "--out"), i + 1 < args.count { outPath = args[i + 1]; args.removeSubrange(i...(i + 1)) }
guard let root = args.first else {
    FileHandle.standardError.write("usage: swift accuracy.swift <clips-folder> [--out report.md]\n".data(using: .utf8)!)
    exit(2)
}

let fm = FileManager.default
let rootURL = URL(fileURLWithPath: root)
let audioExt: Set<String> = ["wav", "aif", "aiff", "caf", "m4a", "mp3", "flac"]
let groups = ((try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
    .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    .map(\.lastPathComponent)
    .filter { Kind(rawValue: $0) != nil || $0 == "background" }
    .sorted { a, b in
        // Kinds in the app's order, background last.
        let ia = Kind.allCases.firstIndex { $0.rawValue == a } ?? 99, ib = Kind.allCases.firstIndex { $0.rawValue == b } ?? 99
        return ia < ib
    }
guard !groups.isEmpty else {
    FileHandle.standardError.write("No subfolders named after a sound kind or \"background\" in \(root)\n".data(using: .utf8)!)
    exit(1)
}

struct Row { var clips = 0; var failed = 0; var firedCount: [Kind: Int] = [:]; var none = 0 }
var rows: [String: Row] = [:]

for group in groups {
    let dir = rootURL.appendingPathComponent(group)
    let files = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
        .filter { audioExt.contains($0.pathExtension.lowercased()) }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    var row = Row()
    for f in files {
        do {
            let c = try analyze(f)
            row.clips += 1
            if c.fired.isEmpty { row.none += 1 }
            for k in c.fired.keys { row.firedCount[k, default: 0] += 1 }
        } catch {
            row.failed += 1
            FileHandle.standardError.write("skip \(group)/\(f.lastPathComponent): \(error.localizedDescription)\n".data(using: .utf8)!)
        }
    }
    rows[group] = row
    FileHandle.standardError.write("\(group): \(row.clips) clips\n".data(using: .utf8)!)
}

func pct(_ n: Int, _ d: Int) -> String { d == 0 ? "–" : String(format: "%.0f%%", 100 * Double(n) / Double(d)) }

var md = "# HeadsUp classifier accuracy\n\n"
let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
md += "Measured \(df.string(from: Date())) on macOS with Apple's `SNClassifierIdentifier.version1`, "
md += "using the app's label mapping and thresholds (critical sounds 0.45, others 0.6), 1 s windows with 50% overlap. "
md += "A clip counts as detected if any window fires. Clean recordings, not in-car audio.\n\n"

md += "## Detection rate per sound\n\n| Sound | Clips | Detected | Rate |\n| --- | ---: | ---: | ---: |\n"
for g in groups where g != "background" {
    let r = rows[g]!, k = Kind(rawValue: g)!
    md += "| \(g) | \(r.clips) | \(r.firedCount[k] ?? 0) | \(pct(r.firedCount[k] ?? 0, r.clips)) |\n"
}
if let bg = rows["background"] {
    let alarms = bg.clips - bg.none
    md += "\n## False alarms on background clips\n\n"
    md += "\(alarms) of \(bg.clips) background clips (\(pct(alarms, bg.clips))) triggered at least one sound.\n\n"
    if alarms > 0 {
        md += "| Triggered sound | Background clips |\n| --- | ---: |\n"
        for k in Kind.allCases where (bg.firedCount[k] ?? 0) > 0 { md += "| \(k.rawValue) | \(bg.firedCount[k]!) |\n" }
    }
}

let shownKinds = Kind.allCases.filter { k in rows.values.contains { ($0.firedCount[k] ?? 0) > 0 } || groups.contains(k.rawValue) }
md += "\n## Confusion table\n\nShare of clips in each row (expected sound) in which each column's sound fired at least once. "
md += "A clip can fire more than one sound, so rows can add up to more than 100%.\n\n"
md += "| Expected \\ fired | " + shownKinds.map(\.rawValue).joined(separator: " | ") + " | nothing |\n"
md += "| --- |" + String(repeating: " ---: |", count: shownKinds.count + 1) + "\n"
for g in groups {
    let r = rows[g]!
    md += "| \(g) (\(r.clips)) | " + shownKinds.map { pct(r.firedCount[$0] ?? 0, r.clips) }.joined(separator: " | ") + " | \(pct(r.none, r.clips)) |\n"
}
let total = rows.values.reduce(0) { $0 + $1.clips }, failed = rows.values.reduce(0) { $0 + $1.failed }
md += "\nTotal: \(total) clips analysed" + (failed > 0 ? ", \(failed) could not be read" : "") + ".\n"

if let outPath { try md.write(toFile: outPath, atomically: true, encoding: .utf8) }
print(md)

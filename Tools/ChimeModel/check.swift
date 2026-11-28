// Runs a trained chime model over audio files the same way the app does (SNClassifySoundRequest(mlModel:)),
// and prints for each file in how many windows the chime was found.
//
// Usage: swift Tools/ChimeModel/check.swift CarPilot/Engine/SeatbeltChime.mlmodel <audio files...>

import CoreML
import Foundation
import SoundAnalysis

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("usage: swift check.swift <model.mlmodel> <audio files...>")
    exit(1)
}
let compiled = try MLModel.compileModel(at: URL(fileURLWithPath: args[1]))
let model = try MLModel(contentsOf: compiled)

final class Collector: NSObject, SNResultsObserving {
    var windows = 0, hits = 0, best = 0.0
    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let r = result as? SNClassificationResult else { return }
        windows += 1
        let c = r.classification(forIdentifier: "seatbelt_chime")?.confidence ?? 0
        best = max(best, c)
        if c >= 0.4 { hits += 1 }  // same threshold as SoundKind.chime.minConfidence
    }
}

for path in args.dropFirst(2) {
    let request = try SNClassifySoundRequest(mlModel: model)
    request.overlapFactor = 0.5
    let analyzer = try SNAudioFileAnalyzer(url: URL(fileURLWithPath: path))
    let collector = Collector()
    try analyzer.add(request, withObserver: collector)
    analyzer.analyze()
    print(String(format: "%@  chime in %d of %d windows, best %.2f", (path as NSString).lastPathComponent, collector.hits, collector.windows, collector.best))
}

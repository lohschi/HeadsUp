// Runs Apple's built-in sound classifier (the one HeadsUp uses) over a WAV file.
// Output: CSV lines "start_seconds,label,confidence" for the top 5 labels of each 1 s window (50% overlap).
import Foundation
import SoundAnalysis
import AVFoundation

final class Collector: NSObject, SNResultsObserving {
    var lines: [String] = []
    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let r = result as? SNClassificationResult else { return }
        let t = r.timeRange.start.seconds
        for c in r.classifications.prefix(5) where c.confidence >= 0.05 {
            lines.append(String(format: "%.2f,%@,%.3f", t, c.identifier, c.confidence))
        }
    }
    func request(_ request: SNRequest, didFailWithError error: Error) { fputs("error: \(error)\n", stderr) }
}

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let analyzer = try SNAudioFileAnalyzer(url: url)
let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
request.windowDuration = CMTime(seconds: 1.0, preferredTimescale: 48000)
request.overlapFactor = 0.5
let collector = Collector()
try analyzer.add(request, withObserver: collector)
analyzer.analyze()
print("start,label,confidence")
print(collector.lines.joined(separator: "\n"))

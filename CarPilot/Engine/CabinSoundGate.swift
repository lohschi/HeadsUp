import QuartzCore

/// Holds back cabin sounds until they have kept going for a while.
///
/// A turn signal ticks during every turn, so a tick alone means nothing. Ticking without a pause for more than
/// 20 seconds means it was probably left on. Chimes and engine knocking need a few seconds too, so one beep from
/// a phone or one knock on the dashboard does not raise an alert. The times are in `SoundKind.minimumRun`.
///
/// Outside sounds pass through unchanged.
struct CabinSoundGate {
    private struct Run {
        var start: Double
        var lastHeard: Double
    }

    private var runs: [SoundKind: Run] = [:]

    /// Returns the detections that should be shown now. Call once per classifier result.
    mutating func filter(_ detections: [SoundKind: Double], at now: Double = CACurrentMediaTime()) -> [SoundKind: Double] {
        var out = detections
        for kind in SoundKind.allCases {
            guard let needed = kind.minimumRun else { continue }
            if detections[kind] != nil {
                var run = runs[kind] ?? Run(start: now, lastHeard: now)
                if now - run.lastHeard > kind.maximumGap { run.start = now }  // a pause: start counting again
                run.lastHeard = now
                runs[kind] = run
                if now - run.start < needed { out[kind] = nil }
            } else if let run = runs[kind], now - run.lastHeard > kind.maximumGap {
                runs[kind] = nil
            }
        }
        return out
    }

    /// How long a cabin sound has been going without a pause, or nil when it is not heard.
    func runLength(of kind: SoundKind, at now: Double = CACurrentMediaTime()) -> Double? {
        guard let run = runs[kind], now - run.lastHeard <= kind.maximumGap else { return nil }
        return run.lastHeard - run.start
    }

    mutating func reset() { runs = [:] }
}

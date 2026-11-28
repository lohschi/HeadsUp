import WatchKit

/// A vibration pattern: haptic types with the pause before each one. Documented in README-watch.md.
struct HapticPattern {
    struct Step {
        let delay: Double  // seconds before this haptic
        let type: WKHapticType
    }

    let steps: [Step]

    init(_ steps: [(Double, WKHapticType)]) { self.steps = steps.map { Step(delay: $0.0, type: $0.1) } }

    var duration: Double { steps.reduce(0) { $0 + $1.delay } + 0.4 }

    /// Each sound has its own rhythm, so it can be told apart without looking.
    /// Pauses are at least 0.3 s: the Taptic Engine drops haptics that come closer together.
    static func forKind(_ kind: String) -> HapticPattern {
        switch kind {
        // Critical: strong, repeated until acknowledged or gone.
        case "siren": return HapticPattern([(0, .directionUp), (0.5, .directionDown), (0.5, .directionUp), (0.5, .directionDown)])  // wail up and down
        case "train": return HapticPattern([(0, .notification), (1.0, .notification), (1.0, .notification)])  // three long blasts
        case "screech": return HapticPattern([(0, .failure), (0.6, .failure)])  // two harsh bursts
        case "help": return HapticPattern([(0, .failure), (0.35, .failure), (0.35, .failure)])  // three urgent bursts
        // Warnings: one short pattern.
        case "horn": return HapticPattern([(0, .stop), (0.3, .stop)])  // honk-honk
        case "reversing": return HapticPattern([(0, .start), (0.5, .start), (0.5, .start)])  // beep, beep, beep
        case "bike": return HapticPattern([(0, .success)])  // ring-a-ding
        case "shout": return HapticPattern([(0, .retry)])  // three quick taps
        case "people": return HapticPattern([(0, .navigationGenericManeuver)])  // one soft nudge
        // Inside the car.
        case "turnSignal": return HapticPattern([(0, .click), (0.3, .start), (0.6, .click), (0.3, .start)])  // tick-tock, tick-tock
        case "chime": return HapticPattern([(0, .directionDown), (0.7, .directionDown)])  // ding-dong
        case "engineKnock": return HapticPattern([(0, .retry), (0.45, .retry)])  // knock-knock
        default: return HapticPattern([(0, .notification)])
        }
    }

    /// After a critical pattern: one turn haptic for a sound clearly on the left or right.
    static func directionCue(bearing: Double?) -> HapticPattern? {
        guard let b = bearing else { return nil }
        if b >= 30 && b <= 150 { return HapticPattern([(0.6, .navigationRightTurn)]) }
        if b >= 210 && b <= 330 { return HapticPattern([(0.6, .navigationLeftTurn)]) }
        return nil
    }
}

/// Plays the pattern for the current alert. Critical alerts repeat until acknowledged, gone, or 2 minutes passed.
@MainActor
final class HapticPlayer {
    /// Pause between repetitions of a critical pattern.
    static let repeatPause = 1.6
    static let maxRepeatTime = 120.0

    private var task: Task<Void, Never>?
    private(set) var playingID: Int?

    func play(_ alert: WatchAlert) {
        guard playingID != alert.id else { return }
        stop()
        playingID = alert.id
        let pattern = HapticPattern.forKind(alert.kind)
        let cue = alert.isCritical ? HapticPattern.directionCue(bearing: alert.bearing) : nil
        let repeats = alert.isCritical
        task = Task { @MainActor in
            let started = Date()
            repeat {
                await Self.run(pattern)
                if let cue { await Self.run(cue) }
                guard repeats, !Task.isCancelled else { break }
                try? await Task.sleep(nanoseconds: UInt64(Self.repeatPause * 1e9))
            } while !Task.isCancelled && Date().timeIntervalSince(started) < Self.maxRepeatTime
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        playingID = nil
    }

    /// Plays one pattern once, for the test list on the watch.
    func preview(kind: String) {
        stop()
        task = Task { @MainActor in await Self.run(HapticPattern.forKind(kind)) }
    }

    private static func run(_ pattern: HapticPattern) async {
        for step in pattern.steps {
            if step.delay > 0 { try? await Task.sleep(nanoseconds: UInt64(step.delay * 1e9)) }
            if Task.isCancelled { return }
            WKInterfaceDevice.current().play(step.type)
        }
    }
}

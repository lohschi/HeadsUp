import Foundation

/// Learns which sounds are normal where the user is right now, so that ongoing background (chatter in a bar, an
/// office printer, a train) stops popping up while anything new or anything that stands out still does.
///
/// For every classifier label it keeps how much of the recent time the label was present (its "presence", 0–1) and
/// how loud the room was while it was present. A label counts as **usual here** when it was present at least a
/// quarter of the last couple of minutes **and was going on just before** (in most of the 10 s before the last 2.5 s).
/// So after a conversation in a quiet office ends, the next remark counts again right away. A usual sound is still reported when it **stands out**: clearly louder
/// than it usually is here (someone talking right next to you in a bar).
///
/// When the whole scene changes (you walk from a quiet street into a café), it learns quickly for 30 s, so the new
/// place doesn't flood the screen. Some sounds are never learned away: alarms, sirens, screams, glass, bangs,
/// a baby crying and water running. They matter most when they keep going.
///
/// Runs on the main thread, fed with every classifier result.
final class SceneBaseline {
    enum Assessment: Equatable {
        /// Not enough history yet: decide as if there were no baseline.
        case warmingUp
        /// Never learned away.
        case protected
        /// Not usual here: report it.
        case unusual(presence: Double)
        /// Usual here, but much louder than usual now: report it.
        case standsOut(by: Double)
        /// Usual here: don't report it.
        case usual(presence: Double)
    }

    /// Present at least this share of the recent time = usual here...
    var usualPresence = 0.25
    /// ...as long as it was going on just before (share of the results 10 s to 2.5 s ago). Looking at the time just
    /// before, not at the sound itself, means a remark after a quiet moment always counts as new.
    var ongoingShare = 0.5
    /// Louder than the label's usual level by this many dB = stands out.
    var standOutMargin = 9.0

    /// Slow memory (about 2 minutes), and fast memory used to notice a scene change and to relearn.
    private let slowTau = 120.0
    private let fastTau = 6.0
    private let relearnTau = 12.0
    private let warmUp = 20.0

    private struct Stat {
        var slow = 0.0
        var fast = 0.0
        /// Typical loudness (dB) while present, learned at the slow rate.
        var level: Double?
    }

    private var stats: [String: Stat] = [:]
    /// The labels present in each result of the last 12 s.
    private var recent: [(time: Date, present: Set<String>)] = []
    private var started: Date?
    private var lastUpdate: Date?
    private var slowFloor: Double?
    private var changeSince: Date?
    private(set) var relearnUntil: Date?

    init(now: Date = Date()) { started = now; relearnUntil = now.addingTimeInterval(30) }

    /// Forget everything, as if the app just started here.
    func reset(now: Date = Date()) {
        stats.removeAll()
        recent.removeAll()
        started = now
        lastUpdate = nil
        slowFloor = nil
        changeSince = nil
        relearnUntil = now.addingTimeInterval(30)
    }

    var isLearningFast: Bool { relearnUntil.map { Date() < $0 } ?? false }

    /// Labels that are never learned away.
    static func isProtected(_ label: String) -> Bool {
        guard let c = SoundCategory.forClassifierLabel(label) else { return false }
        switch c {
        case .alarm, .siren, .scream, .glass, .bang, .baby, .water, .fireAlarm, .coAlarm, .smokeBattery: return true
        default: return false
        }
    }

    /// Feeds one classifier result. `peak` is the loudest level (dB) of the last second, `floor` the background.
    func update(labels: [String: Double], peak: Double, floor: Double, now: Date = Date()) {
        let dt = min(2.0, lastUpdate.map { now.timeIntervalSince($0) } ?? 0.5)
        lastUpdate = now
        guard dt > 0 else { return }
        let relearning = relearnUntil.map { now < $0 } ?? false
        let slowRate = 1 - exp(-dt / (relearning ? relearnTau : slowTau))
        let fastRate = 1 - exp(-dt / fastTau)

        let present = Set(labels.filter { $0.value >= 0.3 }.map(\.key))
        recent.append((now, present))
        recent.removeAll { now.timeIntervalSince($0.time) > 12 }
        for label in present where stats[label] == nil { stats[label] = Stat() }
        for (label, var s) in stats {
            let x = present.contains(label) ? 1.0 : 0.0
            s.slow += (x - s.slow) * slowRate
            s.fast += (x - s.fast) * fastRate
            if x == 1 { s.level = s.level.map { $0 + (peak - $0) * slowRate * 2 } ?? peak }
            if s.slow < 0.003 && s.fast < 0.003 { stats[label] = nil } else { stats[label] = s }
        }
        slowFloor = slowFloor.map { $0 + (floor - $0) * slowRate } ?? floor

        // A new place: many labels appear or disappear at once and stay that way, or the background level jumps.
        // Then learn fast for 30 s instead of reporting the whole new place as unusual.
        // An alarm or a scream is an event, not a new place: don't relearn while one is heard.
        guard let started, now.timeIntervalSince(started) >= warmUp, !relearning, !present.contains(where: Self.isProtected) else {
            changeSince = nil
            return
        }
        let shift = stats.filter { !Self.isProtected($0.key) && $0.key != "silence" }.values.map { abs($0.fast - $0.slow) }.reduce(0, +)
        let floorJump = abs(floor - (slowFloor ?? floor))
        // 1.0: about one dominant sound (constant chatter) starting or stopping; label flicker in a steady place stays below.
        if shift >= 1.0 || floorJump >= 10 {
            if changeSince == nil { changeSince = now }
            if let since = changeSince, now.timeIntervalSince(since) >= 8 {
                relearnUntil = now.addingTimeInterval(30)
                changeSince = nil
                AppModel.log(String(format: "scene changed (shift %.1f, background %+.0f dB): relearning for 30 s", shift, floor - (slowFloor ?? floor)))
            }
        } else {
            changeSince = nil
        }
    }

    /// Whether a sound with this label, heard now at `peak` dB, should be reported.
    func assess(label: String, peak: Double, now: Date = Date()) -> Assessment {
        if Self.isProtected(label) { return .protected }
        guard let started, now.timeIntervalSince(started) >= warmUp else { return .warmingUp }
        guard let s = stats[label], s.slow >= usualPresence, ongoing(label, now: now) >= ongoingShare else {
            return .unusual(presence: stats[label]?.slow ?? 0)
        }
        if let usual = s.level, peak - usual >= standOutMargin { return .standsOut(by: peak - usual) }
        return .usual(presence: s.slow)
    }

    /// Share of the results from 10 s to 2.5 s ago in which the label was present.
    private func ongoing(_ label: String, now: Date) -> Double {
        let window = recent.filter { let age = now.timeIntervalSince($0.time); return age >= 2.5 && age <= 10 }
        guard !window.isEmpty else { return 0 }
        return Double(window.filter { $0.present.contains(label) }.count) / Double(window.count)
    }

    /// The sounds that are usual here, most present first, for the menu and for Gemini.
    func usualLabels(limit: Int = 4) -> [(label: String, presence: Double)] {
        let now = Date()
        return stats.filter { $0.value.slow >= usualPresence && ongoing($0.key, now: now) >= ongoingShare && $0.key != "silence" && !Self.isProtected($0.key) }
            .sorted { $0.value.slow > $1.value.slow }
            .prefix(limit)
            .map { ($0.key, $0.value.slow) }
    }

    /// Share of the recent time that was quiet (the classifier said "silence").
    var quietShare: Double { stats["silence"]?.slow ?? 0 }

    /// One sentence about the place, for Gemini.
    func description() -> String? {
        guard let started, Date().timeIntervalSince(started) >= warmUp else { return nil }
        let usual = usualLabels()
        if usual.isEmpty {
            return quietShare > 0.5
                ? "The place is quiet (silent \(Int(quietShare * 100)) % of the last minutes), so a voice or knock nearby stands out."
                : "No sound has been constant here in the last minutes."
        }
        let list = usual.map { "\($0.label.replacingOccurrences(of: "_", with: " ")) \(Int($0.presence * 100)) % of the time" }.joined(separator: ", ")
        return "Usual background here over the last minutes: \(list). Treat that steady background as not relevant; only report what is new or clearly stands out from it."
    }
}

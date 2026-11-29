import Combine
import UIKit

/// The sounds heard on this drive, newest first, for CarPlay's "Recent" list (and the CarPlay preview).
/// Looks at the engine once a second: each sound the first time it shows on the map, and every Gemini answer from the
/// sensor box (GeminiNearby): the other sounds it named ("Dog barking") and what was said.
final class RecentSounds: ObservableObject {
    struct Entry: Identifiable {
        let id: Int
        /// "Siren", "Dog barking" or the words said, in quotes.
        let title: String
        /// "Behind left", "Inside the car", "Around", "Nearby" or the language of the words.
        let place: String
        let symbol: String
        /// A HeadsUp sound (coloured like on the map), or nil for Gemini's other sounds and speech.
        let kind: SoundKind?
        let time: Date
        /// Repeats with the same key within `merge` are one row.
        let key: String

        var color: UIColor { kind.map(Palette.color(for:)) ?? Palette.muted }
    }

    static let shared = RecentSounds(engine: .shared)

    @Published private(set) var entries: [Entry] = []

    private let engine: SoundEngine
    private var seen: Set<Int> = []
    private var lastNearby = 0
    private var nextID = 0
    private var timer: AnyCancellable?
    private static let keep = 20
    private static let merge: TimeInterval = 30

    private init(engine: SoundEngine) {
        self.engine = engine
    }

    /// Safe to call more than once.
    func start() {
        guard timer == nil else { return }
        timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.look() }
    }

    private func look() {
        for ev in engine.events where ev.isVisible && !seen.contains(ev.id) {
            seen.insert(ev.id)
            let place = ev.kind.isInCabin ? "Inside the car" : ev.bearing.map(Direction.sector) ?? "Around"
            add(title: ev.displayLabel, place: place, symbol: ev.displaySymbol, kind: ev.colorKind, key: "kind:\(ev.displayLabel)")
        }
        if let n = engine.nearby, n.id != lastNearby {
            lastNearby = n.id
            for s in n.otherSounds {
                add(title: s.label, place: "Nearby", symbol: Self.symbol(category: s.category), kind: nil, key: "label:\(s.label.lowercased())")
            }
            let words = n.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty {
                add(title: "\u{201C}\(words)\u{201D}", place: n.language.isEmpty ? "Speech" : n.language, symbol: "quote.bubble",
                    kind: nil, key: "words:\(words.lowercased())")
            }
        }
        if entries.count > Self.keep { entries.removeLast(entries.count - Self.keep) }
        if seen.count > 500 { seen = [] }
    }

    /// The same sound again within 30 s is one row: a horn honked three times is one horn.
    private func add(title: String, place: String, symbol: String, kind: SoundKind?, key: String) {
        var place = place
        var id: Int
        if let i = entries.firstIndex(where: { $0.key == key && Date().timeIntervalSince($0.time) < Self.merge }) {
            let known = entries.remove(at: i)
            id = known.id
            if place == "Around" { place = known.place }  // keep a known direction
        } else {
            nextID += 1
            id = nextID
        }
        entries.insert(Entry(id: id, title: title, place: place, symbol: symbol, kind: kind, time: Date(), key: key), at: 0)
    }

    /// An SF Symbol for one of Gemini's sound categories (HeadsUpSensor/GeminiScene.swift).
    static func symbol(category: String) -> String {
        switch category {
        case "speech": return "person.wave.2.fill"
        case "music": return "music.note"
        case "animal": return "pawprint.fill"
        case "vehicle": return "car.fill"
        case "water": return "drop.fill"
        case "nature": return "leaf.fill"
        case "impact": return "burst.fill"
        case "electronic": return "bell.fill"
        case "household", "machine_tool": return "wrench.and.screwdriver.fill"
        default: return "waveform"
        }
    }

    /// "Just now", "3 min ago", "1 h ago".
    static func ago(_ time: Date, now: Date = Date()) -> String {
        let s = Int(now.timeIntervalSince(time))
        if s < 60 { return "Just now" }
        if s < 3600 { return "\(s / 60) min ago" }
        return "\(s / 3600) h ago"
    }
}

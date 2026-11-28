import Foundation

/// What Google Gemini heard on the sensor box, as the display keeps it: every sound Gemini named (not only HeadsUp's
/// sound kinds), what was said, and whether the car is driving. Comes from the HeadsUp Sensor's `EarScene` message
/// (about every 3 s while it has a Gemini key), or from the source iPhone's scene in Mirror mode.
///
/// Gemini's sounds that are one of HeadsUp's kinds (siren, horn, …) also become sounds on the map, with the sensor
/// pod's direction (SoundEngine.ingestGemini). The rest only shows as text: the latest words in the alert panel's
/// "All clear" state and everything in CarPlay's Recent list.
struct GeminiNearby: Equatable {
    struct Sound: Equatable {
        let label: String
        let category: String
        let kind: SoundKind?
    }

    /// Counts up with each Gemini answer, so lists add an answer only once (mirrors get the same one 10× a second).
    let id: Int
    let sounds: [Sound]
    let transcript: String
    let language: String
    let driving: Bool
    /// When the display got it.
    let time: Date

    /// Background that is always there in a car: not worth a line in Recent or the alert panel.
    static let backgroundCategories: Set<String> = ["engine", "road", "wind_weather", "silence"]

    /// Gemini sounds worth showing as text: no HeadsUp kind (those are on the map already) and not background.
    var otherSounds: [Sound] {
        sounds.filter { $0.kind == nil && !Self.backgroundCategories.contains($0.category) }
    }

    /// The words said, in quotes, or nil.
    var quote: String? {
        let words = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? nil : "\u{201C}\(words)\u{201D}"
    }

    /// Up to two of the other sounds, or nil.
    var othersLine: String? {
        let names = otherSounds.prefix(2).map(\.label)
        return names.isEmpty ? nil : names.joined(separator: " · ")
    }

    /// Shown for this long after the answer; Gemini answers about every 3 s.
    static let showFor: TimeInterval = 10
    var isFresh: Bool { Date().timeIntervalSince(time) < Self.showFor }
}

extension GeminiNearby {
    init(_ scene: EarScene, id: Int) {
        self.init(id: id, sounds: scene.sounds.map { Sound(label: $0.label, category: $0.category, kind: $0.kind.flatMap(SoundKind.init)) },
                  transcript: scene.transcript, language: scene.language, driving: scene.driving, time: Date())
    }
}

/// `-fakeGemini` (simulator): an EarScene every 3 s as the HeadsUp Sensor would send it, so the display side can be
/// tried without the sensor's Gemini key. A short loop: talk, a siren, a dog, a horn.
enum FakeGemini {
    static let isEnabled = ProcessInfo.processInfo.arguments.contains("-fakeGemini")

    private static let script: [(sounds: [EarScene.Sound], transcript: String, language: String)] = [
        ([.init(label: "Engine rumble", category: "engine", loudness: "clear", kind: nil),
          .init(label: "Woman speaking", category: "speech", loudness: "clear", kind: nil)],
         "Wir sind gleich da, nur noch zwei Kreuzungen.", "German"),
        ([.init(label: "Engine rumble", category: "engine", loudness: "clear", kind: nil),
          .init(label: "Siren wailing", category: "siren_alarm", loudness: "loud", kind: SoundKind.siren.rawValue)],
         "", ""),
        ([.init(label: "Engine rumble", category: "engine", loudness: "clear", kind: nil),
          .init(label: "Dog barking", category: "animal", loudness: "clear", kind: nil)],
         "", ""),
        ([.init(label: "Road noise", category: "road", loudness: "clear", kind: nil),
          .init(label: "Car horn honking", category: "horn", loudness: "loud", kind: SoundKind.horn.rawValue)],
         "Pass auf, da vorne!", "German"),
    ]

    static func scene(_ step: Int) -> EarScene {
        let s = script[step % script.count]
        return EarScene(deviceID: "fake-gemini", name: "Fake sensor box", hubTime: PeerLink.now, clip: 3, sounds: s.sounds,
                        transcript: s.transcript, language: s.language, driving: true, summary: "")
    }
}

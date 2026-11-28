import Foundation

/// How urgently a sound needs the driver's attention.
enum Urgency: Int, Comparable {
    case high = 1
    case critical = 2

    static func < (a: Urgency, b: Urgency) -> Bool { a.rawValue < b.rawValue }
}

/// Whether a sound is getting closer or moving away.
enum Trend {
    case approaching, movingAway, steady

    /// Demo sounds have a real distance, live sounds only a loudness that rises or falls.
    func text(live: Bool) -> String {
        switch self {
        case .approaching: return live ? "getting louder" : "approaching"
        case .movingAway: return live ? "getting quieter" : "moving away"
        case .steady: return live ? "steady" : "not moving"
        }
    }
}

/// The sounds CarPilot shows. Each maps to one or more labels of Apple's built-in sound classifier.
///
/// The last three are sounds inside the car that deaf and older drivers often miss. They have no position on the map
/// (`isInCabin`) and only count once they keep going for a while, see `CabinSoundGate`.
enum SoundKind: String, CaseIterable, Identifiable {
    case siren, train, screech, horn, reversing, bike, shout, people
    /// Someone calling "Help!" / "Hilfe!": spotted by on-device speech recognition (KeywordSpotter), not the classifier.
    case help
    case turnSignal, chime, engineKnock

    var id: String { rawValue }

    /// Sounds from inside the car. They never get a direction or a spot on the map; they show as "around you".
    var isInCabin: Bool {
        switch self {
        case .turnSignal, .chime, .engineKnock: return true
        default: return false
        }
    }

    /// Cabin sounds only count after they have been heard this long without a pause (seconds).
    /// A turn signal ticks during every turn, so only a long run means it was left on.
    var minimumRun: Double? {
        switch self {
        case .turnSignal: return 20
        case .chime: return 3
        case .engineKnock: return 4
        default: return nil
        }
    }

    /// Longest pause that still counts as the same run. The classifier does not catch every tick.
    var maximumGap: Double {
        switch self {
        case .turnSignal: return 3
        default: return 2.5
        }
    }

    var label: String {
        switch self {
        case .siren: return "Siren"
        case .train: return "Train horn"
        case .screech: return "Screeching tyres"
        case .horn: return "Car horn"
        case .reversing: return "Reversing vehicle"
        case .bike: return "Bicycle bell"
        case .shout: return "Shout"
        case .people: return "People"
        case .help: return "Call for help"
        case .turnSignal: return "Turn signal on"
        case .chime: return "Warning chime"
        case .engineKnock: return "Engine knocking"
        }
    }

    /// One word for the small label next to the icon on CarPlay.
    var shortLabel: String {
        switch self {
        case .siren: return "Siren"
        case .train: return "Train"
        case .screech: return "Brakes"
        case .horn: return "Horn"
        case .reversing: return "Reversing"
        case .bike: return "Bike"
        case .shout: return "Shout"
        case .people: return "People"
        case .help: return "Help"
        case .turnSignal: return "Indicator"
        case .chime: return "Chime"
        case .engineKnock: return "Engine"
        }
    }

    var urgency: Urgency {
        switch self {
        case .siren, .train, .screech, .help: return .critical
        case .horn, .reversing, .bike, .shout, .people: return .high
        case .turnSignal, .chime, .engineKnock: return .high
        }
    }

    /// SF Symbol shown in bubbles, the alert and CarPlay lists.
    var symbol: String {
        switch self {
        case .siren: return "light.beacon.max.fill"
        case .train: return "train.side.front.car"
        case .screech: return "car.rear.and.tire.marks"
        case .horn: return "horn.blast.fill"
        case .reversing: return "truck.box.fill"
        case .bike: return "bicycle"
        case .shout: return "megaphone.fill"
        case .people: return "person.2.fill"
        case .help: return "sos"
        case .turnSignal: return "arrowshape.left.arrowshape.right.fill"
        case .chime: return "bell.and.waves.left.and.right.fill"
        case .engineKnock: return "engine.combustion.fill"
        }
    }

    /// Ripple speed on the map, per second.
    var rippleRate: Double {
        switch self {
        case .siren: return 2.4
        case .train: return 1.2
        case .screech: return 3.2
        case .horn: return 2.8
        case .reversing: return 2.0
        case .bike: return 2.0
        case .shout: return 2.2
        case .people: return 1.6
        case .help: return 2.4
        case .turnSignal: return 1.5
        case .chime: return 1.8
        case .engineKnock: return 2.0
        }
    }

    /// Loudness at 5 m in dB, used by the demo to work out how loud a simulated sound is.
    var demoDB: Double {
        switch self {
        case .siren: return 108
        case .train: return 112
        case .screech: return 98
        case .horn: return 102
        case .reversing: return 90
        case .bike: return 82
        case .shout: return 86
        case .people: return 80
        case .help: return 88
        // Cabin sounds have no distance: this is simply how loud they are inside the car.
        case .turnSignal: return 77
        case .chime: return 81
        case .engineKnock: return 79
        }
    }

    func hint(_ trend: Trend) -> String {
        switch self {
        case .siren:
            return trend == .movingAway ? "Moving away. Check before you continue" : "Make way: pull over to the right"
        case .train: return "Watch for the level crossing"
        case .screech: return "Hard braking nearby. Slow down"
        case .horn: return "Someone is honking. Check your mirrors"
        case .reversing: return "A vehicle is reversing nearby"
        case .bike: return "Cyclist close by. Check your blind spot"
        case .shout: return "Someone is shouting. Slow down"
        case .people: return "People nearby. Watch for pedestrians"
        case .help: return "Someone is calling for help. Stop safely and look"
        case .turnSignal: return "Indicator still on? Switch it off"
        case .chime: return "Check seatbelts, doors and warning lights"
        case .engineKnock: return "Ease off. Have the engine checked soon"
        }
    }

    /// Labels of `SNClassifierIdentifier.version1` that count as this sound.
    /// Plain "speech" is left out on purpose: passengers and the radio would trigger it all the time.
    var classifierLabels: [String] {
        switch self {
        case .siren: return ["siren", "ambulance_siren", "police_siren", "fire_engine_siren", "civil_defense_siren", "emergency_vehicle"]
        case .train: return ["train_horn", "train_whistle"]
        case .screech: return ["vehicle_skidding"]
        case .horn: return ["car_horn", "air_horn"]
        case .reversing: return ["reverse_beeps"]
        case .bike: return ["bicycle_bell"]
        case .shout: return ["shout", "yell", "screaming", "children_shouting"]
        case .people: return ["crowd", "chatter", "cheering"]
        case .help: return []  // a word, not a sound type: see KeywordSpotter
        case .turnSignal: return ["tick", "tick_tock", "click"]
        // "seatbelt_chime" comes from our own Create ML model (ChimeClassifier), not from Apple's classifier.
        case .chime: return ["beep", "chime", ChimeClassifier.chimeLabel]
        case .engineKnock: return ["engine_knocking"]
        }
    }

    /// Classifier confidence needed before the sound is shown. Critical sounds show earlier.
    var minConfidence: Double {
        // Cabin sounds must also keep going for a while (`minimumRun`), so a lower confidence is safe.
        if isInCabin { return self == .engineKnock ? 0.5 : 0.4 }
        switch urgency {
        case .critical: return 0.45
        case .high: return 0.6
        }
    }

    /// Second line of the alert for cabin sounds, instead of distance and trend.
    var cabinDetail: String? {
        switch self {
        case .turnSignal: return "Ticking for over 20 s"
        case .chime: return "Keeps chiming"
        case .engineKnock: return "Knocking from the engine"
        default: return nil
        }
    }

    static let byClassifierLabel: [String: SoundKind] = {
        var map: [String: SoundKind] = [:]
        for kind in SoundKind.allCases {
            for label in kind.classifierLabels { map[label] = kind }
        }
        return map
    }()
}

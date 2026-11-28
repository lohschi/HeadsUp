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
enum SoundKind: String, CaseIterable, Identifiable {
    case siren, train, screech, horn, reversing, bike, shout, people

    var id: String { rawValue }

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
        }
    }

    var urgency: Urgency {
        switch self {
        case .siren, .train, .screech: return .critical
        case .horn, .reversing, .bike, .shout, .people: return .high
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
        }
    }

    /// Classifier confidence needed before the sound is shown. Critical sounds show earlier.
    var minConfidence: Double {
        switch urgency {
        case .critical: return 0.45
        case .high: return 0.6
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

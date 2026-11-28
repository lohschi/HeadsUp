import SwiftUI

/// How much a sound matters to someone who can't hear it. Drives colour, how long the pop-up stays and the order.
enum Urgency: String, Codable, CaseIterable, Comparable {
    /// Emergency: a fire or CO alarm recognised by its beep rhythm. Bigger pop-up and a red glow around the screen.
    case info, important, urgent, emergency

    static func < (a: Urgency, b: Urgency) -> Bool { a.rank < b.rank }
    private var rank: Int {
        switch self {
        case .info: return 0
        case .important: return 1
        case .urgent: return 2
        case .emergency: return 3
        }
    }

    var color: Color {
        switch self {
        case .emergency: return Color(red: 0.86, green: 0.04, blue: 0.10)
        case .urgent: return Color(red: 0.92, green: 0.23, blue: 0.20)
        case .important: return Color(red: 0.96, green: 0.62, blue: 0.10)
        // Minor sounds are grey: there, but not asking for attention.
        case .info: return Color(white: 0.62)
        }
    }

    /// Seconds the pop-up stays on screen after the sound was last heard.
    var holdTime: TimeInterval {
        switch self {
        case .emergency: return 20
        case .urgent: return 15
        case .important: return 8
        case .info: return 5
        }
    }
}

/// The kinds of sounds HeadsUp for Mac reports. Gemini answers with one of these raw values.
enum SoundCategory: String, Codable, CaseIterable, Identifiable {
    case doorbell, knock, door, alarm, phone, voice, scream, baby, dog, cat, appliance, siren, horn, glass, bang, water, other
    /// Only from AlarmPatternDetector: the rhythm is the proof, so Gemini can't pick these on its own.
    case fireAlarm, coAlarm, smokeBattery

    var patternOnly: Bool { self == .fireAlarm || self == .coAlarm || self == .smokeBattery }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .doorbell: return "Doorbell"
        case .knock: return "Knocking"
        case .door: return "Door"
        case .alarm: return "Alarm"
        case .phone: return "Phone ringing"
        case .voice: return "Someone talking"
        case .scream: return "Screaming"
        case .baby: return "Baby crying"
        case .dog: return "Dog barking"
        case .cat: return "Cat"
        case .appliance: return "Appliance beeping"
        case .siren: return "Siren"
        case .horn: return "Car horn"
        case .glass: return "Glass breaking"
        case .bang: return "Loud bang"
        case .water: return "Water running"
        case .other: return "Sound"
        case .fireAlarm: return "Fire alarm"
        case .coAlarm: return "Carbon monoxide alarm"
        case .smokeBattery: return "Smoke alarm battery low"
        }
    }

    var symbol: String {
        switch self {
        case .doorbell: return "bell.and.waves.left.and.right.fill"
        case .knock: return "hand.raised.fill"
        case .door: return "door.left.hand.open"
        case .alarm: return "alarm.waves.left.and.right.fill"
        case .phone: return "phone.fill"
        case .voice: return "person.wave.2.fill"
        case .scream: return "exclamationmark.bubble.fill"
        case .baby: return "stroller.fill"
        case .dog: return "dog.fill"
        case .cat: return "cat.fill"
        case .appliance: return "timer"
        case .siren: return "light.beacon.max.fill"
        case .horn: return "car.fill"
        case .glass: return "wineglass.fill"
        case .bang: return "burst.fill"
        case .water: return "drop.fill"
        case .other: return "waveform"
        case .fireAlarm: return "flame.fill"
        case .coAlarm: return "carbon.monoxide.cloud.fill"
        case .smokeBattery: return "battery.25percent"
        }
    }

    /// Used when Gemini is off or unreachable, and before its answer arrives.
    var defaultUrgency: Urgency {
        switch self {
        case .alarm, .scream, .siren, .glass, .bang: return .urgent
        case .doorbell, .knock, .phone, .voice, .baby, .dog, .appliance, .horn, .water, .door: return .important
        case .cat, .other, .smokeBattery: return .info
        case .fireAlarm, .coAlarm: return .emergency
        }
    }

    /// Labels of Apple's built-in sound classifier (SNClassifierIdentifier.version1) that point to this category.
    /// Labels not listed anywhere here (typing, music, fans, breathing, ...) never raise an alert on their own.
    var classifierLabels: [String] {
        switch self {
        case .doorbell: return ["door_bell"]
        case .knock: return ["knock"]
        case .door: return ["door_slam", "door", "door_sliding"]
        case .alarm: return ["smoke_detector", "alarm_clock"]
        case .phone: return ["ringtone", "telephone_bell_ringing", "telephone"]
        case .voice: return ["speech", "shout", "yell", "children_shouting"]
        case .scream: return ["screaming"]
        case .baby: return ["baby_crying", "crying_sobbing"]
        case .dog: return ["dog_bark", "dog", "dog_howl", "dog_bow_wow", "dog_growl", "dog_whimper"]
        case .cat: return ["cat_meow", "cat"]
        case .appliance: return ["beep", "microwave_oven", "boiling"]
        case .siren: return ["siren", "civil_defense_siren", "emergency_vehicle", "police_siren", "ambulance_siren", "fire_engine_siren"]
        case .horn: return ["car_horn", "air_horn"]
        case .glass: return ["glass_breaking"]
        case .bang: return ["boom", "gunshot_gunfire", "thump_thud", "crushing", "firecracker"]
        case .water: return ["water_tap_faucet", "sink_filling_washing", "bathtub_filling_washing"]
        case .other, .fireAlarm, .coAlarm, .smokeBattery: return []
        }
    }

    /// The classifier must be at least this sure before we act on it.
    var minConfidence: Double {
        switch self {
        case .voice: return 0.75          // speech is everywhere; only clear speech counts
        case .bang, .door: return 0.7
        case .water: return 0.6
        default: return 0.5
        }
    }

    /// Some sounds only matter when they go on: a tap that runs for a moment is someone washing their hands.
    var minimumDuration: TimeInterval {
        switch self {
        case .water: return 8
        case .appliance: return 1.5
        default: return 0
        }
    }

    /// What to do, shown under the name of an emergency pop-up.
    var action: String? {
        switch self {
        case .fireAlarm: return "Check for smoke or fire. Leave if needed."
        case .coAlarm: return "Get to fresh air and leave the room."
        case .smokeBattery: return "Replace the smoke alarm's battery."
        default: return nil
        }
    }

    private static let byLabel: [String: SoundCategory] = {
        var map: [String: SoundCategory] = [:]
        for c in SoundCategory.allCases { for l in c.classifierLabels { map[l] = c } }
        return map
    }()

    static func forClassifierLabel(_ label: String) -> SoundCategory? { byLabel[label] }
}

/// Where a sound is, as far as HeadsUp can tell.
struct SoundPlace: Equatable {
    /// Degrees clockwise from straight ahead (the screen). Nil when unknown.
    var bearing: Double?
    /// 0 to 1: how sure the direction is.
    var confidence: Double = 0
    /// A stereo pair can't tell front from back; the bearing is then mirrored into the front half.
    var frontBackAmbiguous = false
    /// What Gemini thinks about the distance: "near", "in the room", "another room", "outside".
    var distance: String?
    /// Which source produced the bearing, for the menu ("mic array", "2 iPhones").
    var source: String?

    var directionText: String? {
        guard let b = bearing else { return nil }
        if frontBackAmbiguous {
            switch b {
            case 330..., ..<30: return "Ahead or behind"
            case 30..<180: return "Right"
            default: return "Left"
            }
        }
        switch b {
        case 337.5..., ..<22.5: return "Ahead"
        case 22.5..<67.5: return "Ahead right"
        case 67.5..<112.5: return "Right"
        case 112.5..<157.5: return "Behind right"
        case 157.5..<202.5: return "Behind you"
        case 202.5..<247.5: return "Behind left"
        case 247.5..<292.5: return "Left"
        default: return "Ahead left"
        }
    }

    /// One short line: "Left · another room", "Outside", "Direction unknown".
    var summary: String {
        let parts = [directionText, distance].compactMap { $0 }.filter { !$0.isEmpty && $0 != "unknown" }
        return parts.isEmpty ? "Around you" : parts.joined(separator: " · ")
    }
}

/// One alert as shown in the overlay and the menu.
struct MacAlert: Identifiable, Equatable {
    let id: UUID
    var category: SoundCategory
    /// Gemini's short label, or the category title.
    var title: String
    var urgency: Urgency
    var place: SoundPlace
    var firstHeard: Date
    var lastHeard: Date
    var count: Int
    /// "Gemini" or "On device".
    var decidedBy: String
    /// Gemini's one-line reason, for the menu only.
    var reason: String?

    var expiresAt: Date { lastHeard.addingTimeInterval(urgency.holdTime) }
}

/// A sound HeadsUp heard but decided not to show, listed in the menu so filtering can be checked.
struct IgnoredSound: Identifiable, Equatable {
    let id = UUID()
    let label: String
    let reason: String
    let time: Date
}

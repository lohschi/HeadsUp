import Foundation

/// Names for sounds HeadsUp has no kind for, used only by the recorded drive: the seatbelt warning and a door closing.
/// The classifier called them a horn or a turn signal; with the sound on, anyone hearing the video would notice, so
/// the drive data names them (drive-replay.json: `label`, `short`, `symbol`, `detail`, `hint` on the event).
/// Underneath they keep a HeadsUp kind (`SoundKind` is shared with the frozen sensor, so no new cases there):
/// urgency and "inside the car" come from that kind, the words, the icon and optionally the colour from here.
struct SoundName: Equatable {
    let label: String
    let short: String
    let symbol: String
    let detail: String?
    let hint: String?
    /// Coloured like this kind instead of its own (the seatbelt warning is orange like a horn).
    let looksLike: SoundKind?
}

enum ReplaySoundNames {
    /// SoundEvent id → its name, filled by SoundEngine while the recorded drive plays.
    static var byEvent: [Int: SoundName] = [:]
}

extension SoundEvent {
    var customName: SoundName? { ReplaySoundNames.byEvent[id] }
    var displayLabel: String { customName?.label ?? kind.label }
    var displayShort: String { customName?.short ?? kind.shortLabel }
    var displaySymbol: String { customName?.symbol ?? kind.symbol }
    /// The kind whose colour it is drawn in.
    var colorKind: SoundKind { customName?.looksLike ?? kind }
}

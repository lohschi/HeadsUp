import Foundation

/// The one sound the driver should look at right now, with the text for the alert panel and CarPlay.
struct SoundAlert: Equatable {
    struct Other: Equatable, Identifiable {
        let id: Int
        let kind: SoundKind
        let text: String
        let symbol: String
        /// The kind whose colour it is drawn in (SoundEvent.colorKind).
        let colorKind: SoundKind
    }

    let eventID: Int
    let kind: SoundKind
    let isLive: Bool
    /// Clockwise degrees from straight ahead, rounded to whole degrees. Nil when the direction is unknown.
    let bearing: Double?
    let whereLine: String
    let detailLine: String
    let hint: String
    let others: [Other]
    /// The sound's name and icon: the kind's, or the recorded drive's own (ReplaySoundNames).
    let title: String
    let symbol: String
    let colorKind: SoundKind

    var urgency: Urgency { kind.urgency }

    init(top ev: SoundEvent, others: [SoundEvent]) {
        eventID = ev.id
        kind = ev.kind
        isLive = ev.isLive
        bearing = ev.bearing.map { $0.rounded() }
        title = ev.displayLabel
        symbol = ev.displaySymbol
        colorKind = ev.colorKind

        if ev.kind.isInCabin {
            whereLine = "Inside the car"  // cabin sounds (watch branch)
        } else if let deg = ev.bearing {
            whereLine = "\(Direction.sector(deg)) · \(Direction.clock(deg)) o'clock"
        } else {
            whereLine = "Direction unknown"
        }

        var detail: [String] = []
        if let d = ev.distance { detail.append("\(Int(d.rounded())) m") } else { detail.append(ev.loudnessWord) }
        detail.append(ev.trend.text(live: ev.isLive))
        if ev.isLive && ev.bearing != nil && !ev.directionSolid { detail.append("direction approx.") }
        detailLine = ev.customName?.detail ?? ev.kind.cabinDetail ?? detail.joined(separator: " · ")

        hint = ev.customName?.hint ?? ev.kind.hint(ev.trend)

        self.others = others.map { o in
            let place = o.kind.isInCabin ? "in the car" : o.bearing.map { "\(Direction.clock($0)) o'clock" } ?? "nearby"
            return Other(id: o.id, kind: o.kind, text: "\(o.displayLabel) · \(place)", symbol: o.displaySymbol, colorKind: o.colorKind)
        }
    }

    /// Short to long, for CarPlay, which picks the longest that fits.
    var titleVariants: [String] {
        if kind.isInCabin { return ["\(title) · inside the car", title] }
        guard let deg = bearing else { return ["\(title) nearby", title] }
        return ["\(title) · \(whereLine)", "\(title) · \(Direction.clock(deg)) o'clock", title]
    }
}

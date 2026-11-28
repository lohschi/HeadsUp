import Foundation

/// The one sound the driver should look at right now, with the text for the alert panel and CarPlay.
struct SoundAlert: Equatable {
    struct Other: Equatable, Identifiable {
        let id: Int
        let kind: SoundKind
        let text: String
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

    var urgency: Urgency { kind.urgency }
    var title: String { kind.label }

    init(top ev: SoundEvent, others: [SoundEvent]) {
        eventID = ev.id
        kind = ev.kind
        isLive = ev.isLive
        bearing = ev.bearing.map { $0.rounded() }

        if let deg = ev.bearing {
            whereLine = "\(Direction.sector(deg)) · \(Direction.clock(deg)) o'clock"
        } else {
            whereLine = "Direction unknown"
        }

        var detail: [String] = []
        if let d = ev.distance { detail.append("\(Int(d.rounded())) m") } else { detail.append(ev.loudnessWord) }
        detail.append(ev.trend.text(live: ev.isLive))
        if ev.isLive && ev.bearing != nil && !ev.directionSolid { detail.append("direction approx.") }
        detailLine = detail.joined(separator: " · ")

        hint = ev.kind.hint(ev.trend)

        self.others = others.map { o in
            let place = o.bearing.map { "\(Direction.clock($0)) o'clock" } ?? "nearby"
            return Other(id: o.id, kind: o.kind, text: "\(o.kind.label) · \(place)")
        }
    }

    /// Short to long, for CarPlay, which picks the longest that fits.
    var titleVariants: [String] {
        guard let deg = bearing else { return ["\(title) nearby", title] }
        return ["\(title) · \(whereLine)", "\(title) · \(Direction.clock(deg)) o'clock", title]
    }
}

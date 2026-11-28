import SwiftUI

/// The one big alert: the most urgent sound, where it is, and what to do.
struct AlertPanel: View {
    let alert: SoundAlert?
    var compact = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 14 : 18) {
            directionTile
            Text(alert?.title ?? "All clear")
                .font(.system(size: compact ? 40 : 54, weight: .bold)).fontWidth(.condensed)
                .textCase(.uppercase)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(accent)
                .layoutPriority(1)  // keep the sound's name big; the hint gives way first
            VStack(alignment: .leading, spacing: 4) {
                Text(alert?.whereLine ?? "No important sounds")
                    .font(.system(size: compact ? 21 : 25, weight: .semibold))
                    .foregroundStyle(Color(alert == nil ? Palette.muted : Palette.fg))
                if let detail = alert?.detailLine {
                    Text(detail)
                        .font(.system(size: compact ? 17 : 20, weight: .medium))
                        .foregroundStyle(Color(Palette.muted))
                }
            }
            .monospacedDigit()
            if let hint = alert?.hint {
                Text(hint)
                    .font(.system(size: compact ? 18 : 22, weight: .semibold))
                    .foregroundStyle(accent)
            }
            if let others = alert?.others, !others.isEmpty {
                HStack(spacing: 8) {
                    ForEach(others) { o in
                        Label(o.text, systemImage: o.kind.symbol)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color(Palette.color(for: o.kind.urgency)))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Color(Palette.panel2), in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
        }
        .padding(compact ? 20 : 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(background, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(border, lineWidth: 2))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: alert?.urgency)
        .accessibilityElement(children: .combine)
    }

    private var directionTile: some View {
        let size: CGFloat = compact ? 84 : 112
        let symbol = alert == nil ? "checkmark" : (alert?.bearing == nil ? "dot.radiowaves.left.and.right" : "arrow.up")
        return RoundedRectangle(cornerRadius: compact ? 20 : 26, style: .continuous)
            .fill(tileFill)
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .bold))
                    .foregroundStyle(tileInk)
                    .rotationEffect(.degrees(alert?.bearing ?? 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: alert?.bearing)
            )
            .accessibilityHidden(true)
    }

    private var accent: Color {
        guard let alert else { return Color(Palette.ok) }
        return Color(Palette.color(for: alert.urgency))
    }

    private var tileFill: Color {
        guard let alert else { return Color(Palette.panel2) }
        return Color(Palette.color(for: alert.urgency))
    }

    private var tileInk: Color {
        guard let alert else { return Color(Palette.ok) }
        return Color(Palette.ink(for: alert.urgency))
    }

    private var background: Color {
        guard let alert else { return Color(Palette.panel) }
        let mix = alert.urgency == .critical ? 0.17 : 0.14
        return Color(UIColor { trait in
            Palette.panel.resolvedColor(with: trait).mixed(with: Palette.color(for: alert.urgency).resolvedColor(with: trait), amount: mix)
        })
    }

    private var border: Color {
        guard let alert else { return .clear }
        return Color(Palette.color(for: alert.urgency))
    }
}

private extension UIColor {
    func mixed(with other: UIColor, amount: CGFloat) -> UIColor {
        var (r1, g1, b1, a1) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        var (r2, g2, b2, a2) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 + (r2 - r1) * amount, green: g1 + (g2 - g1) * amount, blue: b1 + (b2 - b1) * amount, alpha: 1)
    }
}

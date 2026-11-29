import SwiftUI

/// The one big alert: the most urgent sound, where it is, and what to do.
struct AlertPanel: View {
    let alert: SoundAlert?
    var compact = false
    /// Shown when there is no alert. Mirror mode says it is still waiting instead of "All clear".
    var emptyTitle = "All clear"
    /// With no alert: what the sensor box's Gemini heard lately (words said, or other sounds), from GeminiNearby.
    var nearby: String? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Follows the system text size (Dynamic Type), up to the accessibility sizes.
    @ScaledMetric(relativeTo: .body) private var typeScale: CGFloat = 1

    /// A font size that grows with Dynamic Type. `cap` stops text that is already huge from outgrowing the screen.
    private func pt(_ base: CGFloat, cap: CGFloat = 2.2) -> CGFloat { base * min(typeScale, cap) }

    var body: some View {
        // Prefer the roomy layout; on short screens (landscape, big text) put the arrow beside the name,
        // and only scroll as a last resort so the hint is never cut off.
        ViewThatFits(in: .vertical) {
            content(tileBeside: false)
            content(tileBeside: true)
            ScrollView { content(tileBeside: true) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(background, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(border, lineWidth: 2))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: alert?.urgency)
        .accessibilityElement(children: .combine)
    }

    private func content(tileBeside: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 14 : 18) {
            if tileBeside {
                HStack(alignment: .center, spacing: 16) {
                    directionTile
                    title
                }
            } else {
                directionTile
                title
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(alert?.whereLine ?? "No important sounds")
                    .font(.system(size: pt(compact ? 21 : 25), weight: .semibold))
                    .foregroundStyle(Color(alert == nil ? Palette.muted : Palette.fg))
                if let detail = alert?.detailLine {
                    Text(detail)
                        .font(.system(size: pt(compact ? 17 : 20), weight: .medium))
                        .foregroundStyle(Color(Palette.muted))
                }
                if alert == nil, let nearby {
                    Label(nearby, systemImage: "quote.bubble")
                        .font(.system(size: pt(compact ? 18 : 21), weight: .medium))
                        .foregroundStyle(Color(Palette.fg))
                        .lineLimit(3)
                        .padding(.top, 6)
                        .accessibilityLabel("Heard nearby: \(nearby)")
                }
            }
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
            if let hint = alert?.hint {
                Text(hint)
                    .font(.system(size: pt(compact ? 18 : 22), weight: .semibold))
                    .foregroundStyle(accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let others = alert?.others, !others.isEmpty {
                // Side by side when they fit, stacked when the text is large.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { otherChips(others) }
                    VStack(alignment: .leading, spacing: 8) { otherChips(others) }
                }
            }
        }
        .padding(compact ? 20 : 26)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var title: some View {
        Text(alert?.title ?? emptyTitle)
            .font(.system(size: pt(compact ? 40 : 54, cap: 1.35), weight: .bold)).fontWidth(.condensed)
            .textCase(.uppercase)
            .lineLimit(2)
            .minimumScaleFactor(0.6)
            .foregroundStyle(accent)
            .layoutPriority(1)  // keep the sound's name big
    }

    private func otherChips(_ others: [SoundAlert.Other]) -> some View {
        ForEach(others) { o in
            Label(o.text, systemImage: o.symbol)
                .font(.system(size: pt(15), weight: .semibold))
                .foregroundStyle(Color(Palette.color(for: o.colorKind)))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(Color(Palette.panel2), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var directionTile: some View {
        let size: CGFloat = pt(compact ? 84 : 112, cap: 1.3)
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
        return Color(Palette.color(for: alert.colorKind))
    }

    private var tileFill: Color {
        guard let alert else { return Color(Palette.panel2) }
        return Color(Palette.color(for: alert.colorKind))
    }

    private var tileInk: Color {
        guard let alert else { return Color(Palette.ok) }
        return Color(Palette.ink(for: alert.colorKind))
    }

    private var background: Color {
        guard let alert else { return Color(Palette.panel) }
        let mix = alert.urgency == .critical ? 0.17 : 0.14
        return Color(UIColor { trait in
            Palette.panel.resolvedColor(with: trait).mixed(with: Palette.color(for: alert.colorKind).resolvedColor(with: trait), amount: mix)
        })
    }

    private var border: Color {
        guard let alert else { return .clear }
        return Color(Palette.color(for: alert.colorKind))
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

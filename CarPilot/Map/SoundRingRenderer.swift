import UIKit

/// Radar around the car, drawn on top of the map: a top-down car outline where the car is, three rings around it,
/// and each sound as a glowing arc plus a dot on the rings in the direction it comes from. The car's outline lights up
/// on that side too. A light see-through disc behind the rings keeps them readable over streets and buildings.
///
/// - Louder sounds are bigger: thicker and wider arc, bigger dot, and closer to the car (inner ring).
/// - One sound is in colour with a label (with a direction first, then most urgent, then newest). Older ones turn gray and shrink, and after they stop they
///   stay a few seconds as small gray dots before fading out.
/// - Sounds without a direction pulse a full faint ring with an "around you" label.
final class SoundRingRenderer {
    private struct Trace {
        var kind: SoundKind
        var bearing: Double?
        var loudness: Double
        var firstSeen: Double
        var lastSeen: Double
    }

    /// Recent sounds by event id, kept after they end so they can fade out.
    private var traces: [Int: Trace] = [:]
    private static let fadeSeconds = 6.0

    /// - center: where the car is on screen; the radar is drawn around it.
    /// - radius: the outer ring; it should leave room for labels inside `area`.
    func draw(_ ctx: CGContext, in area: CGRect, center: CGPoint, radius: CGFloat, engine: SoundEngine,
              traits: UITraitCollection, highContrast: Bool) {
        let t = engine.time
        let reduceMotion = UIAccessibility.isReduceMotionEnabled

        // Remember what is playing now.
        for ev in engine.events where ev.isVisible && ev.age >= 0 && !ev.kind.isInCabin {
            if var tr = traces[ev.id] {
                tr.bearing = ev.bearing; tr.loudness = ev.loudness; tr.lastSeen = t
                traces[ev.id] = tr
            } else {
                traces[ev.id] = Trace(kind: ev.kind, bearing: ev.bearing, loudness: ev.loudness, firstSeen: t, lastSeen: t)
            }
        }
        traces = traces.filter { t - $0.value.lastSeen < Self.fadeSeconds }
        let activeIDs = Set(engine.events.map(\.id))
        // One sound gets the colour: a sound with a direction beats one without, then the more urgent, then the newest.
        let newest = traces.filter { activeIDs.contains($0.key) && t - $0.value.lastSeen < 0.5 }
            .max { a, b in
                let ka = (a.value.bearing != nil ? 1 : 0, a.value.kind.urgency.rawValue, a.value.firstSeen)
                let kb = (b.value.bearing != nil ? 1 : 0, b.value.kind.urgency.rawValue, b.value.firstSeen)
                return ka < kb
            }?.key

        let c = center
        let R = radius
        let scale = clamp(R / 140, 0.6, 1.4)
        func col(_ u: UIColor, _ a: CGFloat = 1) -> CGColor { u.resolvedColor(with: traits).withAlphaComponent(a).cgColor }
        func point(_ bearing: Double, _ r: CGFloat) -> CGPoint {
            let a = bearing * .pi / 180
            return CGPoint(x: c.x + r * CGFloat(sin(a)), y: c.y - r * CGFloat(cos(a)))
        }

        // See-through disc behind the radar, so it reads over the map; then the rings.
        ctx.saveGState()
        let disc = CGRect(x: c.x - R * 1.02, y: c.y - R * 1.02, width: 2 * R * 1.02, height: 2 * R * 1.02)
        ctx.setFillColor(col(Palette.bg, highContrast ? 0.62 : 0.42))
        ctx.fillEllipse(in: disc)
        ctx.setStrokeColor(col(Palette.fg, highContrast ? 0.6 : 0.35))
        ctx.setLineWidth(1.8)
        for f in [0.45, 0.7, 0.95] as [CGFloat] {
            ctx.strokeEllipse(in: CGRect(x: c.x - R * f, y: c.y - R * f, width: 2 * R * f, height: 2 * R * f))
        }
        ctx.restoreGState()

        // Older sounds first (gray, shrinking), the newest last so it sits on top.
        let ordered = traces.sorted { a, b in a.key == newest ? false : b.key == newest ? true : a.value.firstSeen < b.value.firstSeen }
        var highlight: (bearing: Double, color: UIColor, loudness: Double)?
        for (id, tr) in ordered {
            let isNew = id == newest
            let since = t - tr.lastSeen
            let fade = CGFloat(clamp(1 - since / Self.fadeSeconds, 0, 1))
            let loud = CGFloat(tr.loudness)
            let color: UIColor = isNew ? (tr.kind == .siren && !reduceMotion && Int(floor(t * 2)) % 2 == 1 ? Palette.crit2 : Palette.color(for: tr.kind.urgency)) : Palette.muted
            let shrink: CGFloat = isNew ? 1 : 0.45 * fade + 0.15

            guard let bearing = tr.bearing else {
                // No direction: a faint full ring.
                let r = R * 0.82
                ctx.setStrokeColor(col(color, (isNew ? 0.55 : 0.25) * fade))
                ctx.setLineWidth((3 + 8 * loud) * scale * shrink)
                ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                if isNew { drawLabel(ctx, text: "\(tr.kind.label) · around you", at: CGPoint(x: c.x, y: c.y + R * 0.95), color: color, scale: scale, traits: traits) }
                continue
            }

            // Louder = closer to the car and bigger.
            let r = R * (0.95 - 0.42 * loud)
            let span = (14 + 26 * Double(loud)) * Double(shrink) * .pi / 180
            let th = (bearing - 90) * .pi / 180
            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.setStrokeColor(col(color, (isNew ? 1 : 0.7) * fade))
            ctx.setLineWidth((4 + 14 * loud) * scale * shrink)
            ctx.addArc(center: c, radius: r, startAngle: CGFloat(th - span), endAngle: CGFloat(th + span), clockwise: false)
            ctx.strokePath()
            if isNew {
                // A thin echo on the outer ring, so the direction reads even at a glance.
                ctx.setStrokeColor(col(color, 0.45))
                ctx.setLineWidth(3 * scale)
                ctx.addArc(center: c, radius: R * 0.95 + 6 * scale, startAngle: CGFloat(th - span * 1.3), endAngle: CGFloat(th + span * 1.3), clockwise: false)
                ctx.strokePath()
            }
            let dot = (6 + 14 * loud) * scale * shrink
            let p = point(bearing, r)
            ctx.setFillColor(col(color, (isNew ? 1 : 0.8) * fade))
            ctx.fillEllipse(in: CGRect(x: p.x - dot, y: p.y - dot, width: 2 * dot, height: 2 * dot))
            if isNew {
                drawSymbol(tr.kind.symbol, center: p, box: dot * 1.2, color: Palette.ink(for: tr.kind.urgency))
            }
            ctx.restoreGState()

            if isNew {
                highlight = (bearing, color, Double(loud))
                let words = "\(tr.kind.label) · \(Direction.sector(bearing).lowercased())"
                drawLabel(ctx, text: words, at: point(bearing, r + dot + 22 * scale), color: color, scale: scale, traits: traits, area: area)
            }
        }

        drawCar(ctx, center: c, R: R, scale: scale, traits: traits, highlight: highlight, highContrast: highContrast)
    }

    // MARK: Car

    /// A slick top-down car outline; the side facing the newest sound lights up in its colour.
    private func drawCar(_ ctx: CGContext, center c: CGPoint, R: CGFloat, scale: CGFloat, traits: UITraitCollection,
                         highlight: (bearing: Double, color: UIColor, loudness: Double)?, highContrast: Bool) {
        let h = R * 0.42, w = h * 0.5
        let body = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
        let outline = UIBezierPath(roundedRect: body, cornerRadius: w * 0.42)
        let glass = UIBezierPath(roundedRect: CGRect(x: body.minX + w * 0.16, y: body.minY + h * 0.2, width: w * 0.68, height: h * 0.18),
                                 cornerRadius: w * 0.12)
        let rear = UIBezierPath(roundedRect: CGRect(x: body.minX + w * 0.2, y: body.maxY - h * 0.2, width: w * 0.6, height: h * 0.08),
                                cornerRadius: w * 0.06)
        let muted = Palette.muted.resolvedColor(with: traits)

        ctx.saveGState()
        ctx.setFillColor(Palette.panel.resolvedColor(with: traits).cgColor)
        ctx.addPath(outline.cgPath); ctx.fillPath()
        ctx.setStrokeColor(muted.withAlphaComponent(highContrast ? 1 : 0.85).cgColor)
        ctx.setLineWidth(2.5 * scale)
        ctx.addPath(outline.cgPath); ctx.strokePath()
        ctx.setFillColor(muted.withAlphaComponent(0.35).cgColor)
        ctx.addPath(glass.cgPath); ctx.fillPath()
        ctx.addPath(rear.cgPath); ctx.fillPath()

        if let hl = highlight {
            // Light up the part of the outline facing the sound: clip the outline to a wedge in that direction.
            let a = (hl.bearing - 90) * .pi / 180, spread = 0.75
            let far = R * 2
            let wedge = UIBezierPath()
            wedge.move(to: c)
            wedge.addArc(withCenter: c, radius: far, startAngle: CGFloat(a - spread), endAngle: CGFloat(a + spread), clockwise: true)
            wedge.close()
            ctx.addPath(wedge.cgPath); ctx.clip()
            ctx.setStrokeColor(hl.color.resolvedColor(with: traits).cgColor)
            ctx.setLineWidth((4 + 5 * CGFloat(hl.loudness)) * scale)
            ctx.addPath(outline.cgPath); ctx.strokePath()
        }
        ctx.restoreGState()
    }

    // MARK: Text and icons

    private func drawLabel(_ ctx: CGContext, text: String, at p: CGPoint, color: UIColor, scale: CGFloat,
                           traits: UITraitCollection, area: CGRect? = nil) {
        // Dark text on amber, white on red and blue (same pairing as the rest of the app).
        let ink: UIColor = color == Palette.warn ? UIColor(hex: 0x111111) : .white
        let font = Fonts.display(17 * scale)
        let s = text.uppercased() as NSString
        let size = s.size(withAttributes: [.font: font])
        let padX = 10 * scale, padY = 5 * scale
        var box = CGRect(x: p.x - size.width / 2 - padX, y: p.y - size.height / 2 - padY,
                         width: size.width + 2 * padX, height: size.height + 2 * padY)
        if let area {
            box.origin.x = clamp(box.minX, area.minX, area.maxX - box.width)
            box.origin.y = clamp(box.minY, area.minY, area.maxY - box.height)
        }
        ctx.saveGState()
        ctx.setFillColor(color.resolvedColor(with: traits).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: box, cornerRadius: box.height / 2).cgPath)
        ctx.fillPath()
        s.draw(at: CGPoint(x: box.minX + padX, y: box.minY + padY),
               withAttributes: [.font: font, .foregroundColor: ink])
        ctx.restoreGState()
    }

    private func drawSymbol(_ name: String, center: CGPoint, box: CGFloat, color: UIColor) {
        let config = UIImage.SymbolConfiguration(pointSize: box * 0.8, weight: .bold)
        guard let image = UIImage(systemName: name, withConfiguration: config)?.withTintColor(color, renderingMode: .alwaysOriginal) else { return }
        let k = min(box / image.size.width, box / image.size.height, 1)
        let w = image.size.width * k, h = image.size.height * k
        image.draw(in: CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h))
    }
}

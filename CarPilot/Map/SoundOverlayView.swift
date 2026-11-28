import UIKit

/// Draws the sounds on top of the map: a glow on the ground where each sound is, the car, a glow on the screen edge
/// facing each sound, and a card that slides in from that same edge. A sound on the left comes in from the left edge,
/// a sound ahead from the top, a sound behind from the bottom. The louder the sound, the bigger its card.
/// Sounds without a direction show as a bubble above the car ("around you").
final class SoundOverlayView: UIView {
    weak var engine: SoundEngine?
    weak var host: SoundMapView?
    var contentInsets: UIEdgeInsets = .zero

    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }
    /// Set at the start of each frame from DisplaySettings: stronger outlines, brighter glows.
    private var highContrast = false
    private let rings = SoundRingRenderer()

    override func draw(_ rect: CGRect) {
        guard let engine, let host, let ctx = UIGraphicsGetCurrentContext() else { return }
        let t = engine.time
        let safe = bounds.inset(by: safeAreaInsets).inset(by: contentInsets).insetBy(dx: 8, dy: 8)
        guard safe.width > 40, safe.height > 40 else { return }
        highContrast = DisplaySettings.highContrast(for: traitCollection)
        if host.showsRings {
            // Radar on top of the map, around the car. Leave room for labels (~34 pt) outside the outer ring.
            let car = host.carPoint
            let room = min(car.x - safe.minX, safe.maxX - car.x, car.y - safe.minY, safe.maxY - car.y)
            let radius = clamp(room - 34, 60, 230)
            let shown = engine.events.filter { $0.isVisible && $0.age >= 0 && $0.position != nil }
            drawEdgeGlow(ctx, events: shown, t: engine.time)
            rings.draw(ctx, in: safe, center: car, radius: radius, engine: engine, traits: traitCollection, highContrast: highContrast)
            return
        }
        // "Larger bubbles" scales every bubble; the clamp keeps them on a small CarPlay screen.
        let base = clamp(safe.width / 520, 0.75, 1.15) * DisplaySettings.bubbleScale

        let shown = engine.events.filter { $0.isVisible && $0.age >= 0 }
        let ahead = shown.filter { $0.position != nil && !$0.isBehind }.sorted { ($0.distance ?? 0) > ($1.distance ?? 0) }  // far first, near on top
        let around = shown.filter { $0.position == nil }
        let behind = shown.filter { $0.position != nil && $0.isBehind }

        drawEdgeGlow(ctx, events: ahead + behind, t: t)

        // Ground spot and ripple where each sound comes from.
        for ev in ahead {
            guard var p = ev.position else { continue }
            p.y = min(p.y, 400)
            let pt = host.point(forRelative: p)
            guard bounds.insetBy(dx: -40, dy: -40).contains(pt) else { continue }
            drawGroundSpot(ctx, at: pt, ev: ev, t: t)
        }

        // Sounds without a direction: rings around the car.
        let car = host.carPoint
        for ev in around { drawGroundSpot(ctx, at: car, ev: ev, t: t, radiusScale: 2.2) }

        drawPuck(ctx, at: car)

        // Cards from the screen edge facing each sound. Most urgent and loudest first, so they get the best spot.
        let edgeArea = bounds.inset(by: safeAreaInsets).inset(by: contentInsets)
        let origin = CGPoint(x: clamp(car.x, edgeArea.minX + 1, edgeArea.maxX - 1), y: clamp(car.y, edgeArea.minY + 1, edgeArea.maxY - 1))
        var placed: [CGRect] = []
        let directional = (ahead + behind).sorted {
            $0.kind.urgency != $1.kind.urgency ? $0.kind.urgency > $1.kind.urgency : $0.prominence > $1.prominence
        }
        for ev in directional {
            guard let bearing = ev.bearing else { continue }
            drawEdgeCard(ctx, ev: ev, bearing: bearing, origin: origin, area: edgeArea, base: base, t: t, placed: &placed)
        }

        // Sounds without a direction: a bubble above the car.
        for (i, ev) in around.enumerated() {
            let pop = popOf(ev)
            guard pop > 0.02 else { continue }
            let s = (0.9 + 0.9 * ev.loudness) * pop * base
            let anchor = CGPoint(x: car.x, y: car.y - 26 - CGFloat(i) * 54 * s)
            drawBubble(ctx, ev: ev, anchor: anchor, scale: s, color: colorFor(ev, t: t), grey: false, tail: i == 0, safe: safe)
        }
    }

    // MARK: Edge cards

    private enum Edge { case top, bottom, left, right }

    /// Where a line from the car in the sound's direction leaves the screen.
    private func edgeHit(bearing: Double, origin: CGPoint, area: CGRect) -> (Edge, CGPoint) {
        let a = bearing * .pi / 180
        let dx = CGFloat(sin(a)), dy = CGFloat(-cos(a))
        var best: (t: CGFloat, edge: Edge) = (.infinity, .top)
        if dx < -1e-6 { let t = (area.minX - origin.x) / dx; if t < best.t { best = (t, .left) } }
        if dx > 1e-6 { let t = (area.maxX - origin.x) / dx; if t < best.t { best = (t, .right) } }
        if dy < -1e-6 { let t = (area.minY - origin.y) / dy; if t < best.t { best = (t, .top) } }
        if dy > 1e-6 { let t = (area.maxY - origin.y) / dy; if t < best.t { best = (t, .bottom) } }
        let p = CGPoint(x: origin.x + dx * best.t, y: origin.y + dy * best.t)
        return (best.edge, p)
    }

    private func drawEdgeCard(_ ctx: CGContext, ev: SoundEvent, bearing: Double, origin: CGPoint, area: CGRect,
                              base: CGFloat, t: Double, placed: inout [CGRect]) {
        // Slide in over 0.35 s, slide back out at the end.
        let slideIn = reduceMotion ? 1 : CGFloat(clamp(ev.age / 0.35, 0, 1))
        let slide = 1 - pow(1 - slideIn, 3)
        let out = CGFloat(clamp((ev.life - ev.age) / 0.3, 0, 1))
        guard out > 0.02, slideIn > 0 else { return }

        let name = ev.kind.label.uppercased() as NSString
        let distance = ev.distance.map { "\(Int($0.rounded())) m" } ?? ev.loudnessWord.lowercased()
        let sub = "\(Direction.sector(bearing).lowercased()) · \(distance)" as NSString

        // The louder the sound, the bigger the card; never more than ~60% of the width or a third of the height.
        var s = (0.95 + 1.15 * CGFloat(ev.loudness)) * base
        func size(_ s: CGFloat) -> CGSize {
            let nw = name.size(withAttributes: [.font: Fonts.display(20 * s)]).width
            let dw = sub.size(withAttributes: [.font: Fonts.mono(13 * s)]).width
            return CGSize(width: 10 * s + 36 * s + 10 * s + max(nw, dw) + 12 * s + 26 * s + 12 * s, height: 50 * s)
        }
        var sz = size(s)
        let fit = min(1, area.width * 0.62 / sz.width, area.height * 0.34 / sz.height)
        if fit < 1 { s *= fit; sz = size(s) }

        let (edge, hit) = edgeHit(bearing: bearing, origin: origin, area: area)
        var rect: CGRect
        switch edge {
        case .left: rect = CGRect(x: area.minX, y: hit.y - sz.height / 2, width: sz.width, height: sz.height)
        case .right: rect = CGRect(x: area.maxX - sz.width, y: hit.y - sz.height / 2, width: sz.width, height: sz.height)
        case .top: rect = CGRect(x: hit.x - sz.width / 2, y: area.minY, width: sz.width, height: sz.height)
        case .bottom: rect = CGRect(x: hit.x - sz.width / 2, y: area.maxY - sz.height, width: sz.width, height: sz.height)
        }
        rect.origin.x = clamp(rect.minX, area.minX, area.maxX - rect.width)
        rect.origin.y = clamp(rect.minY, area.minY, area.maxY - rect.height)
        // Don't cover another card: move along the edge.
        for _ in 0..<6 {
            guard let other = placed.first(where: { $0.insetBy(dx: -4, dy: -4).intersects(rect) }) else { break }
            switch edge {
            case .left, .right:
                rect.origin.y = other.maxY + 6
                if rect.maxY > area.maxY { rect.origin.y = other.minY - 6 - rect.height }
            case .top, .bottom:
                rect.origin.x = other.maxX + 6
                if rect.maxX > area.maxX { rect.origin.x = other.minX - 6 - rect.width }
            }
            rect.origin.x = clamp(rect.minX, area.minX, area.maxX - rect.width)
            rect.origin.y = clamp(rect.minY, area.minY, area.maxY - rect.height)
        }
        placed.append(rect)

        // Slide from beyond the edge.
        let travel: CGPoint
        switch edge {
        case .left: travel = CGPoint(x: -rect.width, y: 0)
        case .right: travel = CGPoint(x: rect.width, y: 0)
        case .top: travel = CGPoint(x: 0, y: -rect.height)
        case .bottom: travel = CGPoint(x: 0, y: rect.height)
        }
        let k = (1 - slide) + (1 - out)
        let body = rect.offsetBy(dx: travel.x * k, dy: travel.y * k)

        let col = colorFor(ev, t: t)
        let corners: UIRectCorner
        switch edge {
        case .left: corners = [.topRight, .bottomRight]
        case .right: corners = [.topLeft, .bottomLeft]
        case .top: corners = [.bottomLeft, .bottomRight]
        case .bottom: corners = [.topLeft, .topRight]
        }
        let radius = body.height / 2
        let shape = UIBezierPath(roundedRect: body, byRoundingCorners: corners, cornerRadii: CGSize(width: radius, height: radius))

        ctx.saveGState()
        ctx.addPath(UIBezierPath(rect: bounds).cgPath)
        ctx.clip()
        ctx.setShadow(offset: CGSize(width: 0, height: 4 * s), blur: 16 * s, color: UIColor.black.withAlphaComponent(0.3).cgColor)
        ctx.setFillColor(cg(Palette.bubble, 1))
        ctx.addPath(shape.cgPath)
        ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)

        // A thick strip in the sound's colour along the screen edge it comes from.
        let strip: CGRect
        let sw = 7 * s
        switch edge {
        case .left: strip = CGRect(x: body.minX, y: body.minY, width: sw, height: body.height)
        case .right: strip = CGRect(x: body.maxX - sw, y: body.minY, width: sw, height: body.height)
        case .top: strip = CGRect(x: body.minX, y: body.minY, width: body.width, height: sw)
        case .bottom: strip = CGRect(x: body.minX, y: body.maxY - sw, width: body.width, height: sw)
        }
        ctx.saveGState()
        ctx.addPath(shape.cgPath)
        ctx.clip()
        ctx.setFillColor(cg(col, pulseOf(ev, t: t)))
        ctx.fill(strip)
        ctx.restoreGState()

        ctx.addPath(shape.cgPath)
        ctx.setStrokeColor(cg(col, highContrast ? 1 : 0.9))
        ctx.setLineWidth((highContrast ? 3.5 : 2.2) * s)
        ctx.strokePath()

        // Content, kept clear of the strip.
        let inset = UIEdgeInsets(top: edge == .top ? sw : 0, left: edge == .left ? sw : 0,
                                 bottom: edge == .bottom ? sw : 0, right: edge == .right ? sw : 0)
        let content = body.inset(by: inset)
        let r = 18 * s
        let icon = CGPoint(x: content.minX + 10 * s + r, y: content.midY)
        ctx.setFillColor(cg(col, 1))
        ctx.fillEllipse(in: CGRect(x: icon.x - r, y: icon.y - r, width: 2 * r, height: 2 * r))
        drawSymbol(ev.kind.symbol, center: icon, box: 22 * s, color: Palette.ink(for: ev.kind.urgency))

        let nameFont = Fonts.display(20 * s), subFont = Fonts.mono(13 * s)
        let tx = icon.x + r + 10 * s
        name.draw(at: CGPoint(x: tx, y: content.midY + 2 * s - nameFont.ascender),
                  withAttributes: [.font: nameFont, .foregroundColor: Palette.fg.resolvedColor(with: traitCollection)])
        sub.draw(at: CGPoint(x: tx, y: content.midY + 17 * s - subFont.ascender),
                 withAttributes: [.font: subFont, .foregroundColor: Palette.muted.resolvedColor(with: traitCollection)])

        // Arrow pointing where the sound is, as seen from the driver's seat.
        let aw = 26 * s
        let ax = content.maxX - 12 * s - aw / 2, ay = content.midY
        ctx.translateBy(x: ax, y: ay)
        ctx.rotate(by: CGFloat(bearing * .pi / 180))
        ctx.setFillColor(cg(col, 1))
        ctx.move(to: CGPoint(x: 0, y: -aw * 0.45))
        ctx.addLine(to: CGPoint(x: aw * 0.36, y: aw * 0.3))
        ctx.addLine(to: CGPoint(x: 0, y: aw * 0.12))
        ctx.addLine(to: CGPoint(x: -aw * 0.36, y: aw * 0.3))
        ctx.closePath()
        ctx.fillPath()
        ctx.restoreGState()
    }

    // MARK: Animation helpers

    /// Pop-in with a little overshoot, shrink away at the end.
    private func popOf(_ ev: SoundEvent) -> CGFloat {
        if reduceMotion { return CGFloat(clamp(min(ev.age / 0.15, (ev.life - ev.age) / 0.3), 0, 1)) }
        let t = clamp(ev.age / 0.45, 0, 1), c1 = 1.9, c3 = c1 + 1
        let pop = 1 + c3 * pow(t - 1, 3) + c1 * pow(t - 1, 2)
        let out = clamp((ev.life - ev.age) / 0.35, 0, 1)
        return CGFloat(max(0, pop * out))
    }

    /// 1.5 Hz pulse for critical sounds, well under the 3 Hz photosensitivity limit.
    private func pulseOf(_ ev: SoundEvent, t: Double) -> CGFloat {
        guard !reduceMotion, ev.kind.urgency == .critical else { return 1 }
        return CGFloat(0.6 + 0.4 * sin(t * .pi * 3))
    }

    /// Sirens alternate red and blue once a second.
    private func colorFor(_ ev: SoundEvent, t: Double) -> UIColor {
        if ev.kind == .siren && !reduceMotion { return Int(floor(t * 2)) % 2 == 1 ? Palette.crit2 : Palette.crit }
        return Palette.color(for: ev.kind.urgency)
    }

    private func cg(_ c: UIColor, _ alpha: CGFloat) -> CGColor {
        c.resolvedColor(with: traitCollection).withAlphaComponent(clamp(alpha, 0, 1)).cgColor
    }

    private func radial(_ ctx: CGContext, center: CGPoint, radius: CGFloat, stops: [(CGFloat, CGColor)]) {
        guard radius > 0, let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                             colors: stops.map(\.1) as CFArray, locations: stops.map(\.0)) else { return }
        ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }

    // MARK: Pieces

    private func drawGroundSpot(_ ctx: CGContext, at p: CGPoint, ev: SoundEvent, t: Double, radiusScale: CGFloat = 1) {
        let col = colorFor(ev, t: t)
        let a = pulseOf(ev, t: t) * clamp(popOf(ev), 0, 1)
        let rad = (10 + 26 * CGFloat(ev.loudness)) * radiusScale
        ctx.saveGState()
        ctx.translateBy(x: p.x, y: p.y)
        ctx.scaleBy(x: 1, y: 0.4)
        radial(ctx, center: .zero, radius: rad * 1.4, stops: [(0, cg(col, (highContrast ? 0.85 : 0.6) * a)), (1, cg(col, 0))])
        if !reduceMotion {
            let f = CGFloat((t * ev.kind.rippleRate / 2).truncatingRemainder(dividingBy: 1))
            ctx.setStrokeColor(cg(col, (1 - f) * 0.8 * a))
            ctx.setLineWidth(3)
            let r = rad * (0.5 + f * 1.3)
            ctx.strokeEllipse(in: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r))
        }
        ctx.restoreGState()
    }

    private func drawEdgeGlow(_ ctx: CGContext, events: [SoundEvent], t: Double) {
        let w = bounds.width, h = bounds.height, cx = w / 2, cy = h / 2
        for ev in events {
            guard let bearing = ev.bearing else { continue }
            let baseAlpha: CGFloat = (ev.kind.urgency == .critical ? 0.4 : 0.18) * (highContrast ? 1.4 : 1)
            let loud = max(0.25, CGFloat(ev.loudness))
            let a = baseAlpha * loud * clamp(popOf(ev), 0, 1) * pulseOf(ev, t: t)
            let rad = bearing * .pi / 180
            let dx = CGFloat(sin(rad)), dy = CGFloat(-cos(rad))
            let k = min(abs(dx) > 1e-6 ? cx / abs(dx) : .infinity, abs(dy) > 1e-6 ? cy / abs(dy) : .infinity)
            let edge = CGPoint(x: cx + dx * k, y: cy + dy * k)
            let size = min(w, h) * (0.2 + 0.2 * loud)
            let col = colorFor(ev, t: t)
            radial(ctx, center: edge, radius: size, stops: [(0, cg(col, a)), (0.45, cg(col, a * 0.45)), (1, cg(col, 0))])
        }
    }

    private func drawPuck(_ ctx: CGContext, at p: CGPoint) {
        ctx.saveGState()
        ctx.setFillColor(cg(Palette.route, 0.18))
        ctx.fillEllipse(in: CGRect(x: p.x - 30, y: p.y - 30, width: 60, height: 60))
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 8, color: UIColor.black.withAlphaComponent(0.3).cgColor)
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fillEllipse(in: CGRect(x: p.x - 17, y: p.y - 17, width: 34, height: 34))
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setFillColor(cg(Palette.route, 1))
        ctx.fillEllipse(in: CGRect(x: p.x - 13.5, y: p.y - 13.5, width: 27, height: 27))
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.move(to: CGPoint(x: p.x, y: p.y - 8))
        ctx.addLine(to: CGPoint(x: p.x + 6.5, y: p.y + 6.5))
        ctx.addLine(to: CGPoint(x: p.x, y: p.y + 3))
        ctx.addLine(to: CGPoint(x: p.x - 6.5, y: p.y + 6.5))
        ctx.closePath()
        ctx.fillPath()
        ctx.restoreGState()
    }

    private func drawBubble(_ ctx: CGContext, ev: SoundEvent, anchor: CGPoint, scale s: CGFloat,
                            color col: UIColor, grey: Bool, tail: Bool, safe: CGRect) {
        let name = ev.kind.label.uppercased() as NSString
        let sub = (ev.distance.map { "\(Int($0.rounded())) m" } ?? (ev.position == nil ? "around you" : ev.loudnessWord.lowercased())) as NSString
        let nameFont = Fonts.display(17 * s), subFont = Fonts.mono(12 * s)
        let nw = name.size(withAttributes: [.font: nameFont]).width
        let dw = sub.size(withAttributes: [.font: subFont]).width
        let h = 44 * s, r = 15 * s, pad = 7 * s, aw = 22 * s
        let bw = pad + 2 * r + 9 * s + max(nw, dw) + 10 * s + aw + pad

        var bx = anchor.x - bw / 2, by = anchor.y - h - (tail ? 12 * s : 0)
        let clipped = bx < safe.minX || bx + bw > safe.maxX || by < safe.minY || by + h > safe.maxY
        bx = clamp(bx, safe.minX, safe.maxX - bw)
        by = clamp(by, safe.minY, safe.maxY - h)
        let ink = grey ? Palette.muted : col
        let body = CGRect(x: bx, y: by, width: bw, height: h)
        let shape = UIBezierPath(roundedRect: body, cornerRadius: h / 2)

        ctx.saveGState()
        // Shadow and body.
        ctx.setShadow(offset: CGSize(width: 0, height: 4 * s), blur: 14 * s, color: UIColor.black.withAlphaComponent(0.28).cgColor)
        ctx.setFillColor(cg(Palette.bubble, 1))
        ctx.addPath(shape.cgPath)
        ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        // Tail down to the spot the sound comes from.
        if tail && !clipped {
            ctx.move(to: CGPoint(x: anchor.x - 8 * s, y: by + h - 1))
            ctx.addLine(to: CGPoint(x: anchor.x + 8 * s, y: by + h - 1))
            ctx.addLine(to: anchor)
            ctx.closePath()
            ctx.fillPath()
        }
        ctx.addPath(shape.cgPath)
        ctx.setStrokeColor(cg(ink, grey ? (highContrast ? 0.85 : 0.5) : (highContrast ? 1 : 0.9)))
        ctx.setLineWidth((highContrast ? 3.5 : 2) * s)
        ctx.strokePath()

        // Icon disc.
        let icon = CGPoint(x: bx + pad + r, y: by + h / 2)
        ctx.setFillColor(grey ? cg(Palette.muted, 0.35) : cg(col, 1))
        ctx.fillEllipse(in: CGRect(x: icon.x - r, y: icon.y - r, width: 2 * r, height: 2 * r))
        let iconColor = grey ? Palette.fg.resolvedColor(with: traitCollection) : Palette.ink(for: ev.kind.urgency)
        drawSymbol(ev.kind.symbol, center: icon, box: 19 * s, color: iconColor)

        // Name and distance (or loudness).
        let tx = icon.x + r + 9 * s
        let nameBaseline = by + h / 2 + 1 * s, subBaseline = by + h / 2 + 15 * s
        name.draw(at: CGPoint(x: tx, y: nameBaseline - nameFont.ascender),
                  withAttributes: [.font: nameFont, .foregroundColor: (grey ? Palette.muted : Palette.fg).resolvedColor(with: traitCollection)])
        sub.draw(at: CGPoint(x: tx, y: subBaseline - subFont.ascender),
                 withAttributes: [.font: subFont, .foregroundColor: Palette.muted.resolvedColor(with: traitCollection)])

        // Direction arrow, as seen from the driver's seat. Without a direction: a ring for "around you".
        let ax = bx + bw - pad - aw / 2, ay = by + h / 2
        ctx.setFillColor(cg(ink, 1))
        if let bearing = ev.bearing {
            ctx.translateBy(x: ax, y: ay)
            ctx.rotate(by: CGFloat(bearing * .pi / 180))
            ctx.move(to: CGPoint(x: 0, y: -aw * 0.45))
            ctx.addLine(to: CGPoint(x: aw * 0.36, y: aw * 0.3))
            ctx.addLine(to: CGPoint(x: 0, y: aw * 0.12))
            ctx.addLine(to: CGPoint(x: -aw * 0.36, y: aw * 0.3))
            ctx.closePath()
            ctx.fillPath()
        } else {
            ctx.setStrokeColor(cg(ink, 1))
            ctx.setLineWidth(2 * s)
            ctx.strokeEllipse(in: CGRect(x: ax - aw * 0.4, y: ay - aw * 0.4, width: aw * 0.8, height: aw * 0.8))
            ctx.fillEllipse(in: CGRect(x: ax - aw * 0.14, y: ay - aw * 0.14, width: aw * 0.28, height: aw * 0.28))
        }
        ctx.restoreGState()
    }

    private func drawSymbol(_ name: String, center: CGPoint, box: CGFloat, color: UIColor) {
        let config = UIImage.SymbolConfiguration(pointSize: box * 0.8, weight: .bold)
        guard let image = (UIImage(systemName: name, withConfiguration: config) ?? UIImage(systemName: "waveform", withConfiguration: config))?
            .withTintColor(color, renderingMode: .alwaysOriginal) else { return }
        let size = image.size
        let k = min(box / size.width, box / size.height, 1)
        let w = size.width * k, h = size.height * k
        image.draw(in: CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h))
    }
}

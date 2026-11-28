import UIKit

/// Draws the sounds on top of the map, kept minimal for a glance while driving:
/// - the car, as a blue arrow like in Apple Maps;
/// - for each sound with a direction, a rounded light along the screen border on the side the sound comes from. It
///   sits a little in from the edge and wraps round the corners for diagonal directions. The louder the sound, the
///   longer, thicker and brighter the light. One round icon inside it says what the sound is;
/// - a sound without a direction lights the whole border faintly, with its icon above the car.
/// No text: the colour says how serious it is (`Palette.color(for:)`), the icon says what it is.
final class SoundOverlayView: UIView {
    weak var engine: SoundEngine?
    weak var host: SoundMapView?
    var contentInsets: UIEdgeInsets = .zero
    /// CarPlay: the icon becomes a small black pill with the icon and one word, like the iPhone's Dynamic Island.
    var showsWords = false
    private var area: CGRect = .zero

    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }
    /// Set at the start of each frame from DisplaySettings: brighter, thicker lights.
    private var highContrast = false
    private let rings = SoundRingRenderer()

    override func draw(_ rect: CGRect) {
        guard let engine, let host, let ctx = UIGraphicsGetCurrentContext() else { return }
        let t = engine.time
        let area = bounds.inset(by: safeAreaInsets).inset(by: contentInsets)
        guard area.width > 60, area.height > 60 else { return }
        self.area = area
        highContrast = DisplaySettings.highContrast(for: traitCollection)
        // "Larger bubbles" makes lights and icons bigger; the clamp keeps them sensible on a small CarPlay screen.
        let scale = clamp(min(area.width, area.height) / 320, 0.7, 1.3) * DisplaySettings.bubbleScale

        let shown = engine.events.filter { $0.isVisible && $0.age >= 0 }
        // Least serious first, so the most serious ends up on top.
        let ordered = shown.sorted { rank($0) < rank($1) }
        let border = Border(rect: area.insetBy(dx: 10 * scale, dy: 10 * scale), radius: 28 * scale)
        let car = host.carPoint

        if host.showsRings {
            // Radar on top of the map, around the car: the edge lights for sounds with a direction, then the rings
            // (which draw the car and the "around you" sounds themselves). Leave room for labels (~34 pt) outside the outer ring.
            for ev in ordered {
                if let bearing = ev.bearing {
                    drawEdgeLight(ctx, ev: ev, bearing: bearing, area: area, border: border, scale: scale, t: t)
                }
            }
            let room = min(car.x - area.minX, area.maxX - car.x, car.y - area.minY, area.maxY - car.y)
            let radius = clamp(room - 34, 60, 230)
            rings.draw(ctx, in: area, center: car, radius: radius, engine: engine, traits: traitCollection, highContrast: highContrast)
            return
        }
        var aroundCount = 0

        for ev in ordered {
            if let bearing = ev.bearing {
                drawEdgeLight(ctx, ev: ev, bearing: bearing, area: area, border: border, scale: scale, t: t)
            } else {
                let icon = CGPoint(x: car.x, y: car.y - (44 + CGFloat(aroundCount) * 40) * scale)
                drawAroundLight(ctx, ev: ev, border: border, icon: icon, scale: scale, t: t)
                aroundCount += 1
            }
        }
        drawPuck(ctx, at: car)
    }

    // MARK: Lights

    private func drawEdgeLight(_ ctx: CGContext, ev: SoundEvent, bearing: Double, area: CGRect, border: Border,
                               scale: CGFloat, t: Double) {
        let (grow, fade) = animation(ev)
        guard grow > 0, fade > 0.02 else { return }
        let loud = CGFloat(ev.loudness)
        let col = colorFor(ev, t: t)

        // Centre of the light: where the sound's direction meets the border.
        let s0 = border.nearestLength(to: edgePoint(bearing: bearing, area: area))
        let length = min(border.total * 0.42, (90 + 270 * loud) * scale) * grow
        let width = (5 + 10 * loud) * scale * (highContrast ? 1.3 : 1)
        let points = border.segment(center: s0, length: length)
        guard points.count > 1 else { return }
        let path = CGMutablePath()
        path.addLines(between: points)

        let alpha = fade * (0.8 + 0.2 * pulseOf(ev, t: t))
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        // Glow, then the light itself, then a brighter core so it looks lit rather than painted.
        ctx.setShadow(offset: .zero, blur: (14 + 22 * loud) * scale, color: cg(col, 0.95 * alpha))
        ctx.setStrokeColor(cg(col, alpha))
        ctx.setLineWidth(width)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.35 * alpha).cgColor)
        ctx.setLineWidth(width * 0.35)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()

        // One round icon just inside the light, towards the middle of the screen.
        let p = border.point(at: s0)
        let mid = CGPoint(x: area.midX, y: area.midY)
        let dx = mid.x - p.x, dy = mid.y - p.y, d = max(hypot(dx, dy), 1)
        let r = (14 + 6 * loud) * scale
        let gap = width / 2 + 7 * scale + r
        drawIcon(ctx, ev: ev, center: CGPoint(x: p.x + dx / d * gap, y: p.y + dy / d * gap), radius: r * grow, color: col, alpha: fade)
    }

    /// No direction: the whole border glows faintly; the icon sits above the car.
    private func drawAroundLight(_ ctx: CGContext, ev: SoundEvent, border: Border, icon: CGPoint, scale: CGFloat, t: Double) {
        let (grow, fade) = animation(ev)
        guard grow > 0, fade > 0.02 else { return }
        let loud = CGFloat(ev.loudness)
        let col = colorFor(ev, t: t)
        let alpha = fade * grow * (0.35 + 0.25 * loud) * pulseOf(ev, t: t)
        let path = CGMutablePath()
        path.addLines(between: border.points)
        path.closeSubpath()
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 16 * scale, color: cg(col, alpha))
        ctx.setStrokeColor(cg(col, alpha))
        ctx.setLineWidth((3 + 4 * loud) * scale)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
        drawIcon(ctx, ev: ev, center: icon, radius: (13 + 5 * loud) * scale * grow, color: col, alpha: fade)
    }

    private func drawIcon(_ ctx: CGContext, ev: SoundEvent, center c: CGPoint, radius r: CGFloat, color: UIColor, alpha: CGFloat) {
        guard r > 1 else { return }
        if showsWords { drawPill(ctx, ev: ev, center: c, radius: r, color: color, alpha: alpha); return }
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 8, color: UIColor.black.withAlphaComponent(0.3 * alpha).cgColor)
        ctx.setFillColor(cg(color, alpha))
        ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.85 * alpha).cgColor)
        ctx.setLineWidth(2)
        ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        ctx.restoreGState()
        let ink = Palette.ink(for: ev.kind)
        drawSymbol(ev.kind.symbol, center: c, box: r * 1.15, color: ink.withAlphaComponent(alpha))
    }

    /// Black capsule with the coloured icon and one word, kept inside the screen.
    private func drawPill(_ ctx: CGContext, ev: SoundEvent, center c: CGPoint, radius r: CGFloat, color: UIColor, alpha: CGFloat) {
        let h = 2 * r, iconR = r - 4
        let font = UIFont.systemFont(ofSize: r * 0.95, weight: .semibold)
        let word = ev.kind.shortLabel as NSString
        let tw = word.size(withAttributes: [.font: font]).width
        let w = 4 + 2 * iconR + 7 + tw + r * 0.7
        var box = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
        box.origin.x = clamp(box.minX, area.minX + 4, area.maxX - w - 4)
        box.origin.y = clamp(box.minY, area.minY + 4, area.maxY - h - 4)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 8, color: UIColor.black.withAlphaComponent(0.35 * alpha).cgColor)
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.88 * alpha).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: box, cornerRadius: h / 2).cgPath)
        ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        let ic = CGPoint(x: box.minX + 4 + iconR, y: box.midY)
        ctx.setFillColor(cg(color, alpha))
        ctx.fillEllipse(in: CGRect(x: ic.x - iconR, y: ic.y - iconR, width: 2 * iconR, height: 2 * iconR))
        ctx.restoreGState()
        drawSymbol(ev.kind.symbol, center: ic, box: iconR * 1.15, color: Palette.ink(for: ev.kind).withAlphaComponent(alpha))
        word.draw(at: CGPoint(x: ic.x + iconR + 7, y: box.midY - font.lineHeight / 2),
                  withAttributes: [.font: font, .foregroundColor: UIColor.white.withAlphaComponent(alpha)])
    }

    // MARK: Timing and colour

    /// Grows in over 0.35 s and fades out over the last 0.3 s.
    private func animation(_ ev: SoundEvent) -> (grow: CGFloat, fade: CGFloat) {
        let grow = reduceMotion ? 1 : 1 - pow(1 - CGFloat(clamp(ev.age / 0.35, 0, 1)), 3)
        let fade = CGFloat(clamp((ev.life - ev.age) / 0.3, 0, 1))
        return (grow, fade)
    }

    /// 1.5 Hz pulse for the most serious sounds, well under the 3 Hz photosensitivity limit.
    private func pulseOf(_ ev: SoundEvent, t: Double) -> CGFloat {
        guard !reduceMotion, ev.kind.urgency == .critical else { return 1 }
        return CGFloat(0.6 + 0.4 * sin(t * .pi * 3))
    }

    /// Sirens alternate red and blue once a second; everything else has its severity colour.
    private func colorFor(_ ev: SoundEvent, t: Double) -> UIColor {
        if ev.kind == .siren && !reduceMotion { return Int(floor(t * 2)) % 2 == 1 ? Palette.sirenBlue : Palette.danger }
        return Palette.color(for: ev.kind)
    }

    private func rank(_ ev: SoundEvent) -> Double {
        let c = Palette.color(for: ev.kind)
        let severity: Double = c === Palette.danger ? 3 : c === Palette.warning ? 2 : c === Palette.notice ? 1 : 0
        return severity + ev.prominence / 1000
    }

    private func cg(_ c: UIColor, _ alpha: CGFloat) -> CGColor {
        c.resolvedColor(with: traitCollection).withAlphaComponent(clamp(alpha, 0, 1)).cgColor
    }

    // MARK: Geometry

    /// Where a line from the middle of the screen in the sound's direction leaves it. The line is scaled to the
    /// screen's shape, so 45° always ends in a corner and 90° in the middle of the side.
    private func edgePoint(bearing: Double, area: CGRect) -> CGPoint {
        let a = bearing * .pi / 180
        let dx = CGFloat(sin(a)) * area.width / 2, dy = CGFloat(-cos(a)) * area.height / 2
        let k = 1 / max(abs(dx) / (area.width / 2), abs(dy) / (area.height / 2), 1e-6)
        return CGPoint(x: area.midX + dx * k, y: area.midY + dy * k)
    }

    /// The screen border as a rounded rectangle, sampled into points, so a light can follow it round the corners.
    private struct Border {
        let points: [CGPoint]
        let lengths: [CGFloat]
        let total: CGFloat

        init(rect: CGRect, radius: CGFloat) {
            let r = max(1, min(radius, rect.width / 2, rect.height / 2))
            var pts: [CGPoint] = []
            func line(_ a: CGPoint, _ b: CGPoint) {
                let n = max(1, Int(hypot(b.x - a.x, b.y - a.y) / 4))
                for i in 0..<n {
                    let f = CGFloat(i) / CGFloat(n)
                    pts.append(CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f))
                }
            }
            func arc(_ c: CGPoint, from a0: CGFloat) {
                for i in 0..<10 {
                    let a = a0 + CGFloat(i) / 10 * .pi / 2
                    pts.append(CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a)))
                }
            }
            // Clockwise on screen, starting at the top edge.
            line(CGPoint(x: rect.minX + r, y: rect.minY), CGPoint(x: rect.maxX - r, y: rect.minY))
            arc(CGPoint(x: rect.maxX - r, y: rect.minY + r), from: -.pi / 2)
            line(CGPoint(x: rect.maxX, y: rect.minY + r), CGPoint(x: rect.maxX, y: rect.maxY - r))
            arc(CGPoint(x: rect.maxX - r, y: rect.maxY - r), from: 0)
            line(CGPoint(x: rect.maxX - r, y: rect.maxY), CGPoint(x: rect.minX + r, y: rect.maxY))
            arc(CGPoint(x: rect.minX + r, y: rect.maxY - r), from: .pi / 2)
            line(CGPoint(x: rect.minX, y: rect.maxY - r), CGPoint(x: rect.minX, y: rect.minY + r))
            arc(CGPoint(x: rect.minX + r, y: rect.minY + r), from: .pi)
            points = pts
            var lens: [CGFloat] = [0]
            for i in 1..<pts.count { lens.append(lens[i - 1] + hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)) }
            lengths = lens
            total = lens.last! + hypot(pts[0].x - pts[pts.count - 1].x, pts[0].y - pts[pts.count - 1].y)
        }

        func nearestLength(to p: CGPoint) -> CGFloat {
            var best = 0, bestD = CGFloat.infinity
            for (i, q) in points.enumerated() {
                let d = (q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y)
                if d < bestD { bestD = d; best = i }
            }
            return lengths[best]
        }

        /// The point at distance s along the border (wraps round).
        func point(at s: CGFloat) -> CGPoint {
            var s = s.truncatingRemainder(dividingBy: total)
            if s < 0 { s += total }
            var lo = 0, hi = lengths.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if lengths[mid] <= s { lo = mid } else { hi = mid - 1 }
            }
            let a = points[lo], b = points[(lo + 1) % points.count]
            let segEnd = lo + 1 < lengths.count ? lengths[lo + 1] : total
            let f = (s - lengths[lo]) / max(segEnd - lengths[lo], 0.001)
            return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
        }

        func segment(center s: CGFloat, length: CGFloat) -> [CGPoint] {
            guard length > 1 else { return [] }
            return stride(from: s - length / 2, through: s + length / 2, by: 3).map { point(at: $0) }
        }
    }

    // MARK: Car and icons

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

import AppKit
import SwiftUI

/// The "Surround view" window for the office Mac: the setup seen from above, with every sound the iPhone hears drawn
/// in its direction. Opens from the menu bar menu, or at launch with `--surround` (full screen).
final class SurroundWindowController: NSObject, NSWindowDelegate {
    let receiver: SceneReceiver
    private let window: NSWindow

    init(receiver: SceneReceiver) {
        self.receiver = receiver
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 820),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "HeadsUp · Surround view"
        window.minSize = NSSize(width: 640, height: 520)
        window.collectionBehavior = [.fullScreenPrimary]
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.contentView = NSHostingView(rootView: SurroundView(receiver: receiver))
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("SurroundView")
    }

    func show(fullScreen: Bool = false) {
        receiver.start()
        // A menu-bar-only app can't keep a window in front or in full screen; act as a normal app while it is open.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if fullScreen && !window.styleMask.contains(.fullScreen) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.window.toggleFullScreen(nil) }
        }
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    /// Renders the window's content to a PNG (`--surround --snapshot <png>`), without Screen Recording permission.
    func snapshot(to url: URL) {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}

struct SurroundView: View {
    @ObservedObject var receiver: SceneReceiver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        // ~30 frames a second is plenty for sounds that move at walking or driving speed.
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
            Canvas { ctx, size in
                receiver.advance()
                SurroundRenderer(receiver: receiver, time: context.date.timeIntervalSinceReferenceDate,
                                 reduceMotion: reduceMotion, highContrast: contrast == .increased).draw(&ctx, size: size)
            }
        }
        .background(contrast == .increased ? Color.black : Color(hex: 0x070A0D))
        .overlay(alignment: .topLeading) { header.padding(18) }
        .overlay(alignment: .top) { alertBanner.padding(.top, 16) }
        .overlay(alignment: .bottom) { statusBar.padding(14) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilitySummary)
    }

    // MARK: Text around the drawing

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            (Text("HEADS").foregroundColor(.white) + Text("UP").foregroundColor(Color(hex: 0xFF5252)))  // "UP" in the logo's red
                .font(.system(size: 22, weight: .heavy)).kerning(1)
            Text("Surround view").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
        }
    }

    @ViewBuilder private var alertBanner: some View {
        if let alert = receiver.latest?.alert {
            let kind = SceneKind(rawValue: alert.kind)
            let color = kind?.color ?? .orange
            HStack(spacing: 14) {
                Image(systemName: kind?.symbol ?? "waveform")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(kind?.ink ?? .black)
                    .frame(width: 58, height: 58)
                    .background(color, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(alert.title.uppercased()).font(.system(size: 26, weight: .heavy)).foregroundStyle(color)
                    Text("\(alert.whereLine) · \(alert.detailLine)").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    if !alert.hint.isEmpty {
                        Text(alert.hint).font(.system(size: 14)).foregroundStyle(.white.opacity(0.75))
                    }
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(Color(hex: 0x0F151A, opacity: 0.94), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(color, lineWidth: 2))
            .frame(maxWidth: 560)
        }
    }

    private var statusBar: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            HStack(spacing: 10) {
                Circle().fill(statusColor).frame(width: 9, height: 9)
                Text(statusText).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                if let pod = receiver.latest?.podLevels {
                    Text("· pod L \(Int(pod.left)) R \(Int(pod.right)) rear \(Int(pod.rear)) dB")
                        .font(.system(size: 13)).monospacedDigit().foregroundStyle(.white.opacity(0.6))
                }
            }
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Color(hex: 0x151D24, opacity: 0.9), in: Capsule())
        }
    }

    private var packetAge: Double? { receiver.lastPacket.map { SceneReceiver.now - $0 } }

    private var statusText: String {
        let modes = ["live": "Live microphone", "demo": "Demo drive", "replay": "Recorded drive"]
        let mode = receiver.latest.map { modes[$0.mode] ?? $0.mode } ?? ""
        switch receiver.status {
        case .fake:
            return "Test mode (--fake-scene) · synthetic sounds and pod levels"
        case .searching:
            return "Searching for the iPhone…" + (packetAge.map { " · last packet \(Self.seconds($0)) ago" } ?? "")
        case .connecting(let name):
            return "Connecting to \(name)…"
        case .connected(let name):
            guard let age = packetAge else { return "Connected to \(name) · waiting for the first packet" }
            if age > SceneReceiver.timeout { return "Connected to \(name) · nothing for \(Self.seconds(age))" }
            return "Connected to \(name) · \(mode) · last packet \(Self.seconds(age)) ago"
        }
    }

    private var statusColor: Color {
        switch receiver.status {
        case .fake: return Color(hex: 0xFFB224)
        case .connected where (packetAge ?? 99) <= SceneReceiver.timeout: return Color(hex: 0x4FD18B)
        case .connecting, .connected: return Color(hex: 0xFFB224)
        case .searching: return Color(hex: 0x8193A0)
        }
    }

    private static func seconds(_ s: Double) -> String { s < 10 ? String(format: "%.1f s", s) : "\(Int(s)) s" }

    private var accessibilitySummary: String {
        let names = receiver.tracks.values.filter { SceneReceiver.now - $0.lastSeen < 0.5 }.map { tr in
            tr.bearing.map { "\(tr.label), \(Compass.sector($0))" } ?? "\(tr.label), around"
        }
        return names.isEmpty ? "Surround view. No sounds right now. \(statusText)" : "Surround view. " + names.joined(separator: "; ")
    }
}

// MARK: Drawing

/// Draws one frame. Directions: up is ahead, down is behind, as on the iPhone's radar.
/// Louder sounds sit closer to the middle and are bigger. Nothing flashes faster than 1 Hz (sirens alternate red and
/// blue once a second), and with Reduce Motion nothing alternates or pulses at all.
struct SurroundRenderer {
    let receiver: SceneReceiver
    let time: Double
    let reduceMotion: Bool
    let highContrast: Bool
    /// The small surround view in the corner: centred, no labels or text, everything scaled to the size.
    var compact = false

    private var fg: Color { .white }
    /// Scale for line widths and dots: 1 in the big window, smaller in the corner view.
    var k: CGFloat = 1  // not private: that would make the memberwise initializer private
    private var muted: Color { highContrast ? Color(hex: 0xC3CFD7) : Color(hex: 0x8193A0) }

    func draw(_ ctx: inout GraphicsContext, size: CGSize) {
        var me = self
        me.drawFrame(&ctx, size: size)
    }

    private mutating func drawFrame(_ ctx: inout GraphicsContext, size: CGSize) {
        let c: CGPoint, R: CGFloat
        if compact {
            c = CGPoint(x: size.width / 2, y: size.height / 2)
            R = max(20, min(size.width, size.height) / 2 - 6)
            k = R / 260
        } else {
            // Room above for the alert banner, below for "around" labels and the status bar.
            c = CGPoint(x: size.width / 2, y: size.height / 2 + 40)
            R = max(120, min(size.width - 120, size.height - 300) / 2)
        }
        drawRings(&ctx, c: c, R: R)

        let now = SceneReceiver.now
        let tracks = receiver.tracks.values.sorted { $0.firstSeen < $1.firstSeen }
        let topID = receiver.latest?.alert?.id

        for tr in tracks { drawTrail(&ctx, tr, c: c, R: R, now: now) }

        var aroundIndex = 0
        // Quieter first, so the most important ends up on top.
        let active = tracks.filter { now - $0.lastSeen < 0.5 }
            .sorted { ($0.kind?.isCritical == true ? 1 : 0, $0.loudness) < ($1.kind?.isCritical == true ? 1 : 0, $1.loudness) }
        for tr in active {
            if let bearing = tr.bearing {
                drawSound(&ctx, tr, bearing: bearing, c: c, R: R, isTop: tr.id == topID)
            } else {
                drawAround(&ctx, tr, c: c, R: R, index: aroundIndex, isTop: tr.id == topID)
                aroundIndex += 1
            }
        }

        let pod = receiver.latest?.podLevels
        if let arrow = receiver.latest?.arrow, let b = arrow.bearing {
            drawArrow(&ctx, c: c, R: R, bearing: b, strength: arrow.strength, color: Color(hex: 0x3FD8C6), label: nil)
        }
        if let pod, let b = pod.bearing {
            // The raw direction from the pod, even when the classifier can't name the sound.
            let unnamed = active.allSatisfy { $0.bearing == nil }
            drawArrow(&ctx, c: c, R: R, bearing: b, strength: pod.strength, color: fg.opacity(0.85),
                      label: unnamed ? "Noise from the \(Compass.sector(b))" : nil)
        }
        drawSetup(&ctx, c: c, R: R, pod: pod)
    }

    // MARK: Pieces

    private func point(_ c: CGPoint, _ bearing: Double, _ r: CGFloat) -> CGPoint {
        let a = bearing * .pi / 180
        return CGPoint(x: c.x + r * CGFloat(sin(a)), y: c.y - r * CGFloat(cos(a)))
    }

    private func circle(_ c: CGPoint, _ r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
    }

    private func drawRings(_ ctx: inout GraphicsContext, c: CGPoint, R: CGFloat) {
        ctx.fill(circle(c, R * 1.02), with: .color(Color(hex: 0x0F151A)))
        for f in [0.45, 0.7, 0.95] as [CGFloat] {
            ctx.stroke(circle(c, R * f), with: .color(muted.opacity(highContrast ? 0.8 : 0.4)), lineWidth: (highContrast ? 2.5 : 1.6) * max(k, 0.6))
        }
        for b in stride(from: 0.0, to: 360, by: 45) {
            var p = Path()
            p.move(to: point(c, b, R * 0.2))
            p.addLine(to: point(c, b, R * 0.95))
            ctx.stroke(p, with: .color(muted.opacity(0.15)), style: StrokeStyle(lineWidth: 1, dash: [3, 6]))
        }
        for (b, word) in [(0.0, "AHEAD"), (90.0, "RIGHT"), (180.0, "BEHIND"), (270.0, "LEFT")] where !compact {
            ctx.draw(Text(word).font(.system(size: 13, weight: .bold)).kerning(1.5).foregroundColor(muted),
                     at: point(c, b, R * 1.08))
        }
    }

    /// Unimportant sounds (people, in-car sounds, unknown) are grey everywhere on the Mac, as in the edge lights.
    private func color(for tr: SceneReceiver.Track) -> Color {
        guard let kind = tr.kind, SceneTier(kind) != .minor else { return SceneTier.grey }
        if kind == .siren && !reduceMotion && Int(floor(time * 2)) % 2 == 1 { return SceneKind.sirenBlue }
        return kind.color
    }

    private func drawTrail(_ ctx: inout GraphicsContext, _ tr: SceneReceiver.Track, c: CGPoint, R: CGFloat, now: Double) {
        guard tr.trail.count > 1 else { return }
        let col = SceneTier(tr.kind) == .minor ? SceneTier.grey : (tr.kind?.color ?? muted)
        for p in tr.trail {
            let fade = max(0, 1 - (now - p.time) / SceneReceiver.trailSeconds)
            let r = R * (0.95 - 0.42 * CGFloat(p.loudness))
            let dot = (2 + 4 * CGFloat(p.loudness)) * max(k, 0.5)
            ctx.fill(circle(point(c, p.bearing, r), dot), with: .color(col.opacity(0.45 * fade)))
        }
    }

    private func drawSound(_ ctx: inout GraphicsContext, _ tr: SceneReceiver.Track, bearing: Double, c: CGPoint, R: CGFloat, isTop: Bool) {
        let loud = CGFloat(tr.loudness)
        let col = color(for: tr)
        let r = R * (0.95 - 0.42 * loud)
        let span = (14 + 26 * Double(loud)) * .pi / 180
        let th = (bearing - 90) * .pi / 180
        var arc = Path()
        arc.addArc(center: c, radius: r, startAngle: .radians(th - span), endAngle: .radians(th + span), clockwise: false)
        ctx.stroke(arc, with: .color(col), style: StrokeStyle(lineWidth: (5 + 16 * loud) * (highContrast ? 1.25 : 1) * k, lineCap: .round))
        if isTop {
            var echo = Path()
            echo.addArc(center: c, radius: R * 0.95 + 8, startAngle: .radians(th - span * 1.3), endAngle: .radians(th + span * 1.3), clockwise: false)
            ctx.stroke(echo, with: .color(col.opacity(0.55)), style: StrokeStyle(lineWidth: 4 * k, lineCap: .round))
        }
        let p = point(c, bearing, r)
        let dot = (12 + 16 * loud) * max(k, 0.45)
        ctx.fill(circle(p, dot), with: .color(col))
        ctx.stroke(circle(p, dot), with: .color(.white.opacity(0.85)), lineWidth: compact ? 1 : 2)
        if let kind = tr.kind { drawSymbol(&ctx, kind.symbol, at: p, size: dot * 1.1, color: SceneTier(kind) == .minor ? .black : kind.ink) }

        guard !compact else { return }
        let trend = tr.trend == "approaching" ? (tr.live ? " · louder" : " · closer") : tr.trend == "movingAway" ? (tr.live ? " · quieter" : " · away") : ""
        let approx = tr.live && !tr.directionSolid ? " (approx.)" : ""
        label(&ctx, "\(tr.label) · \(Compass.sector(bearing))\(approx)\(trend)", at: point(c, bearing, r + dot + 22), color: col,
              ink: tr.kind?.ink ?? .black)
    }

    private func drawAround(_ ctx: inout GraphicsContext, _ tr: SceneReceiver.Track, c: CGPoint, R: CGFloat, index: Int, isTop: Bool) {
        let col = color(for: tr)
        let pulse = reduceMotion ? 1 : 0.75 + 0.25 * sin(time * .pi)  // 0.5 Hz breathing, far below 3 Hz
        ctx.stroke(circle(c, R * 0.82), with: .color(col.opacity((isTop ? 0.6 : 0.35) * pulse)),
                   lineWidth: (4 + 10 * CGFloat(tr.loudness)) * (highContrast ? 1.3 : 1) * k)
        guard !compact else { return }
        let place = tr.kind?.isInCabin == true ? "in the car" : "around"
        label(&ctx, "\(tr.label) · \(place)", at: CGPoint(x: c.x, y: c.y + R * 0.82 + 24 + CGFloat(index) * 34), color: col,
              ink: tr.kind?.ink ?? .black)
    }

    private func drawArrow(_ ctx: inout GraphicsContext, c: CGPoint, R: CGFloat, bearing: Double, strength: Double, color: Color, label text: String?) {
        let start = point(c, bearing, R * 0.22)
        let end = point(c, bearing, R * (0.3 + 0.5 * CGFloat(min(1, max(0.15, strength)))))
        var p = Path()
        p.move(to: start)
        p.addLine(to: end)
        ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 3 * max(k, 0.5), lineCap: .round, dash: [8 * max(k, 0.5), 6 * max(k, 0.5)]))
        var head = Path()
        let a = (bearing - 90) * .pi / 180
        head.move(to: end)
        let hl = 14 * max(k, 0.5)
        head.addLine(to: CGPoint(x: end.x - hl * cos(a - 0.45), y: end.y - hl * sin(a - 0.45)))
        head.move(to: end)
        head.addLine(to: CGPoint(x: end.x - hl * cos(a + 0.45), y: end.y - hl * sin(a + 0.45)))
        ctx.stroke(head, with: .color(color), style: StrokeStyle(lineWidth: 3 * max(k, 0.5), lineCap: .round))
        if let text, !compact {
            label(&ctx, text, at: point(c, bearing, R * 0.86), color: Color(hex: 0x2A333B), ink: .white)
        }
    }

    /// The iPhone and the sensor pod in the middle, with the three sensors (left, right, behind) and their live levels.
    private func drawSetup(_ ctx: inout GraphicsContext, c: CGPoint, R: CGFloat, pod: PodLevelsWire?) {
        let unit = R * 0.1
        // Pod body: a rounded triangle around the phone, sensors at its corners.
        let sensors: [(String, CGPoint, Double?)] = [
            ("L", CGPoint(x: c.x - unit * 1.6, y: c.y - unit * 0.3), pod?.left),
            ("R", CGPoint(x: c.x + unit * 1.6, y: c.y - unit * 0.3), pod?.right),
            ("Rear", CGPoint(x: c.x, y: c.y + unit * 1.5), pod?.rear),
        ]
        var body = Path()
        body.move(to: sensors[0].1)
        body.addLine(to: sensors[1].1)
        body.addLine(to: sensors[2].1)
        body.closeSubpath()
        ctx.stroke(body, with: .color(muted.opacity(0.7)), style: StrokeStyle(lineWidth: unit * 0.5, lineCap: .round, lineJoin: .round))
        ctx.fill(body, with: .color(Color(hex: 0x151D24)))

        // The iPhone, portrait, top = ahead.
        let phone = CGRect(x: c.x - unit * 0.55, y: c.y - unit * 1.05, width: unit * 1.1, height: unit * 2)
        ctx.fill(Path(roundedRect: phone, cornerRadius: unit * 0.25), with: .color(Color(hex: 0x1B232A)))
        ctx.stroke(Path(roundedRect: phone, cornerRadius: unit * 0.25), with: .color(fg.opacity(0.9)), lineWidth: compact ? 1 : 2)
        ctx.fill(Path(roundedRect: CGRect(x: c.x - unit * 0.2, y: phone.minY + unit * 0.12, width: unit * 0.4, height: unit * 0.12),
                      cornerRadius: unit * 0.06), with: .color(fg.opacity(0.7)))

        for (name, p, db) in sensors {
            let lit = db.map { CGFloat(min(1, max(0, $0 / 30))) } ?? 0
            ctx.fill(circle(p, unit * 0.32), with: .color(db == nil ? muted : Color(hex: 0x3FD8C6).opacity(0.45 + 0.55 * Double(lit))))
            ctx.stroke(circle(p, unit * 0.32), with: .color(fg.opacity(0.9)), lineWidth: compact ? 1 : 1.5)
            if let db {
                // Live level bar next to the sensor: 0–30 dB above its background.
                let h = unit * 2.2, w = unit * 0.32
                // Outside the pod's outline: left of L, right of R, and right of and below the rear sensor.
                let x = name == "L" ? p.x - unit * 0.9 : name == "R" ? p.x + unit * 0.58 : p.x + unit * 0.7
                let y = name == "Rear" ? p.y - h * 0.2 : p.y - h / 2
                let frame = CGRect(x: x, y: y, width: w, height: h)
                ctx.fill(Path(roundedRect: frame, cornerRadius: w / 2), with: .color(muted.opacity(0.25)))
                let fill = CGRect(x: x, y: frame.maxY - h * lit, width: w, height: h * lit)
                let barColor = lit > 0.66 ? Color(hex: 0xFF8A00) : Color(hex: 0x3FD8C6)
                ctx.fill(Path(roundedRect: fill, cornerRadius: w / 2), with: .color(barColor))
                if !compact {
                    ctx.draw(Text("\(name) \(Int(db.rounded()))").font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundColor(muted),
                             at: CGPoint(x: x + w / 2, y: frame.maxY + 10))
                }
            } else if !compact {
                ctx.draw(Text(name).font(.system(size: 11, weight: .semibold)).foregroundColor(muted),
                         at: CGPoint(x: p.x, y: p.y + unit * 0.65))
            }
        }
    }

    private func drawSymbol(_ ctx: inout GraphicsContext, _ name: String, at p: CGPoint, size: CGFloat, color: Color) {
        var image = ctx.resolve(Image(systemName: name))
        image.shading = .color(color)
        let s = image.size
        guard s.width > 0, s.height > 0 else { return }
        let k = min(size / s.width, size / s.height)
        ctx.draw(image, in: CGRect(x: p.x - s.width * k / 2, y: p.y - s.height * k / 2, width: s.width * k, height: s.height * k))
    }

    private func label(_ ctx: inout GraphicsContext, _ text: String, at p: CGPoint, color: Color, ink: Color) {
        let resolved = ctx.resolve(Text(text.uppercased()).font(.system(size: 15, weight: .bold)).foregroundColor(ink))
        let s = resolved.measure(in: CGSize(width: 600, height: 60))
        let box = CGRect(x: p.x - s.width / 2 - 10, y: p.y - s.height / 2 - 5, width: s.width + 20, height: s.height + 10)
        ctx.fill(Path(roundedRect: box, cornerRadius: box.height / 2), with: .color(color))
        ctx.draw(resolved, at: p)
    }
}

import AppKit
import Combine
import SwiftUI

// MARK: Settings and controllers

/// Mac 1: shows what the iPhone setup hears (the scene from the HeadsUp display, via SceneReceiver) the same way the
/// iPhone does: a neon light along the screen edge on the side of the sound, with a small bubble for what it is.
/// Unimportant sounds are grey and faint. A small surround view can sit in the bottom-right corner.
/// Both float above every app and let clicks through, so they never get in the way of work.
/// Toggled in the menu bar; `--iphone-overlay` turns both on for one launch (Tools/demo/mac1.sh).
final class SceneDisplay: ObservableObject {
    static let shared = SceneDisplay()

    /// Edge lights for the iPhone's sounds.
    @Published var edgeLights: Bool {
        didSet {
            UserDefaults.standard.set(edgeLights, forKey: "scene.edgeLights")
            apply()
        }
    }
    /// The small surround view in the bottom-right corner.
    @Published var mini: Bool {
        didSet {
            UserDefaults.standard.set(mini, forKey: "scene.mini")
            apply()
        }
    }

    /// The sensor's live captions (what people say) as a grey line at the top middle. Off hides them at once and
    /// ignores new ones until switched on again. On by default.
    @Published var captions: Bool {
        didSet {
            UserDefaults.standard.set(captions, forKey: "scene.captions")
            if !captions { receiver?.clearWords() }
        }
    }

    private(set) var receiver: SceneReceiver?
    /// Hears the sensor box directly, so no HeadsUp display has to run (see SensorListener).
    private var listener: SensorListener?
    private var overlay: SceneOverlayController?
    private var miniPanel: MiniSurroundController?

    private init() {
        let d = UserDefaults.standard
        edgeLights = d.bool(forKey: "scene.edgeLights")
        mini = d.bool(forKey: "scene.mini")
        captions = d.object(forKey: "scene.captions") as? Bool ?? true
    }

    /// Called once at launch. `forceOn`: `--iphone-overlay` (edge lights and, unless `--no-mini`, the corner view).
    func configure(receiver: SceneReceiver, forceOn: Bool, noMini: Bool) {
        self.receiver = receiver
        if forceOn {
            edgeLights = true
            mini = !noMini
        }
        apply()
    }

    private func apply() {
        guard let receiver else { return }
        if edgeLights || mini {
            receiver.start()
            if listener == nil, !receiver.isFake { listener = SensorListener(receiver: receiver) }
            listener?.start()
        } else {
            listener?.stop()
        }
        if edgeLights {
            if overlay == nil { overlay = SceneOverlayController(receiver: receiver) }
            overlay?.show()
        } else {
            overlay?.hide()
        }
        if mini {
            if miniPanel == nil { miniPanel = MiniSurroundController(receiver: receiver) }
            miniPanel?.show()
        } else {
            miniPanel?.hide()
        }
    }

    /// `--snapshot <path>`: the edge lights into `<path>`, the corner view into `<path>-mini.png`.
    func snapshot(to url: URL) {
        overlay?.snapshot(to: url)
        let mini = url.deletingPathExtension().path + "-mini.png"
        miniPanel?.snapshot(to: URL(fileURLWithPath: mini))
    }
}

/// A transparent, click-through panel over the whole screen (with the menu bar), above every app, on every Space and
/// over full-screen apps. It never takes focus.
final class SceneOverlayController {
    private let panel: NSPanel
    private var cancellables: Set<AnyCancellable> = []

    init(receiver: SceneReceiver) {
        panel = ClickThroughPanel(frame: NSScreen.screens.first?.frame ?? .zero, level: .statusBar)
        panel.title = "HeadsUp iPhone overlay"
        let menuBar = NSScreen.screens.first.map { $0.frame.maxY - $0.visibleFrame.maxY } ?? 24
        panel.contentView = NSHostingView(rootView: SceneEdgeView(receiver: receiver, topInset: menuBar))
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.position() }
            .store(in: &cancellables)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .sink { [weak self] _ in if self?.panel.isVisible == true { self?.panel.orderFrontRegardless() } }
            .store(in: &cancellables)
    }

    func show() {
        position()
    }

    func hide() {
        panel.orderOut(nil)
    }

    private func position() {
        guard let screen = NSScreen.screens.first else { return }
        panel.setFrame(screen.frame, display: true)
        panel.orderFrontRegardless()
    }

    func snapshot(to url: URL) {
        ClickThroughPanel.snapshot(panel, to: url)
    }
}

/// The small surround view in the bottom-right corner: the setup from above with the sounds around it, no text.
final class MiniSurroundController {
    static let size = NSSize(width: 230, height: 252)
    private let panel: NSPanel
    private var cancellables: Set<AnyCancellable> = []

    init(receiver: SceneReceiver) {
        panel = ClickThroughPanel(frame: NSRect(origin: .zero, size: Self.size), level: .floating)
        panel.title = "HeadsUp mini surround"
        panel.contentView = NSHostingView(rootView: MiniSurroundView(receiver: receiver))
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in if self?.panel.isVisible == true { self?.position() } }
            .store(in: &cancellables)
    }

    func show() {
        position()
    }

    func hide() {
        panel.orderOut(nil)
    }

    /// Bottom right of the usable screen, clear of the Dock.
    private func position() {
        guard let screen = NSScreen.screens.first else { return }
        let v = screen.visibleFrame
        panel.setFrame(NSRect(x: v.maxX - Self.size.width - 16, y: v.minY + 16, width: Self.size.width, height: Self.size.height),
                       display: true)
        panel.orderFrontRegardless()
    }

    func snapshot(to url: URL) {
        ClickThroughPanel.snapshot(panel, to: url)
    }
}

/// Borderless, transparent, never takes focus, mouse clicks go through to the app below.
final class ClickThroughPanel: NSPanel {
    init(frame: NSRect, level: NSWindow.Level) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Renders the panel into a PNG, for screenshots without Screen Recording permission.
    static func snapshot(_ panel: NSPanel, to url: URL) {
        guard let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}

// MARK: Views

/// How strongly a sound is shown. Grey and faint for things that don't need attention.
enum SceneTier: Int, Comparable {
    case minor, important, urgent

    init(_ kind: SceneKind?) {
        guard let kind else { self = .minor; return }
        if kind.isCritical { self = .urgent } else if kind.isInCabin || kind == .people { self = .minor } else { self = .important }
    }

    static func < (a: SceneTier, b: SceneTier) -> Bool { a.rawValue < b.rawValue }

    static let grey = Color(hex: 0x9AA4AD)
}

struct SceneEdgeView: View {
    @ObservedObject var receiver: SceneReceiver
    let topInset: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
            Canvas { ctx, size in
                receiver.advance()
                SceneEdgeRenderer(receiver: receiver, time: context.date.timeIntervalSinceReferenceDate, topInset: topInset,
                                  reduceMotion: reduceMotion, highContrast: contrast == .increased).draw(&ctx, size: size)
            }
        }
        .allowsHitTesting(false)
    }
}

struct MiniSurroundView: View {
    @ObservedObject var receiver: SceneReceiver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 4) {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                Canvas { ctx, size in
                    receiver.advance()
                    SurroundRenderer(receiver: receiver, time: context.date.timeIntervalSinceReferenceDate,
                                     reduceMotion: reduceMotion, highContrast: contrast == .increased, compact: true).draw(&ctx, size: size)
                }
            }
            HStack(spacing: 5) {
                Circle().fill(statusColor).frame(width: 6, height: 6)
                Text(statusText).lineLimit(1)
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Color(hex: 0x8193A0))
        }
        .padding(8)
        .background(Color(hex: 0x070A0D).opacity(0.82), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(0.08)))
        .allowsHitTesting(false)
    }

    private var statusText: String {
        switch receiver.status {
        case .searching: return receiver.preferredSource.map { "Waiting for \($0)…" } ?? "Searching for the iPhone…"
        case .connecting(let name): return "Connecting to \(name)…"
        case .connected(let name): return name
        case .fake: return "Fake scene"
        }
    }

    private var statusColor: Color {
        switch receiver.status {
        case .connected, .fake: return Color(hex: 0x34C759)
        default: return Color(hex: 0xFF9F0A)
        }
    }
}

// MARK: Edge lights

/// The neon edge light, as on the iPhone and CarPlay (CarPilot/Map/SoundOverlayView.swift): for each sound with a
/// direction, a rounded light along the screen border on its side, a little in from the edge, wrapping round the
/// corners for diagonal directions. The louder, the longer, thicker and brighter. A small rounded bubble inside it says
/// what it is: icon and name for urgent and important sounds, a small grey icon for minor ones. A sound without a
/// direction lights the whole border faintly, with its bubble at the top middle.
/// The screen is a map seen from above: top edge = ahead, bottom = behind, sides = left and right.
/// Urgent sounds pulse at 1.5 Hz (below the 3 Hz photosensitivity limit), sirens alternate red and blue once a second;
/// with Reduce Motion nothing pulses or alternates.
struct SceneEdgeRenderer {
    let receiver: SceneReceiver
    let time: Double
    let topInset: CGFloat
    let reduceMotion: Bool
    let highContrast: Bool

    /// Tracks stay visible this long after their last update, fading out.
    static let linger = 1.5

    func draw(_ ctx: inout GraphicsContext, size: CGSize) {
        let area = CGRect(x: 0, y: topInset, width: size.width, height: size.height - topInset)
        guard area.width > 100, area.height > 100 else { return }
        let border = Border(rect: area.insetBy(dx: 12, dy: 12), radius: 30)
        let now = SceneReceiver.now
        let alertID = receiver.latest?.alert?.id
        // Least important first, so the most important ends up on top.
        let tracks = receiver.tracks.values.filter { now - $0.lastSeen < Self.linger }
            .sorted { (SceneTier($0.kind), $0.loudness) < (SceneTier($1.kind), $1.loudness) }
        var aroundIndex = 0
        var quiet: [SceneReceiver.Track] = []
        for tr in tracks {
            if let bearing = tr.bearing {
                drawEdgeLight(&ctx, tr, bearing: bearing, area: area, border: border, now: now, isAlert: tr.id == alertID)
            } else if SceneTier(tr.kind) == .minor {
                quiet.append(tr)
            } else {
                drawAround(&ctx, tr, area: area, border: border, now: now, index: aroundIndex, isAlert: tr.id == alertID)
                aroundIndex += 1
            }
        }
        // Unimportant sounds without a direction (Gemini's "Water running", "People talking"…) and the last words said:
        // one faint grey row at the top middle, out of the way.
        let rowY = area.minY + 30 + CGFloat(aroundIndex) * 48
        let rowBottom = drawQuietRow(&ctx, quiet, area: area, y: rowY, now: now)
        drawWords(&ctx, area: area, y: rowBottom + 8, now: now)
    }

    /// Small grey pills with icon and name, side by side, centred. Returns the row's bottom edge.
    private func drawQuietRow(_ ctx: inout GraphicsContext, _ tracks: [SceneReceiver.Track], area: CGRect, y: CGFloat, now: Double) -> CGFloat {
        guard !tracks.isEmpty else { return y }
        let h: CGFloat = 24, gap: CGFloat = 8
        let items = tracks.prefix(5).map { tr -> (GraphicsContext.ResolvedText, CGSize, Double, String) in
            let (_, fade) = animation(tr, now: now)
            let text = ctx.resolve(Text(tr.label).font(.system(size: 12, weight: .medium)).foregroundColor(SceneTier.grey.opacity(0.9 * fade)))
            return (text, text.measure(in: CGSize(width: 300, height: 40)), fade, tr.kind?.symbol ?? "waveform")
        }
        let widths = items.map { 10 + 14 + 6 + $0.1.width + 10 }
        var x = area.midX - (widths.reduce(0, +) + gap * CGFloat(items.count - 1)) / 2
        for (item, w) in zip(items, widths) {
            let (text, size, fade, symbol) = item
            let box = CGRect(x: x, y: y, width: w, height: h)
            ctx.fill(Path(roundedRect: box, cornerRadius: h / 2), with: .color(Color(hex: 0x14191E).opacity(0.7 * fade)))
            ctx.stroke(Path(roundedRect: box, cornerRadius: h / 2), with: .color(SceneTier.grey.opacity(0.35 * fade)), lineWidth: 1)
            drawSymbol(&ctx, symbol, at: CGPoint(x: box.minX + 10 + 7, y: box.midY), size: 13, color: SceneTier.grey.opacity(0.85 * fade))
            ctx.draw(text, at: CGPoint(x: box.minX + 10 + 14 + 6 + size.width / 2, y: box.midY))
            x += w + gap
        }
        return y + h
    }

    /// The last words the sensor heard (Gemini), as a grey caption for 8 s.
    private func drawWords(_ ctx: inout GraphicsContext, area: CGRect, y: CGFloat, now: Double) {
        guard SceneDisplay.shared.captions, let words = receiver.words, now - words.time < 8 else { return }
        let fade = min(1, max(0, (8 - (now - words.time)) / 1.5))
        let quote = "\u{201C}\(words.text)\u{201D}"
        let text = ctx.resolve(Text(quote).font(.system(size: 14, weight: .medium)).foregroundColor(.white.opacity(0.85 * fade)))
        let size = text.measure(in: CGSize(width: min(720, area.width - 80), height: 80))
        let box = CGRect(x: area.midX - size.width / 2 - 14, y: y, width: size.width + 28, height: size.height + 12)
        ctx.fill(Path(roundedRect: box, cornerRadius: 12), with: .color(Color(hex: 0x14191E).opacity(0.72 * fade)))
        ctx.draw(text, in: box.insetBy(dx: 14, dy: 6))
    }

    // MARK: Pieces

    private func animation(_ tr: SceneReceiver.Track, now: Double) -> (grow: CGFloat, fade: Double) {
        let grow = reduceMotion ? 1 : 1 - pow(1 - CGFloat(min(1, max(0, (now - tr.firstSeen) / 0.35))), 3)
        let age = now - tr.lastSeen
        let fade = age < 0.4 ? 1 : max(0, 1 - (age - 0.4) / (Self.linger - 0.4))
        return (grow, fade)
    }

    private func color(_ tr: SceneReceiver.Track, tier: SceneTier) -> Color {
        guard tier != .minor, let kind = tr.kind else { return SceneTier.grey }
        if kind == .siren && !reduceMotion && Int(floor(time * 2)) % 2 == 1 { return SceneKind.sirenBlue }
        return kind.color
    }

    private func pulse(_ tier: SceneTier) -> Double {
        guard tier == .urgent, !reduceMotion else { return 1 }
        return 0.65 + 0.35 * sin(time * .pi * 3)
    }

    private func drawEdgeLight(_ ctx: inout GraphicsContext, _ tr: SceneReceiver.Track, bearing: Double, area: CGRect,
                               border: Border, now: Double, isAlert: Bool) {
        let (grow, fade) = animation(tr, now: now)
        guard grow > 0, fade > 0.02 else { return }
        let tier = SceneTier(tr.kind)
        let minor = tier == .minor
        let loud = CGFloat(tr.loudness)
        let col = color(tr, tier: tier)

        let s0 = border.nearestLength(to: Self.edgePoint(bearing: bearing, area: area))
        let length = min(border.total * 0.4, minor ? 70 + 150 * loud : 110 + 320 * loud) * grow
        let width = (minor ? 3 + 3 * loud : 5 + 10 * loud) * (highContrast ? 1.3 : 1)
        let points = border.segment(center: s0, length: length)
        guard points.count > 1 else { return }
        var path = Path()
        path.addLines(points)
        let alpha = fade * (minor ? 0.45 : 0.92) * pulse(tier)
        let round = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)

        // Glow, then the light itself, then a brighter core, so it looks lit rather than painted.
        ctx.drawLayer { layer in
            layer.addFilter(.blur(radius: minor ? 5 : 10 + 14 * loud))
            layer.stroke(path, with: .color(col.opacity(alpha)), style: StrokeStyle(lineWidth: width * 1.8, lineCap: .round, lineJoin: .round))
        }
        ctx.stroke(path, with: .color(col.opacity(alpha)), style: round)
        if !minor {
            ctx.stroke(path, with: .color(.white.opacity(0.35 * alpha)), style: StrokeStyle(lineWidth: width * 0.35, lineCap: .round, lineJoin: .round))
        }

        // The bubble, just inside the light, towards the middle of the screen.
        let p = border.point(at: s0)
        let mid = CGPoint(x: area.midX, y: area.midY)
        let dx = mid.x - p.x, dy = mid.y - p.y, d = max(hypot(dx, dy), 1)
        let r: CGFloat = minor ? 12 : 15 + 4 * loud
        let gap = width / 2 + 10 + r
        let centre = CGPoint(x: p.x + dx / d * gap, y: p.y + dy / d * gap)
        drawBubble(&ctx, tr, tier: tier, at: centre, radius: r * grow, color: col, alpha: fade, area: area,
                   detail: isAlert ? Self.trendWord(tr) : nil)
    }

    private func drawAround(_ ctx: inout GraphicsContext, _ tr: SceneReceiver.Track, area: CGRect, border: Border, now: Double,
                            index: Int, isAlert: Bool) {
        let (grow, fade) = animation(tr, now: now)
        guard grow > 0, fade > 0.02 else { return }
        let tier = SceneTier(tr.kind)
        let col = color(tr, tier: tier)
        let loud = CGFloat(tr.loudness)
        if tier != .minor {
            var path = Path()
            path.addLines(border.points)
            path.closeSubpath()
            let alpha = fade * Double(grow) * (0.3 + 0.25 * Double(loud)) * pulse(tier)
            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: 12))
                layer.stroke(path, with: .color(col.opacity(alpha)), lineWidth: 8 + 6 * loud)
            }
            ctx.stroke(path, with: .color(col.opacity(alpha)), lineWidth: 2 + 3 * loud)
        }
        let r: CGFloat = tier == .minor ? 12 : 15 + 4 * loud
        let centre = CGPoint(x: area.midX, y: area.minY + 30 + r + CGFloat(index) * (2 * r + 10))
        drawBubble(&ctx, tr, tier: tier, at: centre, radius: r * grow, color: col, alpha: fade, area: area,
                   detail: tr.kind?.isInCabin == true ? "in the car" : "around you")
    }

    /// Urgent and important: a dark rounded bubble with the coloured icon and the name. Minor: a small grey icon only.
    private func drawBubble(_ ctx: inout GraphicsContext, _ tr: SceneReceiver.Track, tier: SceneTier, at c: CGPoint,
                            radius r: CGFloat, color: Color, alpha: Double, area: CGRect, detail: String?) {
        guard r > 2 else { return }
        let symbol = tr.kind?.symbol ?? "waveform"
        if tier == .minor {
            let box = CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
            ctx.fill(Path(ellipseIn: box), with: .color(Color(hex: 0x1C2228).opacity(0.75 * alpha)))
            ctx.stroke(Path(ellipseIn: box), with: .color(SceneTier.grey.opacity(0.5 * alpha)), lineWidth: 1)
            drawSymbol(&ctx, symbol, at: c, size: r * 1.05, color: SceneTier.grey.opacity(0.85 * alpha))
            return
        }
        let text = detail.map { "\(tr.label) · \($0)" } ?? tr.label
        let font = Font.system(size: r * 0.95, weight: .semibold)
        let resolved = ctx.resolve(Text(text).font(font).foregroundColor(.white.opacity(alpha)))
        let ts = resolved.measure(in: CGSize(width: 600, height: 80))
        let h = 2 * r, iconR = r - 4
        let w = 4 + 2 * iconR + 8 + ts.width + r * 0.75
        var box = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
        box.origin.x = min(max(box.minX, area.minX + 6), area.maxX - w - 6)
        box.origin.y = min(max(box.minY, area.minY + 6), area.maxY - h - 6)
        let capsule = Path(roundedRect: box, cornerRadius: h / 2)
        ctx.drawLayer { layer in
            layer.addFilter(.shadow(color: .black.opacity(0.35 * alpha), radius: 6, y: 2))
            layer.fill(capsule, with: .color(Color.black.opacity(0.86 * alpha)))
        }
        ctx.stroke(capsule, with: .color(color.opacity(0.55 * alpha)), lineWidth: 1)
        let ic = CGPoint(x: box.minX + 4 + iconR, y: box.midY)
        ctx.fill(Path(ellipseIn: CGRect(x: ic.x - iconR, y: ic.y - iconR, width: 2 * iconR, height: 2 * iconR)), with: .color(color.opacity(alpha)))
        drawSymbol(&ctx, symbol, at: ic, size: iconR * 1.15, color: (tr.kind?.ink ?? .white).opacity(alpha))
        ctx.draw(resolved, at: CGPoint(x: ic.x + iconR + 8 + ts.width / 2, y: box.midY))
    }

    private func drawSymbol(_ ctx: inout GraphicsContext, _ name: String, at p: CGPoint, size: CGFloat, color: Color) {
        var image = ctx.resolve(Image(systemName: name))
        image.shading = .color(color)
        let s = image.size
        guard s.width > 0, s.height > 0 else { return }
        let k = min(size / s.width, size / s.height)
        ctx.draw(image, in: CGRect(x: p.x - s.width * k / 2, y: p.y - s.height * k / 2, width: s.width * k, height: s.height * k))
    }

    private static func trendWord(_ tr: SceneReceiver.Track) -> String? {
        switch tr.trend {
        case "approaching": return tr.live ? "louder" : "closer"
        case "movingAway": return tr.live ? "quieter" : "moving away"
        default: return nil
        }
    }

    /// Where a line from the middle of the screen in the sound's direction leaves it, scaled to the screen's shape, so
    /// 45° always ends in a corner and 90° in the middle of the side.
    static func edgePoint(bearing: Double, area: CGRect) -> CGPoint {
        let a = bearing * .pi / 180
        let dx = CGFloat(sin(a)) * area.width / 2, dy = CGFloat(-cos(a)) * area.height / 2
        let k = 1 / max(abs(dx) / (area.width / 2), abs(dy) / (area.height / 2), 1e-6)
        return CGPoint(x: area.midX + dx * k, y: area.midY + dy * k)
    }

    /// The screen border as a rounded rectangle, sampled into points, so a light can follow it round the corners.
    struct Border {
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
            // Clockwise on screen, starting at the top edge (y grows downwards in SwiftUI).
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
}

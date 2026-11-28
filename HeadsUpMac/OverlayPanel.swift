import AppKit
import Combine
import SwiftUI

/// A transparent, click-through panel covering the whole screen, above every app, on every Space and over
/// full-screen apps. It never takes focus. It draws a small circle where each sound is.
///
/// The screen is a map seen from above with you in the middle: the top edge is ahead, the bottom edge is behind
/// you, the sides are left and right. A sound behind you on the right appears in the bottom-right corner.
final class OverlayController {
    private let panel: NSPanel
    private var cancellables: Set<AnyCancellable> = []

    init(model: AppModel) {
        panel = NSPanel(contentRect: NSScreen.screens.first?.frame ?? .zero,
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.title = "HeadsUp overlay"
        panel.contentView = NSHostingView(rootView: OverlayView().environmentObject(model))

        position()
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.position() }
            .store(in: &cancellables)
        // Spaces and full-screen changes can drop the panel behind; bring it back.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .sink { [weak self] _ in self?.panel.orderFrontRegardless() }
            .store(in: &cancellables)
    }

    /// Covers the screen with the menu bar.
    private func position() {
        guard let screen = NSScreen.screens.first else { return }
        panel.setFrame(screen.frame, display: true)
        panel.orderFrontRegardless()
    }

    /// Renders the overlay into a PNG, for screenshots without Screen Recording permission (`--snapshot <path>`).
    func snapshot(to url: URL) {
        guard let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}

/// Where on the screen a sound's circle goes.
enum ScreenSpot {
    static let diameter: CGFloat = 64
    /// Fire and CO alarms get a bigger circle.
    static let emergencyDiameter: CGFloat = 96
    /// Minor sounds (info) get a small grey circle.
    static let minorDiameter: CGFloat = 42

    /// Gap between the circle and the screen edge. Minor sounds sit close to the edge, out of the way; at the
    /// bottom that puts them lower on the screen.
    static func edgeGap(for urgency: Urgency) -> CGFloat { urgency == .info ? 6 : 26 }

    static func diameter(for urgency: Urgency) -> CGFloat {
        switch urgency {
        case .emergency: return emergencyDiameter
        case .info: return minorDiameter
        default: return diameter
        }
    }

    /// The point on the edge of `area` in the sound's direction, seen from the middle of the screen.
    /// No direction: top middle. Stereo (ahead and behind can't be told apart): middle of the left or right side.
    static func point(for place: SoundPlace, in area: CGRect, diameter: CGFloat = diameter, gap: CGFloat = 26) -> CGPoint {
        // Distance from the circle's centre to the edge of the usable area.
        let inset = gap + diameter / 2
        let centre = CGPoint(x: area.midX, y: area.midY)
        let halfW = area.width / 2 - inset, halfH = area.height / 2 - inset
        guard let bearing = place.bearing else { return CGPoint(x: centre.x, y: area.minY + inset) }
        let a = bearing * .pi / 180
        // Screen coordinates: x to the right, y down. Ahead (0°) is up.
        var dx = sin(a), dy = -cos(a)
        if place.frontBackAmbiguous {
            if abs(dx) < 0.3 { return CGPoint(x: centre.x, y: area.minY + inset) }
            dx = dx > 0 ? 1 : -1
            dy = 0
        }
        // Map the direction onto the edge so the diagonals land exactly in the corners, whatever the screen's shape:
        // behind right (135°) is the bottom-right corner, right (90°) the middle of the right edge.
        let m = max(abs(dx), abs(dy))
        return CGPoint(x: centre.x + CGFloat(dx / m) * halfW, y: centre.y + CGFloat(dy / m) * halfH)
    }
}

/// All current sounds, each as a small circle at its place on the screen. Nothing blinks or pulses: circles fade
/// in, glide when the sound moves (with Reduce Motion they jump instead), and fade out on their own.
struct OverlayView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            // Stay clear of the menu bar and the Dock.
            let area = usableArea(in: geo.size)
            let spots = layout(in: area)
            ZStack(alignment: .topLeading) {
                if model.emergency != nil {
                    EdgeGlow().frame(width: geo.size.width, height: geo.size.height).transition(.opacity)
                }
                ForEach(model.alerts) { alert in
                    let p = spots[alert.id] ?? CGPoint(x: area.midX, y: area.midY)
                    SoundBubble(alert: alert, labelAbove: p.y > area.midY, labelSide: labelSide(p, area))
                        .position(p)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85)))
                }
                if model.alerts.isEmpty && model.showListeningDot && !model.micOff {
                    ListeningDot().position(x: area.maxX - 10, y: area.minY + 4)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .animation(reduceMotion ? .linear(duration: 0.15) : .easeInOut(duration: 0.4), value: model.alerts)
        }
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
    }

    /// The screen without the menu bar and the Dock, in this view's coordinates (origin top left).
    private func usableArea(in size: CGSize) -> CGRect {
        guard let screen = NSScreen.screens.first else { return CGRect(origin: .zero, size: size) }
        let full = screen.frame, visible = screen.visibleFrame
        let top = full.maxY - visible.maxY, bottom = visible.minY - full.minY
        let left = visible.minX - full.minX, right = full.maxX - visible.maxX
        return CGRect(x: left, y: top, width: size.width - left - right, height: size.height - top - bottom)
    }

    /// Circle positions; a circle that would sit on top of another moves a little towards the middle.
    private func layout(in area: CGRect) -> [UUID: CGPoint] {
        var placed: [CGPoint] = []
        var result: [UUID: CGPoint] = [:]
        let centre = CGPoint(x: area.midX, y: area.midY)
        for alert in model.alerts {
            var p = ScreenSpot.point(for: alert.place, in: area, diameter: ScreenSpot.diameter(for: alert.urgency),
                                     gap: ScreenSpot.edgeGap(for: alert.urgency))
            var tries = 0
            while placed.contains(where: { hypot($0.x - p.x, $0.y - p.y) < 110 }) && tries < 4 {
                let v = CGPoint(x: centre.x - p.x, y: centre.y - p.y)
                let len = max(1, hypot(v.x, v.y))
                p = CGPoint(x: p.x + v.x / len * 110, y: p.y + v.y / len * 110)
                tries += 1
            }
            placed.append(p)
            result[alert.id] = p
        }
        return result
    }

    private func labelSide(_ p: CGPoint, _ area: CGRect) -> HorizontalAlignment {
        if p.x > area.maxX - 120 { return .trailing }
        if p.x < area.minX + 120 { return .leading }
        return .center
    }
}

/// One sound: a small circle with its icon, ringed in the urgency colour, and its name right next to it.
struct SoundBubble: View {
    let alert: MacAlert
    /// In the lower half the name goes above the circle, in the upper half below it.
    let labelAbove: Bool
    /// Near the left or right edge the name lines up with the circle's edge so it stays on screen.
    let labelSide: HorizontalAlignment

    var body: some View {
        // The circle is the anchor at the sound's spot; the name hangs above or below without moving it.
        circle
            .overlay(alignment: labelAbove ? .top : .bottom) {
                label
                    .fixedSize()
                    .frame(width: 0, height: 0, alignment: labelAbove ? .bottom : .top)
                    .offset(x: labelOffsetX, y: labelAbove ? -8 : 8)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([alert.title, alert.place.summary, alert.category.action].compactMap { $0 }.joined(separator: ", "))
    }

    private var isEmergency: Bool { alert.urgency == .emergency }
    /// Minor sounds (info): small, grey and a little see-through, so they don't pull the eye.
    private var isMinor: Bool { alert.urgency == .info }
    private var size: CGFloat { ScreenSpot.diameter(for: alert.urgency) }

    private var labelOffsetX: CGFloat {
        // Keep the label inside the screen when the circle sits at a side edge.
        let shift: CGFloat = isEmergency ? 110 : (isMinor ? 40 : 60)
        switch labelSide {
        case .trailing: return -shift
        case .leading: return shift
        default: return 0
        }
    }

    private var circle: some View {
        ZStack {
            Circle().fill(.black.opacity(isEmergency ? 0.7 : (isMinor ? 0.4 : 0.55)))
            Circle().fill(alert.urgency.color.opacity(isEmergency ? 0.6 : (isMinor ? 0.15 : 0.35)))
            Circle().strokeBorder(isEmergency ? .white : alert.urgency.color.opacity(isMinor ? 0.7 : 1),
                                  lineWidth: isEmergency ? 4 : (isMinor ? 1.5 : 3))
            Image(systemName: alert.category.symbol)
                .font(.system(size: isEmergency ? 40 : (isMinor ? 16 : 24), weight: .semibold))
                .foregroundStyle(.white.opacity(isMinor ? 0.75 : 1))
            if alert.count > 1 {
                Text("×\(alert.count)")
                    .font(.system(size: isMinor ? 9 : 11, weight: .bold))
                    .padding(.horizontal, isMinor ? 4 : 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(alert.urgency.color))
                    .foregroundStyle(.white)
                    .offset(x: size * 0.34, y: -size * 0.375)
            }
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(isMinor ? 0.15 : 0.35), radius: isMinor ? 3 : 6, y: isMinor ? 1 : 2)
        .opacity(isMinor ? 0.8 : 1)
    }

    private var label: some View {
        VStack(spacing: 0) {
            Text(alert.title)
                .font(.system(size: isEmergency ? 17 : (isMinor ? 11 : 13), weight: isMinor ? .medium : .bold))
            if isEmergency, let action = alert.category.action {
                Text(action)
                    .font(.system(size: 13, weight: .semibold))
            }
            // A minor sound shows its name only.
            if !isMinor, let detail = detail {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .foregroundStyle(.white.opacity(isMinor ? 0.75 : 1))
        .lineLimit(1)
        .padding(.horizontal, isEmergency ? 14 : (isMinor ? 7 : 9))
        .padding(.vertical, isEmergency ? 7 : (isMinor ? 2 : 4))
        .background(RoundedRectangle(cornerRadius: isEmergency ? 12 : 20).fill(isEmergency ? alert.urgency.color.opacity(0.92) : .black.opacity(isMinor ? 0.4 : 0.6)))
        .overlay(RoundedRectangle(cornerRadius: isEmergency ? 12 : 20).strokeBorder(isEmergency ? .white.opacity(0.8) : alert.urgency.color.opacity(isMinor ? 0.35 : 0.6), lineWidth: 1))
        .opacity(isMinor ? 0.85 : 1)
    }

    /// The direction is already shown by where the circle is, so the second line only adds distance, or says the
    /// direction is unknown.
    private var detail: String? {
        if alert.place.bearing == nil { return alert.place.distance.map { "Around you · \($0)" } ?? "Around you" }
        return alert.place.distance
    }
}

/// A red glow around the whole screen while a fire or CO alarm sounds, so it is noticed even when the user looks
/// at the middle of the screen. It breathes slowly (one cycle every 2 s, far below the 3-per-second flash limit);
/// with Reduce Motion it stays still.
struct EdgeGlow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bright = false

    var body: some View {
        let red = Urgency.emergency.color
        ZStack {
            Rectangle().strokeBorder(red, lineWidth: 18).blur(radius: 14)
            Rectangle().strokeBorder(red.opacity(0.9), lineWidth: 5)
        }
        .opacity(reduceMotion ? 0.75 : (bright ? 0.95 : 0.4))
        .allowsHitTesting(false)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1).repeatForever(autoreverses: true)) { bright = true }
        }
        .accessibilityHidden(true)
    }
}

/// A quiet dot showing HeadsUp is on: green while listening, grey when paused, red when the microphone is blocked.
struct ListeningDot: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let color: Color = model.paused ? .gray : (model.audioStatus.running ? Color(red: 0.3, green: 0.8, blue: 0.45) : .red)
        Circle()
            .fill(color.opacity(0.75))
            .frame(width: 8, height: 8)
            .overlay(Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1))
            .accessibilityLabel(model.paused ? "HeadsUp paused" : "HeadsUp listening")
    }
}

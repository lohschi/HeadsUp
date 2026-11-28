import AppKit
import Combine
import SwiftUI

/// A transparent, click-through panel that floats above every app, on every Space and over full-screen apps.
/// It never takes focus, so it can't interrupt typing; it only shows the sound cards.
final class OverlayController {
    private let panel: NSPanel
    private let model: AppModel
    private var cancellables: Set<AnyCancellable> = []
    static let size = NSSize(width: 340, height: 330)
    static let margin: CGFloat = 14

    init(model: AppModel) {
        self.model = model
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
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

        let hosting = NSHostingView(rootView: OverlayView().environmentObject(model))
        hosting.frame = NSRect(origin: .zero, size: Self.size)
        panel.contentView = hosting

        position()
        panel.orderFrontRegardless()

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.position() }
            .store(in: &cancellables)
        model.$corner
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.position() } }
            .store(in: &cancellables)
        // Spaces and full-screen changes can drop the panel behind; bring it back.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .sink { [weak self] _ in self?.panel.orderFrontRegardless() }
            .store(in: &cancellables)
    }

    /// Renders the overlay into a PNG, for screenshots without Screen Recording permission (`--snapshot <path>`).
    func snapshot(to url: URL) {
        guard let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    /// Top right (by default) of the screen with the menu bar, inside the visible area.
    private func position() {
        guard let screen = NSScreen.screens.first else { return }
        let area = screen.visibleFrame, s = Self.size, m = Self.margin
        let x: CGFloat, y: CGFloat
        switch model.corner {
        case .topRight: x = area.maxX - s.width - m; y = area.maxY - s.height - m
        case .topLeft: x = area.minX + m; y = area.maxY - s.height - m
        case .bottomRight: x = area.maxX - s.width - m; y = area.minY + m
        case .bottomLeft: x = area.minX + m; y = area.minY + m
        }
        panel.setFrame(NSRect(x: x, y: y, width: s.width, height: s.height), display: true)
        panel.orderFrontRegardless()
    }
}

/// The cards, stacked in the chosen corner. Nothing blinks or pulses; cards fade in and out (no movement with
/// Reduce Motion) and disappear on their own.
struct OverlayView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var top: Bool { model.corner == .topRight || model.corner == .topLeft }
    private var right: Bool { model.corner == .topRight || model.corner == .bottomRight }
    private var alignment: Alignment {
        switch model.corner {
        case .topRight: return .topTrailing
        case .topLeft: return .topLeading
        case .bottomRight: return .bottomTrailing
        case .bottomLeft: return .bottomLeading
        }
    }

    var body: some View {
        VStack(alignment: right ? .trailing : .leading, spacing: 8) {
            if !top { Spacer(minLength: 0) }
            let cards = top ? model.alerts : model.alerts.reversed()
            ForEach(cards) { alert in
                AlertCard(alert: alert)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: right ? .trailing : .leading)))
            }
            if model.alerts.isEmpty && model.showListeningDot {
                ListeningDot()
            }
            if top { Spacer(minLength: 0) }
        }
        .padding(6)
        .frame(width: OverlayController.size.width, height: OverlayController.size.height, alignment: alignment)
        .animation(reduceMotion ? .linear(duration: 0.15) : .easeOut(duration: 0.25), value: model.alerts.map(\.id))
        .environment(\.colorScheme, .dark)
    }
}

/// One sound: a dial with the icon and an arrow towards the sound, the name, and where it is.
struct AlertCard: View {
    let alert: MacAlert

    var body: some View {
        HStack(spacing: 12) {
            DirectionDial(place: alert.place, symbol: alert.category.symbol, color: alert.urgency.color)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(alert.title)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    if alert.count > 1 {
                        Text("×\(alert.count)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                Text(alert.place.summary)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if alert.urgency == .urgent {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(alert.urgency.color)
                    .accessibilityLabel("Urgent")
            }
        }
        .padding(.leading, 19)
        .padding(.trailing, 12)
        .padding(.vertical, 9)
        .frame(width: 300)
        .background(VisualEffectBackground())
        .overlay(alignment: .leading) {
            Capsule().fill(alert.urgency.color).frame(width: 4).padding(.vertical, 9).padding(.leading, 5)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(alert.urgency.color.opacity(0.45), lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(alert.title), \(alert.place.summary)")
    }
}

/// A small compass: you are in the middle, ahead is up. The arrow on the ring points to the sound.
/// With a stereo microphone (left/right only) the mirrored direction behind is drawn faintly too.
struct DirectionDial: View {
    let place: SoundPlace
    let symbol: String
    let color: Color

    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.22))
            Circle().strokeBorder(color.opacity(0.7), lineWidth: 1.5)
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
            if let b = place.bearing {
                pointer(at: b, opacity: 1)
                if place.frontBackAmbiguous { pointer(at: 180 - b, opacity: 0.35) }
            }
        }
        .frame(width: 46, height: 46)
        .accessibilityHidden(true)
    }

    private func pointer(at bearing: Double, opacity: Double) -> some View {
        VStack(spacing: 0) {
            Triangle().fill(color).frame(width: 12, height: 9)
            Spacer()
        }
        .frame(width: 46, height: 58)
        .rotationEffect(.degrees(bearing))
        .opacity(opacity)
    }
}

private struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// A quiet dot showing HeadsUp is on: green while listening, grey when paused, red when the microphone is blocked.
struct ListeningDot: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let color: Color = model.paused ? .gray : (model.audioStatus.running ? Color(red: 0.3, green: 0.8, blue: 0.45) : .red)
        Circle()
            .fill(color.opacity(0.75))
            .frame(width: 9, height: 9)
            .overlay(Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1))
            .padding(4)
            .accessibilityLabel(model.paused ? "HeadsUp paused" : "HeadsUp listening")
    }
}

/// The frosted HUD background used by system overlays.
struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

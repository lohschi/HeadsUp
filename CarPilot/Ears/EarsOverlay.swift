import SwiftUI

/// Small top-down diagram of the car for demos: each phone's place, how loud it hears, and the direction they agree on.
struct EarsOverlay: View {
    @ObservedObject var ears: EarsCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Canvas { ctx, size in draw(&ctx, size) }
                .frame(width: 150, height: 170)
            Text(caption)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(Palette.muted))
        }
        .padding(10)
        .background(Color(Palette.bubble).opacity(0.92), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption)
    }

    private var caption: String {
        if let arrow = ears.arrow, arrow.origin == .pod {
            let p = ears.podLevels
            let levels = p.map { "L \(Int($0.left.rounded())) R \(Int($0.right.rounded())) B \(Int($0.rear.rounded())) dB" } ?? ""
            guard let bearing = arrow.bearing else { return "Pod · no clear direction\n\(levels)" }
            return "Pod · \(Direction.sector(bearing)) \(Int(bearing.rounded()))°\(arrow.isSolid ? "" : " (weak)")\n\(levels)"
        }
        let active = ears.statuses.filter(\.isActive).count
        guard let arrow = ears.arrow else { return "\(active) phone\(active == 1 ? "" : "s") listening" }
        guard let bearing = arrow.bearing else { return "\(arrow.devices) phones · no clear direction" }
        return "\(arrow.devices) phones · \(Direction.sector(bearing))\(arrow.isSolid ? "" : " (weak)")"
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        // Car coordinates: x from -1.5 to 1.5 m, y from -2.8 to 1.8 m.
        let sx = size.width / 3.0, sy = size.height / 4.6
        func pt(_ p: SIMD2<Double>) -> CGPoint { CGPoint(x: (p.x + 1.5) * sx, y: (1.8 - p.y) * sy) }

        let body = CGRect(x: pt([-1, 1.6]).x, y: pt([-1, 1.6]).y, width: 2 * sx, height: 4.2 * sy)
        ctx.stroke(Path(roundedRect: body, cornerRadius: 18), with: .color(Color(Palette.line)), lineWidth: 2)
        // Windscreen, so front and back are obvious.
        ctx.stroke(Path { p in p.move(to: pt([-0.7, 1.15])); p.addLine(to: pt([0.7, 1.15])) },
                   with: .color(Color(Palette.muted)), lineWidth: 2)

        let centre = pt([0, -0.4])
        if let bearing = ears.arrow?.bearing, let arrow = ears.arrow {
            let r = 26 + 34 * arrow.strength, a = bearing * .pi / 180
            let tip = CGPoint(x: centre.x + r * sin(a), y: centre.y - r * cos(a))
            let color = Color(arrow.isSolid ? Palette.crit : Palette.warn)
            ctx.stroke(Path { p in p.move(to: centre); p.addLine(to: tip) }, with: .color(color), style: StrokeStyle(lineWidth: 4, lineCap: .round))
            ctx.fill(Path(ellipseIn: CGRect(x: tip.x - 6, y: tip.y - 6, width: 12, height: 12)), with: .color(color))
        }

        // The sensor pod, drawn three times its real size around the arrow's start so its sensors are visible.
        if let p = ears.podLevels {
            let values: [PodSensor: Double] = [.left: p.left, .right: p.right, .rear: p.rear]
            for s in PodSensor.allCases {
                let c = CGPoint(x: centre.x + s.offset.x * 3 * sx, y: centre.y - s.offset.y * 3 * sy)
                let level = min(1, max(0, values[s] ?? 0) / 30)
                let ring = 5 + 12 * level
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - ring, y: c.y - ring, width: 2 * ring, height: 2 * ring)),
                         with: .color(Color(Palette.accent).opacity(0.3)))
                ctx.fill(Path(roundedRect: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8), cornerRadius: 2),
                         with: .color(Color(Palette.fg)))
            }
        }

        for s in ears.statuses {
            let c = pt(s.position.point)
            let level = min(1, s.prominence / 30)
            let ring = 9 + 14 * level
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - ring, y: c.y - ring, width: 2 * ring, height: 2 * ring)),
                     with: .color(Color(Palette.accent).opacity(s.isActive ? 0.25 : 0)))
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)),
                     with: .color(s.isActive ? Color(Palette.ok) : Color(Palette.muted)))
            if s.isThisPhone {
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18)), with: .color(Color(Palette.fg)), lineWidth: 1.5)
            }
        }
    }
}

/// Menu entries for the phones-as-ears feature, placed in the main menu.
///
/// Not observed on purpose: the coordinator publishes the sensor pod's levels 10 times a second, and a SwiftUI menu
/// whose content keeps changing doesn't open. The menu content is rebuilt every time it opens anyway.
struct EarsMenuItems: View {
    private let ears = SoundEngine.shared.ears

    var body: some View {
        Section("Ears") {
            Button { ears.showSetup = true } label: { Label("Set up phones and sensor pod…", systemImage: "iphone.radiowaves.left.and.right") }
            if ears.role == .hub {
                Toggle("Show ears on the map", isOn: Binding(get: { ears.showOverlay }, set: { ears.showOverlay = $0 }))
            }
        }
    }
}

/// Adds the ears setup sheet, the ear's full-screen status and the demo overlay to the main screen.
///
/// Subscribes only to the three values it needs instead of observing the whole coordinator, which publishes the
/// sensor pod's levels 10 times a second: re-evaluating this modifier that often keeps the main menu from opening.
struct EarsOverlays: ViewModifier {
    private let ears = SoundEngine.shared.ears
    @State private var role = SoundEngine.shared.ears.role
    @State private var showOverlay = SoundEngine.shared.ears.showOverlay
    @State private var showSetup = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topLeading) {
                if role == .hub && showOverlay {
                    EarsOverlay(ears: ears).padding(.top, 72).padding(.leading, 28)
                }
            }
            .overlay {
                if role == .ear { EarStatusView(ears: ears) }
            }
            .sheet(isPresented: Binding(get: { showSetup }, set: { ears.showSetup = $0 })) {
                EarsSetupView(ears: ears).environmentObject(SoundEngine.shared)
            }
            .onReceive(ears.$role.removeDuplicates()) { role = $0 }
            .onReceive(ears.$showOverlay.removeDuplicates()) { showOverlay = $0 }
            .onReceive(ears.$showSetup.removeDuplicates()) { showSetup = $0 }
    }
}

extension View {
    func earsOverlays() -> some View { modifier(EarsOverlays()) }
}

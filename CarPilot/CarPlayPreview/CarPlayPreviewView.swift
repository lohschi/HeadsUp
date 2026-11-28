import SwiftUI
import UIKit

/// `-carplayPreview`: the CarPlay screen on a plain iPhone simulator, because the CarPlay simulator doesn't work on
/// the current runtimes (see README, "CarPlay in the simulator").
///
/// The map inside is the real CarPlay drawing: `CarMapViewController` from CarPlaySceneDelegate, with the same camera,
/// look-ahead and one-word labels. Only the frame around it is drawn here: an 800 × 480 pt screen (5:3, a common
/// CarPlay size) with a dark side strip (clock, app icons) and the map template's bar: hidden, a tap on the map brings
/// it down for a few seconds with the same button as CarPlay (Recent). It is labelled as a preview, and
/// uses our own icons only.
enum CarPlayPreview {
    static let isEnabled = ProcessInfo.processInfo.arguments.contains("-carplayPreview")
    /// Logical CarPlay screen size; the preview keeps this shape and scales to the simulator.
    static let screen = CGSize(width: 800, height: 480)
    static let stripWidth: CGFloat = 76
}

struct CarPlayPreviewView: View {
    @EnvironmentObject private var engine: SoundEngine
    @AppStorage(DevTools.key) private var devTools = false
    private var showDevControls: Bool { devTools || DevTools.isOn }
    @ObservedObject private var recent = RecentSounds.shared
    @State private var barShown = false
    @State private var barHide: DispatchWorkItem?
    @State private var showRecent = false

    var body: some View {
        GeometryReader { geo in
            let caption: CGFloat = 22
            let k = min(geo.size.width / CarPlayPreview.screen.width, (geo.size.height - caption) / CarPlayPreview.screen.height)
            let size = CGSize(width: CarPlayPreview.screen.width * k, height: CarPlayPreview.screen.height * k)
            VStack(spacing: 6) {
                screen(scale: k)
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 14 * k, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14 * k, style: .continuous).stroke(Color.white.opacity(0.18), lineWidth: 1))
                Text(showDevControls ? "CarPlay preview · simulated \(Int(CarPlayPreview.screen.width)) × \(Int(CarPlayPreview.screen.height)) screen, same map code as CarPlay" : "CarPlay")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background(Color(UIColor(hex: 0x15181C)).ignoresSafeArea())
        .preferredColorScheme(.dark)  // cars mostly show CarPlay dark; the map follows
        .statusBarHidden()
        .onAppear {
            turnToLandscape()
            RecentSounds.shared.start()
        }
    }

    /// Like CPMapTemplate with automaticallyHidesNavigationBar: down on a tap, up again after 5 s idle.
    private func showBar() {
        withAnimation(.easeOut(duration: 0.2)) { barShown = true }
        barHide?.cancel()
        let hide = DispatchWorkItem { withAnimation(.easeIn(duration: 0.3)) { barShown = false } }
        barHide = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: hide)
    }

    private func screen(scale k: CGFloat) -> some View {
        HStack(spacing: 0) {
            SideStrip(scale: k)
                .frame(width: CarPlayPreview.stripWidth * k)
            ZStack(alignment: .top) {
                CarMapRepresentable(engine: engine, topInset: 0)  // the bar hides while the map is idle
                    .simultaneousGesture(TapGesture().onEnded { showBar() })
                if engine.mode == .mirror && engine.mirrorState == .waiting && showDevControls {
                    MirrorWaitingNote().scaleEffect(min(1, k * 1.1)).frame(maxHeight: .infinity)
                }
                if barShown {
                    HStack {
                        Spacer()
                        BarButton(title: "Recent", scale: k) { showRecent = true }
                    }
                    .padding(.horizontal, 10 * k)
                    .padding(.vertical, 8 * k)
                    .background(Color.black.opacity(0.55))
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                if showRecent {
                    RecentList(entries: recent.entries, scale: k) { showRecent = false }
                }
            }
        }
        .background(Color.black)
    }

    /// The preview is meant for a simulator lying on its side. Ask for landscape once.
    private func turnToLandscape() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { _ in }
    }
}

/// The map from the CarPlay window, unchanged.
private struct CarMapRepresentable: UIViewControllerRepresentable {
    let engine: SoundEngine
    /// Room at the top, as CarPlay leaves for a navigation bar (none now: the template has no buttons).
    var topInset: CGFloat

    func makeUIViewController(context: Context) -> CarMapViewController {
        let vc = CarMapViewController(engine: engine)
        vc.additionalSafeAreaInsets = UIEdgeInsets(top: topInset, left: 0, bottom: 0, right: 0)
        return vc
    }

    func updateUIViewController(_ vc: CarMapViewController, context: Context) {
        if vc.additionalSafeAreaInsets.top != topInset { vc.additionalSafeAreaInsets.top = topInset }
    }
}

/// CarPlay's dashboard strip: the time, a few app icons (ours highlighted), and a home button. Generic symbols only.
private struct SideStrip: View {
    let scale: CGFloat

    var body: some View {
        VStack(spacing: 10 * scale) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(context.date.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 15 * scale, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .padding(.top, 10 * scale)
            Image(systemName: "wifi").font(.system(size: 11 * scale, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            Spacer(minLength: 4 * scale)
            icon("ear.and.waveform", tint: Color(Palette.accent), active: true)
            icon("music.note", tint: .pink)
            icon("phone.fill", tint: .green)
            icon("message.fill", tint: .green)
            Spacer(minLength: 4 * scale)
            Image(systemName: "square.grid.2x2.fill")
                .font(.system(size: 20 * scale))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.bottom, 12 * scale)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(UIColor(hex: 0x0B0D10)))
        .accessibilityHidden(true)
    }

    private func icon(_ name: String, tint: Color, active: Bool = false) -> some View {
        RoundedRectangle(cornerRadius: 11 * scale, style: .continuous)
            .fill(active ? tint : Color(UIColor(hex: 0x23272D)))
            .frame(width: 46 * scale, height: 46 * scale)
            .overlay(Image(systemName: name).font(.system(size: 21 * scale, weight: .semibold)).foregroundStyle(active ? .black : tint))
            .overlay(RoundedRectangle(cornerRadius: 11 * scale, style: .continuous).stroke(.white.opacity(active ? 0.9 : 0), lineWidth: 2 * scale))
    }
}

/// A map template bar button: a dark rounded pill with one word.
private struct BarButton: View {
    let title: String
    let scale: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15 * scale, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14 * scale)
                .frame(minHeight: 32 * scale)
                .background(Color(UIColor(hex: 0x1E2227)).opacity(0.92), in: RoundedRectangle(cornerRadius: 9 * scale, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// CarPlay's list template with the sounds heard on this drive, newest first.
private struct RecentList: View {
    let entries: [RecentSounds.Entry]
    let scale: CGFloat
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button("‹ Back", action: close).font(.system(size: 15 * scale, weight: .semibold)).buttonStyle(.plain)
                Spacer()
                Text("Recent sounds").font(.system(size: 16 * scale, weight: .bold))
                Spacer()
                Color.clear.frame(width: 50 * scale, height: 1)
            }
            .foregroundStyle(.white)
            .padding(12 * scale)
            if entries.isEmpty {
                VStack(spacing: 6 * scale) {
                    Text("No sounds yet").font(.system(size: 17 * scale, weight: .semibold))
                    Text("Sounds and words HeadsUp notices on this drive show up here.").font(.system(size: 13 * scale))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        VStack(spacing: 0) {
                            ForEach(entries) { entry in
                                HStack(spacing: 12 * scale) {
                                    Image(systemName: entry.symbol).foregroundStyle(Color(entry.color))
                                        .frame(width: 26 * scale)
                                    VStack(alignment: .leading, spacing: 2 * scale) {
                                        Text(entry.title).foregroundStyle(.white).lineLimit(2)
                                        Text("\(entry.place) · \(RecentSounds.ago(entry.time, now: context.date))")
                                            .font(.system(size: 12 * scale)).foregroundStyle(.white.opacity(0.55))
                                    }
                                    Spacer()
                                }
                                .font(.system(size: 15 * scale, weight: .medium))
                                .padding(.horizontal, 14 * scale)
                                .frame(minHeight: 44 * scale)
                                Divider().overlay(Color.white.opacity(0.08))
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(UIColor(hex: 0x111417)))
    }
}

import SwiftUI

/// The iPhone screen: the sound map and one large, glanceable alert. Side by side in landscape, stacked in portrait.
struct ContentView: View {
    @EnvironmentObject private var engine: SoundEngine
    @AppStorage(DisplaySettings.onboardingDoneKey) private var onboardingDone = false
    @AppStorage(DisplaySettings.highContrastKey) private var highContrast = false
    @ScaledMetric(relativeTo: .body) private var typeScale: CGFloat = 1

    var body: some View {
        if CarPlayPreview.isEnabled {
            CarPlayPreviewView()  // -carplayPreview: the CarPlay screen on a plain simulator (Tools/demo/mac2.sh)
                .launchSplash(compact: true)
        } else {
            phone
                .launchSplash()
        }
    }

    private var phone: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            let layout = wide ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(spacing: 14))
            layout {
                MapCard()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // With very large text the alert needs the room more than the map does.
                    .frame(height: wide ? nil : geo.size.height * (typeScale > 1.5 ? 0.36 : 0.52))
                AlertPanel(alert: engine.alert, compact: !wide,
                           emptyTitle: engine.mode == .mirror && engine.mirrorState == .waiting ? "Waiting…" : "All clear")
                    .id(highContrast)  // re-resolve the palette when high contrast is switched
                    .frame(width: wide ? max(300, geo.size.width * 0.38) : nil)
                    .frame(maxHeight: .infinity)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .background(Color(Palette.bg).ignoresSafeArea())
        .earsOverlays()  // phones as ears (Engine/EarsCoordinator, Ears/)
        .fullScreenCover(isPresented: Binding(get: { !onboardingDone }, set: { onboardingDone = !$0 })) {
            OnboardingView { onboardingDone = true }
        }
    }
}

private struct MapCard: View {
    @EnvironmentObject private var engine: SoundEngine
    @ScaledMetric(relativeTo: .body) private var typeScale: CGFloat = 1
    @AppStorage(DevTools.key) private var devTools = false

    var body: some View {
        ZStack(alignment: .top) {
            SoundMapRepresentable(engine: engine, topInset: 46 * min(typeScale, 1.6))
            if engine.mode == .mirror && engine.mirrorState == .waiting && (devTools || DevTools.isOn) {
                MirrorWaitingNote().frame(maxHeight: .infinity)
            }
            HStack(alignment: .top) {
                HStack(spacing: 8) {
                    (Text("Heads") + Text("Up").foregroundColor(Color(Palette.accent)))
                        .font(.system(size: 17 * min(typeScale, 1.6), weight: .bold)).fontWidth(.condensed)
                        .textCase(.uppercase)
                        .kerning(1)
                        // Hidden: a long press switches the developer tools on or off (DevTools.swift).
                        .onLongPressGesture(minimumDuration: 1.5) {
                            DevTools.toggle()
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        }
                    if devTools || DevTools.isOn {
                        Image(systemName: "wrench.and.screwdriver.fill")
                            .font(.system(size: 10 * min(typeScale, 1.6)))
                            .foregroundStyle(Color(Palette.warn))
                            .accessibilityLabel("Developer tools on")
                    }
                    StatusPill()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(Palette.bubble).opacity(0.88), in: RoundedRectangle(cornerRadius: 12))
                Spacer()
                ControlsMenu()
            }
            .padding(12)
        }
        .background(Color(Palette.panel))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// What the app is listening to right now.
private struct StatusPill: View {
    @EnvironmentObject private var engine: SoundEngine
    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .caption) private var typeScale: CGFloat = 1
    /// Ears (the sensor box) connected to this display. Watched on its own: the ears object changes 10× a second.
    @State private var earsConnected = 0
    @AppStorage(DevTools.key) private var devTools = false

    var body: some View {
        let (text, color) = status
        Button {
            if engine.listenerState == .denied, let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(text)
            }
            .font(.system(size: 11 * min(typeScale, 1.8), weight: .semibold))
            .textCase(.uppercase)
            .kerning(0.8)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(Color(Palette.muted))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(text)
        .onReceive(engine.ears.$connectedCount.removeDuplicates()) { earsConnected = $0 }
    }

    private var status: (String, Color) {
        // For someone using the app there is only "listening": demo sources run in the background unannounced.
        if !(devTools || DevTools.isOn) {
            switch engine.mode {
            case .demo, .replay: return ("Listening", Color(Palette.ok))
            case .mirror: return engine.mirrorState == .waiting ? ("Connecting…", Color(Palette.warn)) : ("Listening", Color(Palette.ok))
            case .live:
                if case .remote = engine.listenerState, engine.ears.useFakePod { return ("Listening · sensor box", Color(Palette.ok)) }
            }
        }
        if engine.mode == .demo { return ("Demo drive", Color(Palette.warn)) }
        if engine.mode == .mirror {
            switch engine.mirrorState {
            case .waiting: return ("Waiting for iPhone…", Color(Palette.warn))
            case .showing(let source, _): return ("Mirror · \(source)", Color(Palette.accent))
            }
        }
        if engine.mode == .replay {
            let t = Int(engine.replayClock)
            return ("Recorded drive \(t / 60):\(String(format: "%02d", t % 60))\(engine.replayFastForward ? " ››" : "")", Color(Palette.accent))
        }
        switch engine.listenerState {
        case .listening(let stereo): return (stereo ? "Listening · stereo" : "Listening", Color(Palette.ok))
        case .needsPermission: return ("Waiting for mic", Color(Palette.warn))
        case .denied: return ("Mic off · Settings", Color(Palette.crit))
        case .failed: return ("Mic error", Color(Palette.crit))
        case .off: return ("Not listening", Color(Palette.muted))
        case .remote:
            if engine.ears.useFakePod { return ("Fake sensor box", Color(Palette.warn)) }
            return earsConnected > 0 ? ("Listening · sensor box", Color(Palette.ok)) : ("Waiting for sensor box", Color(Palette.warn))
        }
    }
}

private struct ControlsMenu: View {
    @EnvironmentObject private var engine: SoundEngine
    @AppStorage(DisplaySettings.largerBubblesKey) private var largerBubbles = false
    @AppStorage(DisplaySettings.highContrastKey) private var highContrast = false
    @AppStorage(DisplaySettings.onboardingDoneKey) private var onboardingDone = false
    @ScaledMetric(relativeTo: .caption) private var typeScale: CGFloat = 1

    var body: some View {
        Menu {
            // Only what a person using HeadsUp needs. Everything technical (sources, test sounds, phones as ears,
            // the sensor pod, calibration) lives in the Sensor box screen; the developer parts only with DevTools on.
            EarsMenuItems()
            Section("Display") {
                Toggle("Larger bubbles", isOn: $largerBubbles)
                Toggle("High contrast", isOn: $highContrast)
                Button { onboardingDone = false } label: { Label("Show intro again", systemImage: "questionmark.circle") }
            }
        } label: {
            Text("Menu")
                .font(.system(size: 12 * min(typeScale, 1.8), weight: .semibold))
                .textCase(.uppercase)
                .kerning(0.7)
                .foregroundStyle(Color(Palette.muted))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(Color(Palette.bubble).opacity(0.88), in: Capsule())
                .overlay(Capsule().stroke(Color(Palette.line)))
                .frame(minWidth: 44, minHeight: 44)  // comfortable tap target
                .contentShape(Rectangle())
        }
    }
}

/// Mirror mode with nothing arriving: says so in the middle of the map.
struct MirrorWaitingNote: View {
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "iphone.radiowaves.left.and.right").font(.title2)
            Text("Waiting for iPhone…").font(.headline)
            Text("Open HeadsUp on the iPhone at the setup, with Share with Macs nearby on.")
                .font(.caption).multilineTextAlignment(.center).foregroundStyle(Color(Palette.muted))
        }
        .foregroundStyle(Color(Palette.fg))
        .padding(14)
        .frame(maxWidth: 300)
        .background(Color(Palette.bubble).opacity(0.92), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

struct SoundMapRepresentable: UIViewRepresentable {
    let engine: SoundEngine
    /// Room for the top bar, which grows with the text size.
    var topInset: CGFloat = 46
    func makeUIView(context: Context) -> SoundMapView {
        let map = SoundMapView(engine: engine)
        map.contentInsets = UIEdgeInsets(top: topInset, left: 0, bottom: 0, right: 0)
        return map
    }
    func updateUIView(_ uiView: SoundMapView, context: Context) {
        if uiView.contentInsets.top != topInset { uiView.contentInsets.top = topInset }
    }
}

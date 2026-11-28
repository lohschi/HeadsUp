import SwiftUI

/// The iPhone screen: the sound map and one large, glanceable alert. Side by side in landscape, stacked in portrait.
struct ContentView: View {
    @EnvironmentObject private var engine: SoundEngine

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            let layout = wide ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(spacing: 14))
            layout {
                MapCard()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .frame(height: wide ? nil : geo.size.height * 0.52)
                AlertPanel(alert: engine.alert, compact: !wide)
                    .frame(width: wide ? max(300, geo.size.width * 0.38) : nil)
                    .frame(maxHeight: .infinity)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .background(Color(Palette.bg).ignoresSafeArea())
        .earsOverlays()  // phones as ears (Engine/EarsCoordinator, Ears/)
    }
}

private struct MapCard: View {
    @EnvironmentObject private var engine: SoundEngine

    var body: some View {
        ZStack(alignment: .top) {
            SoundMapRepresentable(engine: engine)
            HStack(alignment: .top) {
                HStack(spacing: 8) {
                    (Text("Car") + Text("Pilot").foregroundColor(Color(Palette.accent)))
                        .font(.system(size: 17, weight: .bold)).fontWidth(.condensed)
                        .textCase(.uppercase)
                        .kerning(1)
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

    var body: some View {
        let (text, color) = status
        Button {
            if engine.listenerState == .denied, let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(text)
            }
            .font(.system(size: 11, weight: .semibold))
            .textCase(.uppercase)
            .kerning(0.8)
            .foregroundStyle(Color(Palette.muted))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(text)
    }

    private var status: (String, Color) {
        if engine.mode == .demo { return ("Demo drive", Color(Palette.warn)) }
        switch engine.listenerState {
        case .listening(let stereo): return (stereo ? "Listening · stereo" : "Listening", Color(Palette.ok))
        case .needsPermission: return ("Waiting for mic", Color(Palette.warn))
        case .denied: return ("Mic off · Settings", Color(Palette.crit))
        case .failed: return ("Mic error", Color(Palette.crit))
        case .off: return ("Not listening", Color(Palette.muted))
        }
    }
}

private struct ControlsMenu: View {
    @EnvironmentObject private var engine: SoundEngine

    var body: some View {
        Menu {
            Picker("Source", selection: $engine.mode) {
                ForEach(SoundEngine.Mode.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Guess direction with iPhone mics", isOn: $engine.estimateDirection)
            EarsMenuItems()  // phones as ears
            Section("Test a sound") {
                ForEach(SoundKind.allCases) { kind in
                    Button { engine.trigger(kind) } label: { Label(kind.label, systemImage: kind.symbol) }
                }
                Button { engine.replayScene() } label: { Label("Replay demo scene", systemImage: "play.circle") }
            }
        } label: {
            Text("Menu")
                .font(.system(size: 12, weight: .semibold))
                .textCase(.uppercase)
                .kerning(0.7)
                .foregroundStyle(Color(Palette.muted))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(Color(Palette.bubble).opacity(0.88), in: Capsule())
                .overlay(Capsule().stroke(Color(Palette.line)))
        }
    }
}

struct SoundMapRepresentable: UIViewRepresentable {
    let engine: SoundEngine
    func makeUIView(context: Context) -> SoundMapView {
        let map = SoundMapView(engine: engine)
        map.contentInsets = UIEdgeInsets(top: 46, left: 0, bottom: 0, right: 0)  // room for the top bar
        return map
    }
    func updateUIView(_ uiView: SoundMapView, context: Context) {}
}

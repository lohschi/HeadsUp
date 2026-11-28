import SwiftUI

/// Full screen on a phone that works as an ear: where it sits, whether it reached the display, and what it hears.
struct EarStatusView: View {
    @ObservedObject var ears: EarsCoordinator
    @EnvironmentObject private var engine: SoundEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Text("EAR").font(.system(size: 15, weight: .bold)).fontWidth(.condensed).kerning(2)
                    .foregroundStyle(Color(Palette.accent))
                Spacer()
                Button("Setup") { ears.showSetup = true }
                    .buttonStyle(.bordered)
            }

            Text(ears.position.title)
                .font(.system(size: 52, weight: .bold)).fontWidth(.condensed)
                .textCase(.uppercase)
                .minimumScaleFactor(0.6)
                .foregroundStyle(Color(Palette.fg))

            statusRow(connection.text, ok: connection.ok)
            statusRow(microphone.text, ok: microphone.ok)
            if ears.directionSource != .phones {
                statusRow(pod.text, ok: pod.ok)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Hearing").font(.headline).foregroundStyle(Color(Palette.muted))
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color(Palette.panel2))
                        Capsule().fill(Color(Palette.accent))
                            .frame(width: geo.size.width * min(1, ears.local.prominence / 30))
                            .animation(.easeOut(duration: 0.2), value: ears.local.prominence)
                    }
                }
                .frame(height: 16)
                Text(ears.local.heard.isEmpty ? "Nothing important" : ears.local.heard.map(\.label).joined(separator: ", "))
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Color(ears.local.heard.isEmpty ? Palette.muted : Palette.fg))
            }

            Spacer()

            Text("Only loudness, sound names and the sensor pod's levels go to the display, never audio. Keep this phone plugged in, with the screen on and the microphone facing outwards.")
                .font(.footnote)
                .foregroundStyle(Color(Palette.muted))
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(Palette.bg).ignoresSafeArea())
        .accessibilityElement(children: .contain)
    }

    private var connection: (text: String, ok: Bool) {
        if ears.connectedCount == 0 { return ("Looking for the display…", false) }
        if !ears.clockSynced { return ("Connected, syncing clock…", false) }
        return ("Connected to the display", true)
    }

    /// The sensor pod next to this phone. Its levels go to the display with this phone's readings.
    private var pod: (text: String, ok: Bool) {
        guard ears.podStatus.link.isConnected else { return ("Sensor pod: \(ears.podStatus.link.title.lowercased())", false) }
        guard let p = ears.podLevels else { return ("Sensor pod connected", true) }
        return ("Sensor pod · L \(Int(p.left.rounded())) R \(Int(p.right.rounded())) Rear \(Int(p.rear.rounded())) dB", true)
    }

    private var microphone: (text: String, ok: Bool) {
        switch engine.listenerState {
        case .listening: return ("Microphone on", true)
        case .needsPermission: return ("Waiting for microphone permission", false)
        case .denied: return ("Microphone off: allow it in Settings", false)
        case .failed(let message): return ("Microphone error: \(message)", false)
        case .off, .remote: return ("Microphone off", false)
        }
    }

    private func statusRow(_ text: String, ok: Bool) -> some View {
        Label {
            Text(text).font(.system(size: 19, weight: .semibold))
        } icon: {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle.dotted")
                .foregroundStyle(Color(ok ? Palette.ok : Palette.warn))
        }
    }
}

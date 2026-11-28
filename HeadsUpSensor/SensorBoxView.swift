import SwiftUI

/// The sensor box's only screen: no map, no alerts. What the microphone hears, where the pod says it comes from, the
/// pod's three levels, and whether the display is connected.
struct SensorBoxView: View {
    @ObservedObject var box: SensorBox

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("HEADSUP SENSOR")
                    .font(.system(size: 15, weight: .bold)).kerning(2)
                    .foregroundStyle(.teal)

                VStack(alignment: .leading, spacing: 10) {
                    row(microphone.text, ok: microphone.ok)
                    row(podText, ok: box.podState.isConnected)
                    row(displayText, ok: box.displayConnected && box.displaySynced)
                }

                card("Hearing") {
                    if box.heard.isEmpty {
                        Text("Nothing important").font(.system(size: 30, weight: .semibold)).foregroundStyle(.secondary)
                    } else {
                        ForEach(box.heard) { h in
                            HStack(alignment: .firstTextBaseline) {
                                Label(h.kind.label, systemImage: h.kind.symbol).font(.system(size: 30, weight: .bold))
                                Spacer()
                                Text("\(Int((h.confidence * 100).rounded())) %").font(.title3.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text("\(Int(box.loudness.rounded())) dB above background").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }

                card("Direction (sensor pod)") {
                    HStack(spacing: 18) {
                        Image(systemName: box.pod?.bearing == nil ? "circle.dotted" : "arrow.up")
                            .font(.system(size: 44, weight: .bold))
                            .rotationEffect(.degrees(box.pod?.bearing ?? 0))
                            .animation(.easeOut(duration: 0.3), value: box.pod?.bearing)
                            .frame(width: 64, height: 64)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(directionText).font(.system(size: 26, weight: .bold))
                            if let p = box.pod {
                                Text("\(Int((p.strength * 100).rounded())) % clear\(p.strength >= Fusion.podSolidStrength ? " · solid" : "")")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                    bar("Left", box.pod?.left)
                    bar("Right", box.pod?.right)
                    bar("Behind", box.pod?.rear)
                    if box.podFlags.contains(.clipping) {
                        Label("A sensor is overloaded (too close or too loud)", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }

                card("Calibrate the pod") {
                    Text("Play a steady sound right above the middle of the pod, then tap Calibrate (5 seconds).")
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack {
                        Button(box.podFlags.contains(.calibrating) ? "Calibrating…" : "Calibrate") { box.calibratePod() }
                            .buttonStyle(.borderedProminent)
                            .disabled(!box.podState.isConnected || box.podFlags.contains(.calibrating))
                        Button("Reset", role: .destructive) { box.resetPodCalibration() }
                            .buttonStyle(.bordered)
                            .disabled(!box.podState.isConnected)
                        Spacer()
                        if box.podFlags.contains(.calibrationFailed) && !box.podFlags.contains(.calibrating) {
                            Text("Too quiet").foregroundStyle(.red)
                        } else if box.podFlags.contains(.calibrated) {
                            Text("Calibrated").foregroundStyle(.green)
                        }
                    }
                }

                Text("Only sound names and loudness leave this phone, never audio. Keep it plugged in with the screen on, next to the pod.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(22)
        }
        .preferredColorScheme(.dark)
    }

    // MARK: Text

    private var microphone: (text: String, ok: Bool) {
        switch box.microphone {
        case .starting: return ("Starting the microphone…", false)
        case .on: return ("Microphone on", true)
        case .denied: return ("Microphone off: allow it in Settings", false)
        case .failed(let message): return ("Microphone error: \(message)", false)
        }
    }

    private var podText: String {
        switch box.podState {
        case .connected: return "Sensor pod connected"
        default: return "Sensor pod: \(box.podState.title.lowercased())"
        }
    }

    private var displayText: String {
        if !box.displayConnected { return "No display connected (works on its own)" }
        let name = box.displayName.map { " (\($0))" } ?? ""
        return box.displaySynced ? "Sending to the display\(name)" : "Display found\(name), syncing clock…"
    }

    private var directionText: String {
        guard let p = box.pod else { return "No pod" }
        guard let b = p.bearing else { return "Unclear" }
        return "\(Direction.sector(b)) · \(Int(b.rounded()))°"
    }

    // MARK: Pieces

    private func row(_ text: String, ok: Bool) -> some View {
        Label {
            Text(text).font(.system(size: 18, weight: .semibold))
        } icon: {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle.dotted").foregroundStyle(ok ? .green : .orange)
        }
    }

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased()).font(.caption.weight(.semibold)).kerning(1).foregroundStyle(.secondary)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
    }

    /// One sensor's level above its background noise, 0–30 dB.
    private func bar(_ title: String, _ value: Double?) -> some View {
        HStack(spacing: 10) {
            Text(title).frame(width: 60, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(Color.teal)
                        .frame(width: geo.size.width * min(1, max(0, value ?? 0) / 30))
                        .animation(.easeOut(duration: 0.15), value: value)
                }
            }
            .frame(height: 10)
            Text(value.map { "\(Int($0.rounded())) dB" } ?? "–")
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(value.map { "\(Int($0.rounded())) decibels" } ?? "no data")")
    }
}

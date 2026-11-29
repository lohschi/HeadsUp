import SwiftUI

/// The sensor box's only screen: no map, no alerts. What the microphone hears, where the pod says it comes from, the
/// pod's three levels, and whether the display is connected.
struct SensorBoxView: View {
    @ObservedObject var box: SensorBox
    @State private var typedKey = ""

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

                Button { box.toggleFakeAlarm() } label: {
                    Label(box.fakeAlarmLeft > 0 ? "Stop alarm (\(box.fakeAlarmLeft) s)" : "Fake fire alarm",
                          systemImage: box.fakeAlarmLeft > 0 ? "stop.fill" : "bell.and.waves.left.and.right.fill")
                        .font(.system(size: 20, weight: .bold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(box.fakeAlarmLeft > 0 ? .gray : .red)
                .accessibilityHint("Plays a fire alarm on the connected speaker and sends it to the displays for 10 seconds")
                if let problem = box.fakeAlarmProblem, box.fakeAlarmLeft > 0 {
                    Text("Sound didn't play: \(problem). The displays still get the alarm.").font(.caption).foregroundStyle(.orange)
                }

                card("Live captions (on this iPhone)") {
                    Picker("Language", selection: $box.captionLocale) {
                        ForEach(SensorBox.captionLocales, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    .pickerStyle(.segmented)
                    if let status = box.captionsStatus {
                        Text(status).foregroundStyle(.orange)
                    }
                    if !box.captionEngine.isEmpty {
                        Text(box.captionEngine).font(.caption)
                            .foregroundStyle(box.captionEngine.hasPrefix("Listening") ? Color.secondary : Color.orange)
                    }
                    if box.liveCaption.isEmpty && box.captions.isEmpty && box.captionsStatus == nil {
                        Text("Waiting for speech…").font(.system(size: 22, weight: .semibold)).foregroundStyle(.secondary)
                    }
                    if !box.liveCaption.isEmpty {
                        Text(box.liveCaption)
                            .font(.system(size: 28, weight: .bold))
                            .accessibilityLabel("Speaking now: \(box.liveCaption)")
                    }
                    ForEach(Array(box.captions.prefix(4).enumerated()), id: \.element.id) { index, line in
                        HStack(alignment: .firstTextBaseline) {
                            Text(line.text).font(.system(size: index == 0 && box.liveCaption.isEmpty ? 24 : 18, weight: .medium))
                            Spacer(minLength: 8)
                            Text(line.time.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                        }
                        .foregroundStyle(index == 0 && box.liveCaption.isEmpty ? .primary : .secondary)
                    }
                }

                if box.geminiKeySet {
                    Label(box.drivingText, systemImage: box.driving.isDriving ? "car.fill" : "car")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(box.driving.isDriving ? .green : .secondary)
                }

                if box.geminiKeySet {
                    card("Around you (Gemini)") {
                        if let scene = box.scene {
                            Text(scene.summary).font(.system(size: 17, weight: .semibold))
                            if scene.sounds.isEmpty {
                                Text("Quiet").foregroundStyle(.secondary)
                            }
                            ForEach(Array(scene.sounds.enumerated()), id: \.offset) { _, sound in
                                HStack(alignment: .firstTextBaseline) {
                                    Label(sound.label, systemImage: Self.symbol(for: sound.category))
                                        .font(.system(size: 20, weight: sound.loudness == "loud" ? .bold : .semibold))
                                    Spacer()
                                    Text("\(sound.loudness) · \(sound.distance)").font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            if let time = box.sceneTime {
                                Text("Updated \(time.formatted(date: .omitted, time: .standard))").font(.caption).foregroundStyle(.secondary)
                            }
                        } else {
                            Text(box.geminiStatus).foregroundStyle(.secondary)
                        }
                    }
                }

                card(box.geminiKeySet ? "Instant (Apple classifier)" : "Hearing") {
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

                card("Gemini") {
                    Text(box.geminiStatus).font(.subheadline)
                    HStack {
                        // The system paste button reads the clipboard without a permission prompt.
                        PasteButton(payloadType: String.self) { strings in
                            DispatchQueue.main.async { box.saveGeminiKey(strings.first ?? "") }
                        }
                        .labelStyle(.titleAndIcon)
                        if box.geminiKeySet {
                            Button("Check") { box.checkGeminiKey() }.buttonStyle(.bordered)
                            Button("Remove", role: .destructive) { box.removeGeminiKey() }.buttonStyle(.bordered)
                        }
                    }
                    if box.geminiKeySet {
                        Picker("Clip every", selection: $box.geminiInterval) {
                            ForEach(SensorBox.intervals, id: \.self) { Text("\(Int($0)) s").tag($0) }
                        }
                        .pickerStyle(.segmented)
                        Text("\(box.geminiModel) · \(box.geminiRequests) requests\(box.geminiLatency.map { String(format: " · last answer %.1f s", $0) } ?? "")")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        SecureField("…or type the key", text: $typedKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onSubmit { box.saveGeminiKey(typedKey); typedKey = "" }
                        Text("Copy your Gemini API key on the Mac, then tap Paste here (Universal Clipboard). It is stored in this iPhone's Keychain only.")
                            .font(.caption).foregroundStyle(.secondary)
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

                Text(box.geminiKeySet
                     ? "With the Gemini key set, a \(Int(box.geminiInterval))-second audio clip goes to Google Gemini every \(Int(box.geminiInterval)) seconds for analysis. The display only gets sound names and loudness. Keep this phone plugged in with the screen on, next to the pod."
                     : "Only sound names and loudness leave this phone, never audio. Keep it plugged in with the screen on, next to the pod.")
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
        let names = box.displayNames.joined(separator: ", ")
        switch box.displayNames.count {
        case 0: return "Display found, syncing clock…"
        case 1: return "Sending to the display (\(names))"
        default: return "Sending to \(box.displayNames.count) displays (\(names))"
        }
    }

    private var directionText: String {
        guard let p = box.pod else { return "No pod" }
        guard let b = p.bearing else { return "Unclear" }
        return "\(Direction.sector(b)) · \(Int(b.rounded()))°"
    }

    // MARK: Pieces

    static func symbol(for category: String) -> String {
        switch category {
        case "engine", "vehicle": return "car"
        case "road": return "road.lanes"
        case "siren_alarm": return "light.beacon.max"
        case "horn": return "horn"
        case "speech": return "person.wave.2"
        case "music": return "music.note"
        case "water": return "drop"
        case "wind_weather": return "wind"
        case "animal": return "pawprint"
        case "nature": return "leaf"
        case "household": return "house"
        case "machine_tool": return "wrench.and.screwdriver"
        case "impact": return "burst"
        case "electronic": return "speaker.wave.2"
        default: return "waveform"
        }
    }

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

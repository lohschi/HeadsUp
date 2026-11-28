import SwiftUI

/// Setup for using several iPhones as the car's ears: this phone's role and place, the connected phones, and calibration.
/// Also the sensor pod (an ESP32 with three microphones): connection, live levels, direction and its calibration.
struct EarsSetupView: View {
    @ObservedObject var ears: EarsCoordinator
    @EnvironmentObject private var engine: SoundEngine
    @Environment(\.dismiss) private var dismiss
    @AppStorage(DevTools.key) private var devTools = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("This phone is", selection: $ears.role) {
                        ForEach(DeviceRole.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Where it sits", selection: $ears.position) {
                        ForEach(EarPosition.allCases) { Text($0.title).tag($0) }
                    }
                    if ears.role == .hub {
                        Toggle("Only show what the ears hear", isOn: $ears.displayOnly)
                    }
                } footer: {
                    Text(ears.role == .hub
                         ? "The display shows the map and CarPlay and listens too. Put up to three other phones around the car as ears: front left, front right and rear, ideally near the windows with the microphone facing out."
                         : "This phone only listens and sends loudness and sound names to the display. Never audio. Keep it plugged in with the screen on.")
                }

                SensorPodSection(ears: ears, isLive: engine.mode == .live || ears.role == .ear)

                if ears.role == .hub {

                    Section("Phones") {
                        if ears.statuses.isEmpty {
                            Text("Looking for ears…").foregroundStyle(.secondary)
                        }
                        ForEach(ears.statuses) { s in
                            HStack {
                                Circle().fill(s.isActive ? Color.green : Color.secondary).frame(width: 9, height: 9)
                                VStack(alignment: .leading) {
                                    Text(s.isThisPhone ? "This phone" : s.name)
                                    Text(s.position.title).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(s.isActive ? "\(Int(s.prominence.rounded())) dB" : "silent")
                                    .monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        if engine.mode != .live && (devTools || DevTools.isOn) {
                            Label("Switch to Live microphone to combine the phones.", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                        }
                    }

                    Section {
                        Button("Calibrate (5 seconds)") { ears.calibrate() }
                            .disabled(isCalibrating)
                        calibrationText
                        Button("Reset calibration", role: .destructive) { ears.resetCalibration() }
                    } header: {
                        Text("Calibration")
                    } footer: {
                        Text("Phones hear differently. Play a steady sound (for example a siren video) from the middle of the car, then tap Calibrate. Afterwards a sound from the middle shows no direction, so a more sensitive phone can't pull every arrow towards itself.")
                    }
                }
                if devTools || DevTools.isOn {
                    DeveloperToolsSection(close: { dismiss() })
                }
            }
            .navigationTitle("Sensor box")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var isCalibrating: Bool {
        if case .running = ears.calibration { return true }
        return false
    }

    @ViewBuilder private var calibrationText: some View {
        switch ears.calibration {
        case .idle: EmptyView()
        case .running(let progress): ProgressView(value: progress) { Text("Listening… keep the sound playing") }
        case .done(let text): Label(text, systemImage: "checkmark.circle").foregroundStyle(.green)
        case .failed(let text): Label(text, systemImage: "xmark.circle").foregroundStyle(.red)
        }
    }
}

/// The sensor pod: where directions come from, whether the pod is connected, its three levels and the direction,
/// calibration, and the simulator's fake pod.
private struct SensorPodSection: View {
    @ObservedObject var ears: EarsCoordinator
    let isLive: Bool

    var body: some View {
        Section {
            Picker("Direction from", selection: $ears.directionSource) {
                ForEach(DirectionSource.allCases) { Text($0.title).tag($0) }
            }

            if ears.directionSource != .phones {
                HStack {
                    Circle().fill(ears.podStatus.isConnected ? Color.green : Color.secondary).frame(width: 9, height: 9)
                    Text(ears.podStatus.summary)
                }
                .accessibilityElement(children: .combine)

                ForEach(PodSensor.allCases) { s in
                    PodLevelBar(title: s.title, value: level(s), active: ears.podLevels != nil)
                }

                LabeledContent("Direction", value: directionText)
                    .accessibilityLabel("Direction: \(directionText)")

                if ears.podStatus.clipping {
                    Label("A sensor is overloaded (too close or too loud).", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                if !isLive && ears.podLevels != nil {
                    Label("Switch to Live microphone to name the sounds the pod locates.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }

                Button(ears.podStatus.calibrating ? "Calibrating… keep the sound playing" : "Calibrate pod (5 seconds)") {
                    ears.calibratePod()
                }
                .disabled(!ears.podStatus.isConnected || ears.podStatus.calibrating)
                if ears.podStatus.calibrationFailed && !ears.podStatus.calibrating {
                    Label("Too quiet to compare. Play the sound louder and closer, right above the middle of the pod.", systemImage: "xmark.circle")
                        .foregroundStyle(.red)
                } else if ears.podStatus.calibrated && !ears.podStatus.calibrating {
                    Label("Calibrated (stored on the pod)", systemImage: "checkmark.circle").foregroundStyle(.green)
                }
                Button("Reset pod calibration", role: .destructive) { ears.resetPodCalibration() }
                    .disabled(!ears.podStatus.isConnected)
            }
        } header: {
            Text("Sensor pod")
        } footer: {
            Text("The pod is a small box with microphones on the left, right and back. It tells which side a sound comes from; the phone still says what the sound is. Connect it to the display, or to an ear: the ear passes its levels on (the sensor box). Automatic uses the pod while it sends and other phones otherwise. To calibrate, play a steady sound right above the middle of the pod and tap Calibrate.")
        }

        #if DEBUG
        Section {
            Toggle("Fake sensor pod", isOn: $ears.useFakePod)
            if ears.useFakePod {
                Picker("Fake pod hears", selection: $ears.fakePodSound) {
                    ForEach(FakeSensorPod.Sound.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Fake siren on this phone", isOn: $ears.fakePhoneSiren)
            }
        } header: {
            Text("Sensor pod testing")
        } footer: {
            Text("Bluetooth doesn't work in the simulator. The fake pod sends made-up levels, and the fake siren stands in for this phone's microphone. With Live microphone on, a siren then shows up from the fake pod's direction. Launch arguments: -fakeSensorPod, -fakePodSiren.")
        }
        #endif
    }

    private func level(_ s: PodSensor) -> Double {
        guard let p = ears.podLevels else { return 0 }
        switch s {
        case .left: return p.left
        case .right: return p.right
        case .rear: return p.rear
        }
    }

    private var directionText: String {
        guard let p = ears.podLevels else { return "–" }
        guard let b = p.bearing else { return "No clear direction" }
        return "\(Direction.sector(b)) · \(Int(b.rounded()))° · \(Int((p.strength * 100).rounded())) %"
    }
}

/// One sensor's level above its background noise, 0–30 dB.
private struct PodLevelBar: View {
    let title: String
    let value: Double
    let active: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(title).frame(width: 64, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.2))
                    Capsule().fill(Color.accentColor)
                        .frame(width: geo.size.width * min(1, max(0, value) / 30))
                        .animation(.easeOut(duration: 0.15), value: value)
                }
            }
            .frame(height: 10)
            Text(active ? "\(Int(value.rounded())) dB" : "–")
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(active ? "\(Int(value.rounded())) decibels above background" : "no data")")
    }
}

/// The knobs for building and demoing HeadsUp: where sounds come from, test sounds, the demo scene and sharing with the
/// demo Macs. Only shown with developer tools on (DevTools.swift); a person using the app never sees them.
private struct DeveloperToolsSection: View {
    @EnvironmentObject private var engine: SoundEngine
    @AppStorage(DevTools.key) private var devTools = false
    let close: () -> Void

    var body: some View {
        Section {
            Picker("Source", selection: $engine.mode) {
                ForEach(SoundEngine.Mode.allCases) { Text($0.title).tag($0) }
            }
            if engine.mode != .mirror {
                Toggle("Guess direction with iPhone mics", isOn: $engine.estimateDirection)
                Toggle("Share with Macs nearby", isOn: $engine.shareScene)
            }
            if engine.mode == .replay {
                Toggle("Play recorded sound", isOn: $engine.replaySound)
            }
            if engine.mode != .mirror {
                Menu {
                    ForEach(SoundKind.allCases) { kind in
                        Button { engine.trigger(kind); close() } label: { Label(kind.label, systemImage: kind.symbol) }
                    }
                } label: { Label("Test a sound", systemImage: "speaker.wave.2") }
                Button { engine.replayScene(); close() } label: { Label("Replay demo scene", systemImage: "play.circle") }
            }
            Toggle("Developer tools", isOn: $devTools)
        } header: {
            Text("Developer tools")
        } footer: {
            Text("Hidden for people using the app. Switch on or off with a long press on the HeadsUp name, or launch with -devTools. With them off, a demo source keeps running in the background and the app shows \u{201C}Listening\u{201D}.")
        }
    }
}

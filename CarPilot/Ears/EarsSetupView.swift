import SwiftUI

/// Setup for using several iPhones as the car's ears: this phone's role and place, the connected phones, and calibration.
struct EarsSetupView: View {
    @ObservedObject var ears: EarsCoordinator
    @EnvironmentObject private var engine: SoundEngine
    @Environment(\.dismiss) private var dismiss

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
                } footer: {
                    Text(ears.role == .hub
                         ? "The display shows the map and CarPlay and listens too. Put up to three other phones around the car as ears: front left, front right and rear, ideally near the windows with the microphone facing out."
                         : "This phone only listens and sends loudness and sound names to the display. Never audio. Keep it plugged in with the screen on.")
                }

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
                        if engine.mode != .live {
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

                    Section {
                        Toggle("Show phones on the map", isOn: $ears.showOverlay)
                    } footer: {
                        Text("A small diagram of the car with each phone's loudness and the direction they agree on. Handy for demos.")
                    }
                }
            }
            .navigationTitle("Phones as ears")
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

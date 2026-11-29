import AVFoundation
import SwiftUI

/// The menu bar icon: an ear while listening, a warning when the microphone isn't working.
struct MenuBarIcon: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.paused {
            Image(systemName: "ear.badge.waveform").opacity(0.45)
        } else if model.micPermission != .authorized && model.audioStatus.deviceName.hasPrefix("File") == false || model.audioStatus.error != nil {
            Image(systemName: "ear.trianglebadge.exclamationmark")
        } else if let emergency = model.emergency {
            Image(systemName: emergency.category.symbol)
        } else if let urgent = model.alerts.first, urgent.urgency >= .urgent {
            Image(systemName: urgent.category.symbol)
        } else {
            Image(systemName: "ear")
        }
    }
}

/// What opens from the menu bar: status, the latest sounds, what was filtered out, and quick actions.
struct MenuContent: View {
    @EnvironmentObject var model: AppModel
    @State private var showIgnored = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let emergency = model.emergency {
                HStack {
                    Label(emergency.title, systemImage: emergency.category.symbol)
                        .font(.callout.weight(.bold))
                        .foregroundStyle(Urgency.emergency.color)
                    Spacer()
                    Button("Dismiss alarm (2 min)") { model.dismissAlarm() }
                }
            } else if let until = model.alarmSnoozedUntil {
                HStack {
                    Text("Alarm pop-ups paused until \(until.formatted(date: .omitted, time: .shortened))").font(.caption)
                    Spacer()
                    Button("Show again") { model.undoDismissAlarm() }
                }
            }
            if needsKey {
                KeyEntry()
            }
            Divider()
            recent
            if !model.ignored.isEmpty {
                DisclosureGroup(isExpanded: $showIgnored) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.ignored.prefix(6)) { s in
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(s.label) · \(s.time.formatted(date: .omitted, time: .shortened))").font(.caption.weight(.medium))
                                Text(s.reason).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    Text("Filtered out (\(model.ignored.count))").font(.callout)
                }
            }
            Divider()
            statusLines
            Divider()
            IPhoneSceneMenuSection()
            HStack {
                Button("Test alert") { model.showTestAlert() }
                Button("Clear") { model.clearAlerts() }.disabled(model.alerts.isEmpty)
                Spacer()
                SettingsLink { Text("Settings…") }
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 360)
    }

    /// Show the key field right in the menu until a key works, so nobody has to find the Settings window.
    private var needsKey: Bool {
        guard model.useGemini else { return false }
        switch model.keyStatus {
        case .missing, .rejected, .failed: return true
        default: return false
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Image("Logo")
                .resizable()
                .scaledToFit()
                .frame(width: 32, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .saturation(model.paused ? 0 : 1)
                .opacity(model.paused ? 0.6 : 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("HeadsUp").font(.headline)
                Text(statusText).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Toggle("Listening", isOn: Binding(get: { !model.paused }, set: { model.paused = !$0 }))
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }

    private var statusText: String {
        if model.paused { return "Paused" }
        if let e = model.audioStatus.error { return e }
        if model.micPermission == .denied || model.micPermission == .restricted, !model.audioStatus.deviceName.hasPrefix("File") {
            return "Microphone blocked: allow HeadsUp in System Settings › Privacy & Security › Microphone"
        }
        if !model.audioStatus.running { return "Starting…" }
        let level = Int(max(0, model.level - model.noiseFloor))
        return "Listening on \(model.audioStatus.deviceName) · \(level) dB above background"
    }

    @ViewBuilder private var recent: some View {
        Text(model.history.isEmpty ? "No sounds yet" : "Recent sounds").font(.callout.weight(.semibold))
        ForEach(model.history.prefix(5)) { a in
            HStack(spacing: 10) {
                Image(systemName: a.category.symbol)
                    .foregroundStyle(a.urgency.color)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(a.title).font(.callout.weight(.medium))
                    Text("\(a.place.summary) · \(a.decidedBy)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(a.firstHeard.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var statusLines: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(geminiLine, systemImage: "sparkles").font(.caption)
            Label(directionLine, systemImage: "location.north.line").font(.caption)
            if model.learnScene {
                HStack(alignment: .firstTextBaseline) {
                    Label(sceneLine, systemImage: "building.2").font(.caption)
                    Spacer()
                    Button("Relearn") { model.relearnScene() }.controlSize(.small)
                }
            }
            if let note = model.lastGeminiNote {
                Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
            if !model.topLabels.isEmpty {
                Text("Hearing: " + model.topLabels.map { "\($0.0) \(Int($0.1 * 100))%" }.joined(separator: ", "))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private var sceneLine: String {
        let names = model.usualHere.map { $0.label.replacingOccurrences(of: "_", with: " ") }
        if model.sceneLearningFast { return names.isEmpty ? "Learning this place…" : "Learning this place: \(names.joined(separator: ", "))" }
        return names.isEmpty ? "Nothing constant here: every sound counts" : "Usual here, not shown: \(names.joined(separator: ", "))"
    }

    private var geminiLine: String {
        guard model.useGemini else { return "Gemini off: on-device detection only" }
        guard model.hasKey else { return "No Gemini key yet: add it in Settings" }
        return "Gemini (\(model.model)): \(model.keyStatus.text) · \(model.callsThisHour) checks this hour"
    }

    private var directionLine: String {
        switch model.directionMode {
        case .off: return "Direction off"
        case .array where !model.arrayUsable:
            return "Mic array: needs \(model.geometry.neededChannels) input channels, \(model.audioStatus.deviceName) has \(model.audioStatus.channels)"
        default:
            var parts: [String] = []
            if model.arrayUsable { parts.append("mic array (\(model.audioStatus.channels) ch)") }
            let phones = model.earHub.ears.filter { !$0.isMac && $0.isActive }.count
            if model.directionMode != .array { parts.append("\(phones) iPhone ear\(phones == 1 ? "" : "s")") }
            return "Direction from " + parts.joined(separator: " + ")
        }
    }
}

/// Paste field for the Gemini key, used in the menu and in Settings.
struct KeyEntry: View {
    @EnvironmentObject var model: AppModel
    @State private var keyField = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Gemini API key").font(.callout.weight(.semibold))
            Button {
                // Reads the clipboard only when pressed. Works even where ⌘V doesn't reach the field.
                let clip = NSPasteboard.general.string(forType: .string) ?? ""
                AppModel.log("key: paste button pressed, clipboard has \(clip.trimmingCharacters(in: .whitespacesAndNewlines).count) characters")
                if !clip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { model.saveKey(clip) }
            } label: {
                Label("Paste key from clipboard and save", systemImage: "doc.on.clipboard")
            }
            .buttonStyle(.borderedProminent)
            HStack {
                SecureField("or type / paste it here", text: $keyField)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(save)
                Button("Save", action: save).disabled(keyField.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text(model.keyStatus.text).font(.caption).foregroundStyle(.secondary).lineLimit(3)
        }
    }

    private func save() {
        model.saveKey(keyField)
        keyField = ""
    }
}

// MARK: Settings window

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            DirectionSettings().tabItem { Label("Direction", systemImage: "location.north.line") }
            GeminiSettings().tabItem { Label("Gemini", systemImage: "sparkles") }
        }
        .frame(width: 520)
        .onAppear { NSApp.activate(ignoringOtherApps: true) }
    }
}

private struct GeneralSettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Toggle("Listening", isOn: Binding(get: { !model.paused }, set: { model.paused = !$0 }))
            Toggle("Show a small dot while listening", isOn: $model.showListeningDot)
            Toggle("Learn which sounds are normal here", isOn: $model.learnScene)
            Text("Background that keeps going (chatter in a café, an office printer) stops popping up after a minute or two. New sounds, and usual ones that get much louder, still show. Alarms, sirens, screams, glass, bangs, a crying baby and running water are never learned away.")
                .font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading) {
                Slider(value: $model.sensitivity, in: 0...1) {
                    Text("Sensitivity")
                } minimumValueLabel: { Text("Clear sounds").font(.caption) } maximumValueLabel: { Text("Faint sounds").font(.caption) }
            }
            Button("Show a test alert") { model.showTestAlert() }
            Text("A small circle pops up at the edge of the screen in the direction of the sound: the top edge is ahead, the bottom edge is behind you, the sides are left and right. A sound behind you on the right shows in the bottom-right corner. Without a direction it shows at the top middle. Circles float above every app, also in full screen, never take focus, and fade out on their own: after 5 s for minor sounds, 8 s for important ones and 15 s for urgent ones.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

private struct DirectionSettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section("Microphone") {
                Picker("Input", selection: $model.deviceUID) {
                    Text("System default").tag("")
                    ForEach(model.devices) { d in
                        Text("\(d.name) (\(d.channels) channel\(d.channels == 1 ? "" : "s"))").tag(d.uid)
                    }
                }
                Button("Refresh list") { model.refreshDevices() }
                Picker("Direction from", selection: $model.directionMode) {
                    ForEach(DirectionMode.allCases) { Text($0.title).tag($0) }
                }
            }
            Section("Microphone array") {
                Picker("Layout", selection: $model.geometry.layout) {
                    ForEach(MicGeometry.Layout.allCases) { Text($0.title).tag($0) }
                }
                if model.geometry.layout == .stereo {
                    Stepper("Spacing: \(Int(model.geometry.stereoSpacing * 100)) cm", value: $model.geometry.stereoSpacing, in: 0.02...0.6, step: 0.01)
                } else {
                    Stepper("Microphones: \(model.geometry.micCount)", value: $model.geometry.micCount, in: 3...8)
                    Stepper("Radius: \(Int((model.geometry.radius * 1000).rounded())) mm", value: $model.geometry.radius, in: 0.01...0.2, step: 0.001)
                    Stepper("First microphone at \(Int(model.geometry.firstMicAngle))°", value: $model.geometry.firstMicAngle, in: 0...359, step: 15)
                    Toggle("Numbered clockwise", isOn: $model.geometry.clockwise)
                }
                Stepper("First microphone is input channel \(model.geometry.firstChannel + 1)", value: $model.geometry.firstChannel, in: 0...15)
                HStack {
                    Button("ReSpeaker USB Mic Array preset") { model.geometry = .respeaker }
                    Button("Stereo mic preset") { model.geometry = .stereoDefault }
                }
                HStack {
                    Button("The last sound came from straight ahead") { model.setArrayAhead() }
                        .disabled(model.arrayPlace == nil)
                    if let p = model.arrayPlace, let b = p.bearing {
                        Text("last: \(Int(b))°, \(Int(p.confidence * 100)) %").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(model.arrayUsable
                     ? "Using \(model.geometry.micTotal) microphones on \(model.audioStatus.deviceName)."
                     : "Not active: \(model.audioStatus.deviceName) has \(model.audioStatus.channels) input channel(s), the layout needs \(model.geometry.neededChannels). The built-in MacBook microphone is a single channel, so it can't tell direction.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("iPhones as ears") {
                Text("On each iPhone, open HeadsUp › Ears › role \"Ear\", and pick its spot: Front left = left of you, Front right = right of you, Rear = behind you. The Mac's own microphone counts as one ear by the screen. Loudness only is sent, never audio.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(model.earHub.ears) { ear in
                    HStack {
                        Image(systemName: ear.isMac ? "laptopcomputer" : "iphone")
                        Text(ear.name)
                        Text(ear.spot.title).foregroundStyle(.secondary)
                        Spacer()
                        Text(ear.isActive ? "\(Int(ear.prominence)) dB" : "silent").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.callout)
                }
                HStack {
                    Button("Calibrate (5 s)") { model.earHub.calibrate() }.disabled(model.earHub.isCalibrating)
                    if let m = model.earHub.calibrationMessage { Text(m).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refreshDevices() }
    }
}

private struct GeminiSettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Toggle("Ask Gemini before showing a sound", isOn: $model.useGemini)
            Section("API key") {
                KeyEntry()
                HStack {
                    Button("Check") { model.checkKey() }.disabled(!model.hasKey)
                    Button("Remove", role: .destructive) { model.saveKey("") }.disabled(!model.hasKey)
                }
            }
            Section("Model and limits") {
                TextField("Model", text: $model.model)
                Stepper("At most \(model.maxCallsPerHour) checks per hour (\(model.callsThisHour) used)", value: $model.maxCallsPerHour, in: 10...1000, step: 10)
            }
            Text("HeadsUp listens on this Mac all the time with Apple's on-device classifier. Only when it hears a possibly important sound does it send the last 3.5 seconds (16 kHz mono) to Google's Gemini API, which decides whether it is worth showing. Typing, music, videos and fans are filtered out. Without a key, or offline, the on-device result is used. The key is stored in your login Keychain.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

/// Menu bar: what the iPhone setup (the sensor box, through the HeadsUp display) hears, shown on this Mac.
struct IPhoneSceneMenuSection: View {
    @ObservedObject private var display = SceneDisplay.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("iPhone sensor box").font(.headline)
            Toggle("Sounds at the screen edge", isOn: $display.edgeLights)
            Toggle("Small surround view (bottom right)", isOn: $display.mini)
            Toggle("Show what people say (captions)", isOn: $display.captions)
            if let receiver = display.receiver {
                SourcePicker(receiver: receiver)
                ReceiverStatusLine(receiver: receiver)
            }
            Button {
                AppDelegate.shared?.showSurround()
            } label: {
                Label("Large surround view…", systemImage: "dot.radiowaves.left.and.right")
            }
        }
    }
}

/// Which HeadsUp display to show when several are nearby (for example a friend's simulator on the same Wi-Fi).
private struct SourcePicker: View {
    @ObservedObject var receiver: SceneReceiver

    var body: some View {
        Picker("Display", selection: Binding(get: { receiver.preferredSource ?? "" },
                                             set: { receiver.preferredSource = $0.isEmpty ? nil : $0 })) {
            Text("Automatic").tag("")
            ForEach(names, id: \.self) { name in
                Text(receiver.availableSources.contains(name) ? name : "\(name) (not found)").tag(name)
            }
        }
        .disabled(receiver.isFake)
    }

    private var names: [String] {
        var all = receiver.availableSources
        if let p = receiver.preferredSource, !all.contains(p) { all.append(p) }
        return all
    }
}

private struct ReceiverStatusLine: View {
    @ObservedObject var receiver: SceneReceiver

    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    private var text: String {
        switch receiver.status {
        case .searching: return receiver.preferredSource.map { "Waiting for \($0)…" } ?? "Searching for the iPhone display…"
        case .connecting(let name): return "Connecting to \(name)…"
        case .connected(let name): return "Connected to \(name)"
        case .fake: return "Fake scene (--fake-scene)"
        }
    }
}

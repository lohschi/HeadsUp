import SwiftUI

/// Explains why HeadsUp wants to send notifications before iOS asks. Shown once, only when an Apple Watch is paired.
struct WatchSetupSheet: View {
    @ObservedObject var bridge: WatchBridge
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Image(systemName: "applewatch.radiowaves.left.and.right")
                .font(.system(size: 64, weight: .semibold))
                .foregroundStyle(Color(Palette.accent))
                .accessibilityHidden(true)
            Text("Feel alerts on your Apple Watch")
                .font(.system(size: 30, weight: .bold))
            VStack(alignment: .leading, spacing: 12) {
                Text("HeadsUp can tap your wrist when it hears a siren, a train horn, skidding tyres or a turn signal left on. Each sound has its own vibration pattern.")
                Text("When the HeadsUp watch app is not open, the alert comes as a notification instead. iOS needs your permission for that.")
                Text("HeadsUp only notifies you about important sounds. Critical ones (sirens, trains, skidding) are marked Time Sensitive so they get through Driving Focus.")
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 19))
            Spacer()
            Button {
                bridge.requestNotificationPermission(completion: done)
            } label: {
                Text("Allow notifications")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            Button("Not now", action: done)
                .font(.system(size: 18))
                .frame(maxWidth: .infinity)
        }
        .padding(28)
        .interactiveDismissDisabled(false)
    }
}

extension View {
    /// Shows `WatchSetupSheet` once, when a watch is paired and notifications have not been decided yet.
    func watchSetupPrompt() -> some View { modifier(WatchSetupPrompt()) }
}

private struct WatchSetupPrompt: ViewModifier {
    @ObservedObject private var bridge = WatchBridge.shared
    @AppStorage("watchSetupShown") private var shown = false

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(
            get: { !shown && bridge.isPaired && bridge.notificationStatus == .notDetermined },
            set: { if !$0 { shown = true } }
        )) {
            WatchSetupSheet(bridge: bridge) { shown = true }
        }
    }
}

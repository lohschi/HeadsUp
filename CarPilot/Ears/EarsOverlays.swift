import SwiftUI

/// Menu entries for the phones-as-ears feature, placed in the main menu.
///
/// Not observed on purpose: the coordinator publishes the sensor pod's levels 10 times a second, and a SwiftUI menu
/// whose content keeps changing doesn't open. The menu content is rebuilt every time it opens anyway.
struct EarsMenuItems: View {
    private let ears = SoundEngine.shared.ears

    var body: some View {
        Section("Ears") {
            Button { ears.showSetup = true } label: { Label("Set up phones and sensor pod…", systemImage: "iphone.radiowaves.left.and.right") }
        }
    }
}

/// Adds the ears setup sheet and the ear's full-screen status to the main screen.
///
/// Subscribes only to the two values it needs instead of observing the whole coordinator, which publishes the
/// sensor pod's levels 10 times a second: re-evaluating this modifier that often keeps the main menu from opening.
struct EarsOverlays: ViewModifier {
    private let ears = SoundEngine.shared.ears
    @State private var role = SoundEngine.shared.ears.role
    @State private var showSetup = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if role == .ear { EarStatusView(ears: ears) }
            }
            .sheet(isPresented: Binding(get: { showSetup }, set: { ears.showSetup = $0 })) {
                EarsSetupView(ears: ears).environmentObject(SoundEngine.shared)
            }
            .onReceive(ears.$role.removeDuplicates()) { role = $0 }
            .onReceive(ears.$showSetup.removeDuplicates()) { showSetup = $0 }
    }
}

extension View {
    func earsOverlays() -> some View { modifier(EarsOverlays()) }
}

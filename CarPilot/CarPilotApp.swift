import SwiftUI

/// CarPilot shows the sounds around the car for deaf and hard-of-hearing drivers.
/// The iPhone gets this SwiftUI window; CarPlay gets `CarPlaySceneDelegate` (declared in Info.plist).
@main
struct CarPilotApp: App {
    @StateObject private var engine = SoundEngine.shared

    init() {
        SoundEngine.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(engine)
        }
    }
}

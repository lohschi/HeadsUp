import Foundation

/// Developer tools: the source switch (live, demo drive, recorded drive, mirror), test sounds, the demo scene and the
/// other knobs used to build and demo HeadsUp. Off by default, so the app looks exactly like it does for someone using
/// it: no "Demo" or "Test" buttons, and the status says "Listening" even while a demo source runs in the background.
///
/// Switch on with a long press (1.5 s) on the HeadsUp name at the top left, or launch with `-devTools`.
enum DevTools {
    static let key = "dev.tools"
    static let launchArgument = "-devTools"

    static var isOn: Bool {
        ProcessInfo.processInfo.arguments.contains(launchArgument) || UserDefaults.standard.bool(forKey: key)
    }

    /// Switches the stored setting (the launch argument, if given, keeps them on).
    static func toggle() {
        UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: key), forKey: key)
    }
}

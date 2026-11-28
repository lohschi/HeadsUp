import Foundation

/// Developer tools: test sounds, sharing with the demo Macs and the other knobs used to build HeadsUp. Off by default,
/// so the app looks exactly like it does for someone using it.
///
/// The source (live, demo drive, recorded drive, mirror) has no switch anywhere in the app or on CarPlay, not even
/// here: it is set in the background by launch arguments (`-mode live|demo|replay`, `-demo`, `-mirror`, `-display`)
/// or the stored `mode` default, as Tools/demo/mac2.sh does. The status then still says "Listening".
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

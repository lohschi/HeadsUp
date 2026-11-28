import AppKit
import SwiftUI

/// HeadsUp for Mac: listens for sounds around a deaf or hard-of-hearing person at their computer and pops up a small
/// circle at the edge of the screen in the direction of the sound, above every app, with what it was.
/// It lives in the menu bar only (no Dock icon).
@main
struct HeadsUpMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent().environmentObject(delegate.model)
        } label: {
            MenuBarIcon().environmentObject(delegate.model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView().environmentObject(delegate.model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var overlay: OverlayController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        model.start()
        overlay = OverlayController(model: model)
        if CommandLine.arguments.contains("--test-alerts") {
            for i in 0..<4 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 * Double(i)) { self.model.showTestAlert() } }
        }
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            let url = URL(fileURLWithPath: args[i + 1])
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { self.overlay?.snapshot(to: url) }
        }
    }
}

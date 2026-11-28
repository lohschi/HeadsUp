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
    /// For the menu's "Surround view" button (SwiftUI's delegate adaptor hides the delegate from NSApp.delegate).
    private(set) static weak var shared: AppDelegate?

    let model = AppModel()
    private var overlay: OverlayController?
    /// The iPhone's scene for the surround view (`--fake-scene`: synthetic, no iPhone needed).
    lazy var sceneReceiver = SceneReceiver(fake: CommandLine.arguments.contains("--fake-scene"))
    private lazy var surround = SurroundWindowController(receiver: sceneReceiver)

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        NSApp.setActivationPolicy(.accessory)
        installEditMenu()
        model.start()
        overlay = OverlayController(model: model)
        if CommandLine.arguments.contains("--test-alerts") {
            for i in 0..<4 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 * Double(i)) { self.model.showTestAlert() } }
        }
        let args = CommandLine.arguments
        // --iphone-overlay: Mac 1 of the demo. The iPhone's sounds as edge lights over the whole screen, plus the small
        // surround view in the bottom-right corner (not with --no-mini). Also switchable in the menu bar.
        let iphoneOverlayAtLaunch = args.contains("--iphone-overlay")
        SceneDisplay.shared.configure(receiver: sceneReceiver, forceOn: iphoneOverlayAtLaunch, noMini: args.contains("--no-mini"))
        // --surround: open the big surround window at launch, full screen. --windowed keeps it a window.
        let surroundAtLaunch = args.contains("--surround")
        if surroundAtLaunch { showSurround(fullScreen: !args.contains("--windowed")) }
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            let url = URL(fileURLWithPath: args[i + 1])
            // --snapshot-delay <seconds> (default 4.5): for sounds that take a while to be recognised.
            let delay = args.firstIndex(of: "--snapshot-delay").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } ?? 4.5
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                // With --surround the snapshot shows the surround window, with --iphone-overlay the edge lights (and the
                // corner view next to it, as <path>-mini.png), otherwise the desk overlay.
                if surroundAtLaunch {
                    self.surround.snapshot(to: url)
                } else if iphoneOverlayAtLaunch {
                    SceneDisplay.shared.snapshot(to: url)
                } else {
                    self.overlay?.snapshot(to: url)
                }
            }
        }
    }

    func showSurround(fullScreen: Bool = false) {
        surround.show(fullScreen: fullScreen)
    }

    /// A menu-bar-only app has no visible menu bar, so ⌘C / ⌘V / ⌘A in text fields need an (invisible) Edit menu.
    private func installEditMenu() {
        let main = NSApp.mainMenu ?? NSMenu()
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }
}

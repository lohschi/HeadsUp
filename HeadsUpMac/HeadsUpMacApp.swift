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
        installEditMenu()
        model.start()
        overlay = OverlayController(model: model)
        if CommandLine.arguments.contains("--test-alerts") {
            for i in 0..<4 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 * Double(i)) { self.model.showTestAlert() } }
        }
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            let url = URL(fileURLWithPath: args[i + 1])
            // --snapshot-delay <seconds> (default 4.5): for sounds that take a while to be recognised.
            let delay = args.firstIndex(of: "--snapshot-delay").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } ?? 4.5
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.overlay?.snapshot(to: url) }
        }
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

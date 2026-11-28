import SwiftUI
import UserNotifications
import WatchKit

/// HeadsUp on the Apple Watch: shows the iPhone's current sound alert and taps the wrist with a pattern per sound.
@main
struct HeadsUpWatchApp: App {
    @StateObject private var receiver = AlertReceiver.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        AlertReceiver.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            AlertView(receiver: receiver)
        }
        .onChange(of: scenePhase) { _, phase in
            // A drive session can only start while the app is in front. Start it every time the app opens.
            if phase == .active {
                receiver.startDriveSession()
                receiver.poll()
            }
        }
        .backgroundTask(.watchConnectivity) {
            await AlertReceiver.shared.drainPendingContent()
        }

        // Notifications forwarded from the iPhone (when the watch app is not running) use this layout on the watch.
        WKNotificationScene(controller: AlertNotificationController.self, category: "HEADSUP_ALERT")
    }
}

/// Long look of a forwarded HeadsUp notification: the same big alert card as in the app.
final class AlertNotificationController: WKUserNotificationHostingController<AlertNotificationView> {
    private var alert: WatchAlert?

    override var body: AlertNotificationView { AlertNotificationView(alert: alert) }

    override func didReceive(_ notification: UNNotification) {
        if case .alert(let a) = WatchAlert.decode(notification.request.content.userInfo as? [String: Any] ?? [:]) {
            alert = a
        }
    }
}

struct AlertNotificationView: View {
    let alert: WatchAlert?

    var body: some View {
        if let alert {
            AlertCard(alert: alert)
        } else {
            HStack(spacing: 8) {
                Image("Logo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 32, height: 32)
                    .clipShape(Circle())
                    .accessibilityHidden(true)
                Text("HeadsUp").font(.headline)
            }
        }
    }
}

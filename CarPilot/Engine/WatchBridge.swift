import Combine
import UIKit
import UserNotifications
import WatchConnectivity

/// Sends the current sound alert to the HeadsUp Apple Watch app, so the driver feels it on the wrist.
///
/// Delivery, most reliable first (see README-watch.md for the reasons):
/// 1. `sendMessage` while the watch app is reachable (in front, or running a drive session in the background).
///    The watch plays its own haptic pattern for each sound.
/// 2. The watch app asks for the current alert itself (`poll`) while it runs in the background, because messages
///    from the phone do not always reach a watch app that is not in front.
/// 3. `updateApplicationContext` with the latest alert, so the watch app is up to date as soon as it opens.
/// 4. When the watch app is not reachable: a local notification (time-sensitive for critical sounds). iOS forwards
///    it to the watch when the iPhone is locked, for example while CarPlay is in use. That gives the standard
///    notification haptic, not our patterns.
///
/// Message format (a plist dictionary, mirrored in the watch app's `WatchAlert.swift`, keep both in sync):
/// `v` 1, `state` "alert" or "clear", `id` event id, `kind` SoundKind raw value, `title`, `symbol` SF Symbol,
/// `urgency` "critical" or "warning", `bearing` degrees clockwise from ahead (absent when unknown), `cabin` Bool,
/// `where`, `hint`, `t` send time (seconds since 1970).
final class WatchBridge: NSObject, ObservableObject {
    static let shared = WatchBridge()

    static let notificationCategory = "HEADSUP_ALERT"

    /// A watch is paired and the HeadsUp watch app is installed.
    @Published private(set) var watchAppInstalled = false
    @Published private(set) var isPaired = false
    @Published private(set) var notificationStatus: UNAuthorizationStatus = .notDetermined

    private var session: WCSession? { WCSession.isSupported() ? WCSession.default : nil }
    private var cancellables: Set<AnyCancellable> = []
    private var current: [String: Any] = WatchBridge.clearPayload()
    private var currentID: Int?
    private var lastSent = Date.distantPast
    private var heartbeat: Timer?
    private var started = false

    /// Last notification per sound kind, so the same sound does not notify again and again.
    private var notifiedAt: [SoundKind: Date] = [:]
    private var notifiedIDs: Set<Int> = []

    // MARK: Start

    /// Starts watching `SoundEngine.shared.alert`. Safe to call more than once.
    func start() {
        guard !started else { return }
        started = true
        if let session {
            session.delegate = self
            session.activate()
        }
        refreshNotificationStatus()
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: Self.notificationCategory, actions: [], intentIdentifiers: [], options: []),
        ])

        SoundEngine.shared.$alert
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.alertChanged($0) }
            .store(in: &cancellables)

        // While a sound is active, repeat it every few seconds so the watch knows it is still there.
        let timer = Timer(timeInterval: 4, repeats: true) { [weak self] _ in
            guard let self, self.currentID != nil else { return }
            self.send(force: true)
        }
        RunLoop.main.add(timer, forMode: .common)
        heartbeat = timer

        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshNotificationStatus()
        }
    }

    // MARK: Alert changes

    private func alertChanged(_ alert: SoundAlert?) {
        let payload = alert.map(Self.payload(for:)) ?? Self.clearPayload()
        let newSound = alert?.eventID != currentID
        current = payload
        currentID = alert?.eventID

        if alert == nil {
            removeDeliveredNotifications()
            send(force: true)
            return
        }
        // New sound: right away. Same sound with a new direction: at most once a second.
        send(force: newSound)
        if newSound, let alert { notifyIfWatchUnreachable(alert) }
    }

    private func send(force: Bool) {
        guard let session, session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        guard force || Date().timeIntervalSince(lastSent) >= 1 else { return }
        var payload = current
        payload["t"] = Date().timeIntervalSince1970
        lastSent = Date()
        try? session.updateApplicationContext(payload)
        if session.isReachable {
            session.sendMessage(payload, replyHandler: nil, errorHandler: nil)
        }
    }

    static func payload(for alert: SoundAlert) -> [String: Any] {
        var p: [String: Any] = [
            "v": 1,
            "state": "alert",
            "id": alert.eventID,
            "kind": alert.kind.rawValue,
            "title": alert.title,
            "symbol": alert.kind.symbol,
            "urgency": alert.urgency == .critical ? "critical" : "warning",
            "cabin": alert.kind.isInCabin,
            "where": alert.whereLine,
            "hint": alert.hint,
        ]
        if let bearing = alert.bearing, !alert.kind.isInCabin { p["bearing"] = bearing }
        return p
    }

    static func clearPayload() -> [String: Any] { ["v": 1, "state": "clear"] }

    // MARK: Notifications

    /// Asks for notification permission. Call after explaining why (see `WatchSetupSheet`).
    func requestNotificationPermission(completion: (() -> Void)? = nil) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.refreshNotificationStatus()
                completion?()
            }
        }
    }

    private func refreshNotificationStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            DispatchQueue.main.async { self.notificationStatus = settings.authorizationStatus }
        }
    }

    /// Posts a notification when the watch app cannot be reached directly. iOS shows it on the watch (with a tap on
    /// the wrist) only while the iPhone is locked; on an unlocked iPhone with HeadsUp open it is not shown at all,
    /// because the phone screen already shows the alert.
    private func notifyIfWatchUnreachable(_ alert: SoundAlert) {
        guard notificationStatus == .authorized || notificationStatus == .provisional || notificationStatus == .ephemeral else { return }
        if let session, session.activationState == .activated, session.isReachable { return }  // the watch app has it already
        guard !notifiedIDs.contains(alert.eventID) else { return }
        if let last = notifiedAt[alert.kind], Date().timeIntervalSince(last) < 20 { return }
        notifiedIDs.insert(alert.eventID)
        notifiedAt[alert.kind] = Date()

        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.subtitle = alert.whereLine
        content.body = alert.hint
        content.sound = .default
        content.categoryIdentifier = Self.notificationCategory
        content.threadIdentifier = "sounds"
        content.userInfo = Self.payload(for: alert)
        // Time-sensitive breaks through Focus modes such as Driving (if the user allows it for HeadsUp).
        // Warnings are "active": they appear, but do not break through Focus.
        content.interruptionLevel = alert.urgency == .critical ? .timeSensitive : .active
        content.relevanceScore = alert.urgency == .critical ? 1 : 0.5

        // One notification per sound kind: a newer one replaces the older one instead of piling up.
        let request = UNNotificationRequest(identifier: "sound-\(alert.kind.rawValue)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func removeDeliveredNotifications() {
        let ids = SoundKind.allCases.map { "sound-\($0.rawValue)" }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
        if notifiedIDs.count > 200 { notifiedIDs.removeAll() }
    }

    private func refreshState(_ session: WCSession) {
        let paired = session.isPaired, installed = session.isWatchAppInstalled
        DispatchQueue.main.async {
            self.isPaired = paired
            self.watchAppInstalled = installed
        }
    }
}

extension WatchBridge: WCSessionDelegate {
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        refreshState(session)
        DispatchQueue.main.async { self.send(force: true) }
    }

    func sessionWatchStateDidChange(_ session: WCSession) { refreshState(session) }

    func sessionReachabilityDidChange(_ session: WCSession) {
        // The watch app just came to the front: give it the current state right away.
        if session.isReachable { DispatchQueue.main.async { self.send(force: true) } }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        // The user switched to another watch. Activate again for the new one.
        session.activate()
    }

    /// The watch app asks for the current alert (`["poll": true]`) while it runs in the background.
    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        DispatchQueue.main.async {
            var payload = self.current
            payload["t"] = Date().timeIntervalSince1970
            replyHandler(payload)
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {}
}

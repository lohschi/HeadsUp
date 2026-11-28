import Foundation
import WatchConnectivity
import WatchKit

/// Receives alerts from the iPhone, plays their haptics and keeps the watch app running during a drive.
///
/// - Messages from the iPhone arrive while this app is reachable (`sendMessage`), and as application context.
/// - Every 2 s this app also asks the iPhone for the current alert (`poll`). Messages from the watch wake the iPhone
///   app, messages from the iPhone do not reliably reach a watch app in the background, so asking is more reliable.
/// - A drive session (`WKExtendedRuntimeSession`, type physical therapy, set in the target's Background Modes)
///   keeps the app running for up to an hour after the wrist goes down. It can only be started while the app is
///   in front, so it starts every time the app opens.
@MainActor
final class AlertReceiver: NSObject, ObservableObject {
    static let shared = AlertReceiver()

    @Published private(set) var alert: WatchAlert?
    @Published private(set) var phoneReachable = false
    @Published private(set) var lastContact: Date?
    @Published private(set) var driveSessionEnds: Date?
    @Published private(set) var driveSessionProblem: String?

    /// Alerts the driver acknowledged. Their haptics stop; the screen still shows them while they last.
    @Published private(set) var acknowledged: Set<Int> = []

    let haptics = HapticPlayer()
    private var session: WCSession? { WCSession.isSupported() ? WCSession.default : nil }
    private var driveSession: WKExtendedRuntimeSession?
    private var pollTimer: Timer?
    private var lastAlertMessage = Date.distantPast
    private var started = false

    /// Without news from the iPhone for this long, a shown alert is dropped and its haptics stop.
    nonisolated static let staleAfter = 12.0

    func start() {
        guard !started else { return }
        started = true
        if let session {
            session.delegate = self
            session.activate()
        }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    // MARK: State

    func acknowledge() {
        guard let alert else { return }
        acknowledged.insert(alert.id)
        haptics.stop()
    }

    private func apply(_ message: [String: Any]) {
        lastContact = Date()
        switch WatchAlert.decode(message) {
        case .invalid:
            return
        case .clear:
            lastAlertMessage = Date()
            if alert != nil { alert = nil }
            haptics.stop()
        case .alert(let next):
            lastAlertMessage = Date()
            if next != alert { alert = next }
            if acknowledged.contains(next.id) {
                haptics.stop()
            } else {
                haptics.play(next)  // does nothing if this alert is already playing
            }
        }
        if acknowledged.count > 100 { acknowledged = Set(acknowledged.suffix(20)) }
    }

    private func tick() {
        if alert != nil, Date().timeIntervalSince(lastAlertMessage) > Self.staleAfter {
            alert = nil
            haptics.stop()
        }
        poll()
    }

    /// Asks the iPhone for the current alert.
    func poll() {
        guard let session, session.activationState == .activated else { return }
        phoneReachable = session.isReachable
        guard session.isReachable else { return }
        session.sendMessage(["poll": true], replyHandler: { reply in
            Task { @MainActor in AlertReceiver.shared.apply(reply) }
        }, errorHandler: nil)
    }

    // MARK: Drive session

    /// Starts (or keeps) the drive session. Call when the app becomes active.
    func startDriveSession() {
        if let s = driveSession, s.state == .running || s.state == .scheduled { return }
        let s = WKExtendedRuntimeSession()
        s.delegate = self
        s.start()
        driveSession = s
    }

    func endDriveSession() {
        driveSession?.invalidate()
        driveSession = nil
        driveSessionEnds = nil
    }

    /// Waits until WatchConnectivity has handed over pending data, for the background refresh task.
    func drainPendingContent() async {
        start()
        for _ in 0..<25 {
            guard let session, session.activationState != .activated || session.hasContentPending else { return }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }
}

extension AlertReceiver: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let context = session.receivedApplicationContext
        let reachable = session.isReachable
        Task { @MainActor in
            self.phoneReachable = reachable
            if !context.isEmpty, let t = context["t"] as? Double, Date().timeIntervalSince1970 - t < Self.staleAfter {
                self.apply(context)
            }
            self.poll()
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.phoneReachable = reachable
            if reachable { self.poll() }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        Task { @MainActor in self.apply(message) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        // Context can arrive late (it is delivered when the system finds time). Ignore old states.
        guard let t = applicationContext["t"] as? Double, Date().timeIntervalSince1970 - t < Self.staleAfter else { return }
        Task { @MainActor in self.apply(applicationContext) }
    }
}

extension AlertReceiver: WKExtendedRuntimeSessionDelegate {
    nonisolated func extendedRuntimeSessionDidStart(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        let ends = extendedRuntimeSession.expirationDate
        Task { @MainActor in
            self.driveSessionEnds = ends
            self.driveSessionProblem = nil
        }
    }

    nonisolated func extendedRuntimeSessionWillExpire(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        // A gentle reminder: the watch stops listening for the iPhone in the background soon.
        Task { @MainActor in
            WKInterfaceDevice.current().play(.stop)
            self.driveSessionProblem = "Open HeadsUp to keep wrist alerts on"
        }
    }

    nonisolated func extendedRuntimeSession(_ extendedRuntimeSession: WKExtendedRuntimeSession,
                                            didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason, error: Error?) {
        let text: String?
        switch reason {
        case .none, .resignedFrontmost: text = nil
        case .expired: text = "Open HeadsUp to keep wrist alerts on"
        case .suppressedBySystem: text = "watchOS paused background alerts"
        case .sessionInProgress: text = nil
        case .error: text = error.map { "Background alerts off: \($0.localizedDescription)" } ?? "Background alerts off"
        @unknown default: text = nil
        }
        Task { @MainActor in
            self.driveSessionEnds = nil
            self.driveSessionProblem = text
            self.driveSession = nil
        }
    }
}

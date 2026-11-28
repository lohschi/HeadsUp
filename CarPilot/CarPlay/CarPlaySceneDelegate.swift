import CarPlay
import Combine
import UIKit

/// The CarPlay screen: the sound map as the base view of a map template, the most urgent sound as a CarPlay
/// navigation alert, and buttons to switch between the live microphone and the demo drive.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private var window: CPWindow?
    private var mapTemplate: CPMapTemplate?
    private var cancellables: Set<AnyCancellable> = []

    private var shownAlert: CPNavigationAlert?
    private var shownEventID: Int?
    private var shownTitle: String?
    /// Sounds the driver tapped "OK" on, so they don't pop up again.
    private var acknowledged: Set<Int> = []
    private var toldAboutMicrophone = false

    private let engine = SoundEngine.shared

    // MARK: Connect

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController,
                                  to window: CPWindow) {
        self.interfaceController = interfaceController
        self.window = window
        window.rootViewController = CarMapViewController(engine: engine)

        // Note: the iOS 26.4/26.5 simulators' CarPlay host crashes on every CPMapTemplate
        // ("-[CPSTemplateInstance vehicleSupportsDestinationSharing]: unrecognized selector"), and the iOS 27
        // simulators never show the CarPlay window. Test CarPlay on an iOS 18 simulator or a real car. See README.
        let template = CPMapTemplate()
        template.mapDelegate = self
        template.automaticallyHidesNavigationBar = false
        mapTemplate = template
        refreshButtons()
        interfaceController.setRootTemplate(template, animated: false, completion: nil)

        engine.start()
        engine.$alert
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.show($0) }
            .store(in: &cancellables)
        engine.$mode.combineLatest(engine.$listenerState)
            .receive(on: RunLoop.main)
            .sink { [weak self] mode, state in
                self?.refreshButtons(mode: mode)
                self?.explainMicrophone(mode: mode, state: state)
            }
            .store(in: &cancellables)
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController interfaceController: CPInterfaceController,
                                  from window: CPWindow) {
        cancellables.removeAll()
        shownAlert = nil
        shownEventID = nil
        mapTemplate = nil
        self.interfaceController = nil
        self.window = nil
    }

    // MARK: Buttons

    private func refreshButtons(mode: SoundEngine.Mode? = nil) {
        guard let mapTemplate else { return }
        let mode = mode ?? engine.mode
        let modeButton = CPBarButton(title: mode == .live ? "Live" : "Demo") { [weak self] _ in
            guard let self else { return }
            self.engine.mode = self.engine.mode == .live ? .demo : .live
        }
        let soundsButton = CPBarButton(title: "Test") { [weak self] _ in self?.showTestSounds() }
        mapTemplate.leadingNavigationBarButtons = [modeButton]
        mapTemplate.trailingNavigationBarButtons = [soundsButton]
    }

    /// A list to trigger single sounds, so CarPlay can be tried without a real siren.
    private func showTestSounds() {
        let items: [CPListItem] = SoundKind.allCases.map { kind in
            let item = CPListItem(text: kind.label, detailText: kind.urgency == .critical ? "Critical" : "Warning",
                                  image: Self.symbol(kind.symbol, color: Palette.color(for: kind.urgency)))
            item.handler = { [weak self] _, done in
                self?.engine.trigger(kind)
                done()
                self?.interfaceController?.popTemplate(animated: true, completion: nil)
            }
            return item
        }
        let replay = CPListItem(text: "Replay demo scene", detailText: "Train, people, then an ambulance from behind",
                                image: UIImage(systemName: "play.circle.fill"))
        replay.handler = { [weak self] _, done in
            self?.engine.replayScene()
            done()
            self?.interfaceController?.popTemplate(animated: true, completion: nil)
        }
        let list = CPListTemplate(title: "Test a sound", sections: [
            CPListSection(items: items, header: "Simulate one sound", sectionIndexTitle: nil),
            CPListSection(items: [replay]),
        ])
        interfaceController?.pushTemplate(list, animated: true, completion: nil)
    }

    // MARK: Alerts

    /// Shows the most urgent sound as a navigation alert and keeps its direction up to date.
    private func show(_ alert: SoundAlert?) {
        guard let mapTemplate else { return }
        guard let alert else {
            if shownAlert != nil { mapTemplate.dismissNavigationAlert(animated: true) { _ in } }
            return
        }
        let titles = alert.titleVariants
        let subtitles = ["\(alert.detailLine). \(alert.hint)", alert.hint]

        if let current = shownAlert, shownEventID == alert.eventID {
            if titles.first != shownTitle {
                current.updateTitleVariants(titles, subtitleVariants: subtitles)
                shownTitle = titles.first
            }
            return
        }
        guard !acknowledged.contains(alert.eventID) else { return }

        let eventID = alert.eventID
        let ok = CPAlertAction(title: "OK", style: .default) { [weak self] _ in
            self?.acknowledged.insert(eventID)
            self?.mapTemplate?.dismissNavigationAlert(animated: true) { _ in }
        }
        let next = CPNavigationAlert(titleVariants: titles, subtitleVariants: subtitles,
                                     image: Self.symbol(alert.kind.symbol, color: Palette.color(for: alert.urgency), size: 40),
                                     primaryAction: ok, secondaryAction: nil,
                                     // Critical sounds stay until they are gone; warnings fade on their own.
                                     duration: alert.urgency == .critical ? 0 : 8)
        let present = { [weak self] in
            guard let self, let mapTemplate = self.mapTemplate else { return }
            mapTemplate.present(navigationAlert: next, animated: true)
            self.shownAlert = next
            self.shownEventID = eventID
            self.shownTitle = titles.first
        }
        if shownAlert != nil {
            mapTemplate.dismissNavigationAlert(animated: false) { _ in DispatchQueue.main.async(execute: present) }
        } else {
            present()
        }
    }

    /// The microphone prompt can only be answered on the iPhone.
    private func explainMicrophone(mode: SoundEngine.Mode, state: SoundEngine.ListenerState) {
        guard mode == .live, !toldAboutMicrophone, let interfaceController else { return }
        let message: String
        switch state {
        case .needsPermission: message = "Allow microphone access on your iPhone so HeadsUp can hear sounds around you."
        case .denied: message = "Microphone access is off. Turn it on for HeadsUp in Settings on your iPhone, or switch to Demo."
        default: return
        }
        toldAboutMicrophone = true
        let alert = CPAlertTemplate(titleVariants: [message], actions: [
            CPAlertAction(title: "OK", style: .default) { _ in interfaceController.dismissTemplate(animated: true, completion: nil) },
        ])
        interfaceController.presentTemplate(alert, animated: true, completion: nil)
    }

    private static func symbol(_ name: String, color: UIColor, size: CGFloat = 24) -> UIImage? {
        let config = UIImage.SymbolConfiguration(pointSize: size, weight: .bold)
        return (UIImage(systemName: name, withConfiguration: config) ?? UIImage(systemName: "waveform", withConfiguration: config))?
            .withTintColor(color, renderingMode: .alwaysOriginal)
    }
}

extension CarPlaySceneDelegate: CPMapTemplateDelegate {
    func mapTemplate(_ mapTemplate: CPMapTemplate, didDismiss navigationAlert: CPNavigationAlert, dismissalContext: CPNavigationAlert.DismissalContext) {
        guard navigationAlert === shownAlert else { return }
        // A warning that faded out should not come straight back for the same sound.
        if dismissalContext == .timeout, let id = shownEventID { acknowledged.insert(id) }
        shownAlert = nil
        shownEventID = nil
        shownTitle = nil
    }
}

/// Root view controller of the CarPlay window. CarPlay sets its safe area around the template's buttons.
final class CarMapViewController: UIViewController {
    private let engine: SoundEngine
    init(engine: SoundEngine) {
        self.engine = engine
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let map = SoundMapView(engine: engine)
        // The CarPlay screen is wide and short: look a little further ahead.
        map.cameraDistance = 460
        map.lookAhead = 45
        view = map
    }
}

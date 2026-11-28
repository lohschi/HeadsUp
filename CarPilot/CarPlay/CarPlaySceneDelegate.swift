import CarPlay
import Combine
import UIKit

/// The CarPlay screen: the sound map as the base view of a map template, and buttons to switch between the live
/// microphone, the demo drive, the recorded drive and Mirror (another iPhone's scene, see SceneRelay).
/// `CarPlayPreview/` shows the same map in a CarPlay-sized frame on a plain simulator, because the CarPlay simulator
/// doesn't work on the current runtimes.
///
/// There are deliberately no pop-up alerts for sounds. While driving, the map has to show at a glance where a sound
/// is: the bubble sits where the sound comes from and the screen edge facing it glows. A banner to read and tap away
/// would take the driver's eyes off the road for longer and covers part of the map.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private var window: CPWindow?
    private var mapTemplate: CPMapTemplate?
    private var cancellables: Set<AnyCancellable> = []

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
        template.automaticallyHidesNavigationBar = false
        mapTemplate = template
        refreshButtons()
        interfaceController.setRootTemplate(template, animated: false, completion: nil)

        engine.start()
        engine.$mode.combineLatest(engine.$listenerState)
            .receive(on: RunLoop.main)
            .sink { [weak self] mode, state in
                self?.refreshButtons(mode: mode)
                self?.explainMicrophone(mode: mode, state: state)
            }
            .store(in: &cancellables)
        // Developer tools switched on or off on the iPhone: show or hide the buttons.
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .map { _ in DevTools.isOn }
            .removeDuplicates()
            .sink { [weak self] _ in self?.refreshButtons() }
            .store(in: &cancellables)
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController interfaceController: CPInterfaceController,
                                  from window: CPWindow) {
        cancellables.removeAll()
        mapTemplate = nil
        self.interfaceController = nil
        self.window = nil
    }

    // MARK: Buttons

    /// Only with developer tools on (DevTools.swift): someone using HeadsUp sees just the map.
    private func refreshButtons(mode: SoundEngine.Mode? = nil) {
        guard let mapTemplate else { return }
        guard DevTools.isOn else {
            mapTemplate.leadingNavigationBarButtons = []
            mapTemplate.trailingNavigationBarButtons = []
            return
        }
        let mode = mode ?? engine.mode
        let modeButton = CPBarButton(title: mode.carPlayTitle) { [weak self] _ in
            guard let self else { return }
            self.engine.mode = self.engine.mode.next
        }
        let soundsButton = CPBarButton(title: "Test") { [weak self] _ in self?.showTestSounds() }
        mapTemplate.leadingNavigationBarButtons = [modeButton]
        mapTemplate.trailingNavigationBarButtons = [soundsButton]
    }

    /// A list to trigger single sounds, so CarPlay can be tried without a real siren.
    private func showTestSounds() {
        let items: [CPListItem] = SoundKind.allCases.map { kind in
            let item = CPListItem(text: kind.label, detailText: kind.urgency == .critical ? "Critical" : "Warning",
                                  image: Self.symbol(kind.symbol, color: Palette.color(for: kind)))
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

    // MARK: Setup messages

    /// The microphone prompt can only be answered on the iPhone. This one-time message is the only pop-up left: without
    /// it, CarPlay would just stay silent.
    private func explainMicrophone(mode: SoundEngine.Mode, state: SoundEngine.ListenerState) {
        guard mode == .live, !toldAboutMicrophone, let interfaceController else { return }
        let message: String
        switch state {
        case .needsPermission: message = "Allow microphone access on your iPhone so HeadsUp can hear sounds around you."
        case .denied: message = "Microphone access is off. Turn it on for HeadsUp in Settings on your iPhone."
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

extension SoundEngine.Mode {
    /// The one word on the CarPlay mode button (and in the CarPlay preview).
    var carPlayTitle: String {
        switch self {
        case .live: return "Live"
        case .demo: return "Demo"
        case .replay: return "Recorded"
        case .mirror: return "Mirror"
        }
    }

    /// The mode button cycles Live → Demo → Recorded drive → Mirror → Live.
    var next: SoundEngine.Mode {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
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
        map.showsWords = true  // a one-word label next to each icon: CarPlay has no alert panel
        map.lookAhead = 45
        view = map
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // CarPlay's window doesn't reliably call viewDidAppear, so start the splash as soon as the map view exists.
        UIKitLaunchSplash.show(over: self)  // like any app opening on CarPlay
    }
}

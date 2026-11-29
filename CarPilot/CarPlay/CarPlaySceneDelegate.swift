import CarPlay
import Combine
import UIKit

/// The CarPlay screen: the sound map as the base view of a map template. The navigation bar hides while the map is
/// idle and comes down on a tap, with one button: Recent (the sounds heard on this drive). There are no demo controls: the source (live microphone, demo drive, recorded drive,
/// Mirror) is set only by launch arguments or the stored setting, never on the car's screen, like in the real product.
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
        template.automaticallyHidesNavigationBar = true  // a clear map; a tap brings the bar down
        mapTemplate = template
        showButtonsLater()
        interfaceController.setRootTemplate(template, animated: false, completion: nil)

        engine.start()
        engine.restartReplay()  // recorded drive only: begin again when HeadsUp opens on CarPlay
        RecentSounds.shared.start()
        engine.$mode.combineLatest(engine.$listenerState)
            .receive(on: RunLoop.main)
            .sink { [weak self] mode, state in self?.explainMicrophone(mode: mode, state: state) }
            .store(in: &cancellables)
    }

    /// Recorded drive: begin again when HeadsUp comes to the front on CarPlay. CarPlay often connects the scene in the
    /// background right when the app launches, so a tap on the icon later only brings it forward.
    func sceneDidBecomeActive(_ scene: UIScene) {
        engine.restartReplay()
        showButtonsLater()
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController interfaceController: CPInterfaceController,
                                  from window: CPWindow) {
        cancellables.removeAll()
        mapTemplate = nil
        self.interfaceController = nil
        self.window = nil
    }

    // MARK: Buttons

    private var buttonsToken = 0

    /// The button only a few seconds after the map comes to the front: with a button, CarPlay shows the bar (and its
    /// focus highlight) as the map opens; without one, the map opens clean, and a tap later brings the bar down.
    private func showButtonsLater() {
        mapTemplate?.trailingNavigationBarButtons = []
        buttonsToken += 1
        let token = buttonsToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.buttonsToken == token else { return }
            self.refreshButtons()
        }
    }

    private func refreshButtons() {
        guard let mapTemplate else { return }
        let recent = CPBarButton(title: "Recent") { [weak self] _ in self?.showRecent() }
        mapTemplate.trailingNavigationBarButtons = [recent]
    }

    /// The sounds heard on this drive, newest first.
    private func showRecent() {
        let now = Date()
        // CarPlay refuses lists longer than its limit (often 12 rows while driving).
        let items: [CPListItem] = RecentSounds.shared.entries.prefix(CPListTemplate.maximumItemCount).map { entry in
            CPListItem(text: entry.title, detailText: "\(entry.place) · \(RecentSounds.ago(entry.time, now: now))",
                       image: Self.symbol(entry.symbol, color: entry.color))
        }
        let list = CPListTemplate(title: "Recent sounds", sections: [CPListSection(items: items)])
        list.emptyViewTitleVariants = ["No sounds yet"]
        list.emptyViewSubtitleVariants = ["Sounds and words HeadsUp notices on this drive show up here."]
        interfaceController?.pushTemplate(list, animated: true) { _, error in
            if let error { print("[CarPlay] Recent list not shown: \(error.localizedDescription)") }
        }
    }

    private static func symbol(_ name: String, color: UIColor, size: CGFloat = 24) -> UIImage? {
        let config = UIImage.SymbolConfiguration(pointSize: size, weight: .bold)
        return (UIImage(systemName: name, withConfiguration: config) ?? UIImage(systemName: "waveform", withConfiguration: config))?
            .withTintColor(color, renderingMode: .alwaysOriginal)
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

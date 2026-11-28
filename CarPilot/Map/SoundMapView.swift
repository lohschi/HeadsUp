import MapKit
import UIKit

/// A tilted navigation map that follows the car, with the sounds drawn where they come from.
/// Used as the CarPlay base view and on the iPhone screen.
final class SoundMapView: UIView {
    let mapView = MKMapView()
    private let overlay = SoundOverlayView()
    private let engine: SoundEngine
    private var displayLink: CADisplayLink?
    private var cameraRevision = -1

    /// Camera behind and above the car. The camera looks at a spot ahead of the car, so the car sits low on screen.
    var cameraDistance: CLLocationDistance = 520
    var cameraPitch: CGFloat = 55
    var lookAhead: Double = 55
    /// Whether this screen may draw the radar around the car (on top of the map) instead of the edge cards.
    var allowsRings = true
    var showsRings: Bool { allowsRings && DisplaySettings.ringView }
    private var lastRings: Bool?
    /// Extra room kept free of bubbles, for controls drawn on top of the map (the iPhone's top bar).
    var contentInsets: UIEdgeInsets = .zero {
        didSet { overlay.contentInsets = contentInsets }
    }
    /// Show one word next to each sound icon (CarPlay, where there is no alert panel with text).
    var showsWords = false {
        didSet { overlay.showsWords = showsWords }
    }

    init(engine: SoundEngine) {
        self.engine = engine
        super.init(frame: .zero)
        backgroundColor = Palette.bg

        mapView.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        mapView.pointOfInterestFilter = .excludingAll
        mapView.showsCompass = false
        mapView.showsScale = false
        mapView.showsBuildings = false  // 3D buildings and trees hide the sounds at this tilt
        mapView.showsUserLocation = false
        mapView.isUserInteractionEnabled = false
        mapView.isPitchEnabled = true
        addSubview(mapView)

        overlay.engine = engine
        overlay.host = self
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        overlay.isUserInteractionEnabled = false
        overlay.contentMode = .redraw
        addSubview(overlay)

        accessibilityLabel = "Map around the car with detected sounds shown where they come from"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        mapView.frame = bounds
        overlay.frame = bounds
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        overlay.setNeedsDisplay()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            guard displayLink == nil else { return }
            updateCamera(animated: false)
            let link = CADisplayLink(target: WeakTarget(self), selector: #selector(WeakTarget.step))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    fileprivate func step() {
        // With the radar, the car sits in the middle of the screen so the rings fit around it.
        let rings = showsRings
        if rings != lastRings { lastRings = rings; updateCamera(animated: true) }
        if engine.location.revision != cameraRevision { updateCamera(animated: cameraRevision >= 0) }
        overlay.setNeedsDisplay()
    }

    private func updateCamera(animated: Bool) {
        cameraRevision = engine.location.revision
        let center = coordinate(forRelative: [0, showsRings ? 0 : lookAhead])
        let camera = MKMapCamera(lookingAtCenter: center, fromDistance: cameraDistance, pitch: cameraPitch, heading: engine.location.heading)
        // Glide between nearby positions, but jump on big moves (replay fast-forward or looping, a first GPS fix far away),
        // so the camera doesn't fly across the city while the car is drawn somewhere else.
        let current = mapView.camera.centerCoordinate
        let jump = MKMapPoint(current).distance(to: MKMapPoint(center)) > 40  // GPS moves < 40 m per update even on the motorway
        mapView.setCamera(camera, animated: animated && !jump)
    }

    // MARK: Projection

    /// Converts metres relative to the car (x right, y forward) to a map coordinate.
    func coordinate(forRelative p: SIMD2<Double>) -> CLLocationCoordinate2D {
        let car = engine.location.coordinate
        let h = engine.location.heading * .pi / 180
        let north = p.y * cos(h) - p.x * sin(h)
        let east = p.y * sin(h) + p.x * cos(h)
        let metersPerDegree = 111_320.0
        return CLLocationCoordinate2D(latitude: car.latitude + north / metersPerDegree,
                                      longitude: car.longitude + east / (metersPerDegree * cos(car.latitude * .pi / 180)))
    }

    /// Screen point for a position relative to the car, in the overlay's coordinates.
    func point(forRelative p: SIMD2<Double>) -> CGPoint {
        mapView.convert(coordinate(forRelative: p), toPointTo: overlay)
    }

    var carPoint: CGPoint { point(forRelative: [0, 0]) }
}

/// CADisplayLink holds its target strongly; this breaks the cycle.
private final class WeakTarget: NSObject {
    weak var view: SoundMapView?
    init(_ view: SoundMapView) { self.view = view }
    @objc func step() { view?.step() }
}

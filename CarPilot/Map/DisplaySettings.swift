import UIKit

/// Display options for older drivers and anyone who wants a calmer, easier-to-read screen.
/// Stored in UserDefaults so the iPhone (@AppStorage) and the map drawing (read every frame) share them.
enum DisplaySettings {
    static let largerBubblesKey = "display.largerBubbles"
    static let highContrastKey = "display.highContrast"
    static let onboardingDoneKey = "onboarding.done"
    static let ringViewKey = "display.ringView"

    /// Radar around the car on top of the map, instead of the edge cards (on unless switched off).
    static var ringView: Bool { UserDefaults.standard.object(forKey: ringViewKey) as? Bool ?? true }

    /// Bigger sound bubbles on the map.
    static var largerBubbles: Bool { UserDefaults.standard.bool(forKey: largerBubblesKey) }
    /// Stronger outlines and darker or brighter text. Also on when the system's Increase Contrast is on.
    static var highContrast: Bool { UserDefaults.standard.bool(forKey: highContrastKey) }

    static var bubbleScale: CGFloat { largerBubbles ? 1.35 : 1 }

    static func highContrast(for traits: UITraitCollection) -> Bool {
        highContrast || traits.accessibilityContrast == .high
    }
}

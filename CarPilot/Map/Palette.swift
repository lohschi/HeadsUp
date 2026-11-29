import SwiftUI
import UIKit

/// Colours from the prototype. Dark for night driving, light for daytime; CarPlay switches with the car.
enum Palette {
    /// `hcDark`/`hcLight` are used when high contrast is on (the app setting or the system's Increase Contrast).
    private static func dyn(_ dark: UInt32, _ light: UInt32, hcDark: UInt32? = nil, hcLight: UInt32? = nil) -> UIColor {
        UIColor { t in
            let hc = DisplaySettings.highContrast(for: t)
            if t.userInterfaceStyle == .light { return UIColor(hex: hc ? hcLight ?? light : light) }
            return UIColor(hex: hc ? hcDark ?? dark : dark)
        }
    }

    static let bg = dyn(0x070A0D, 0xE7ECEF, hcDark: 0x000000, hcLight: 0xD5DDE2)
    static let panel = dyn(0x0F151A, 0xF8FAFB)
    static let panel2 = dyn(0x151D24, 0xEDF1F4)
    static let line = dyn(0x222E37, 0xCBD5DC, hcDark: 0x6A7C89, hcLight: 0x6F7F8A)
    static let fg = dyn(0xEEF3F6, 0x0E151A)
    static let muted = dyn(0x8193A0, 0x52626C, hcDark: 0xC3CFD7, hcLight: 0x26323A)
    /// The logo's red (Pitch/deck/media/logo: #FF5252); a darker red on white so it stays readable.
    static let accent = dyn(0xFF5252, 0xD42A2A)
    static let crit = dyn(0xFF5252, 0xD42A2A, hcDark: 0xFF6B6B, hcLight: 0xB01515)
    static let crit2 = dyn(0x4F7DFF, 0x2753D8)
    static let warn = dyn(0xFFB224, 0xB86E00, hcLight: 0x8A4F00)
    static let ok = dyn(0x4FD18B, 0x1D8F4E)
    static let route = dyn(0x3D8BFF, 0x2F7CF6)
    static let bubble = dyn(0x1B232A, 0xFFFFFF)

    static func color(for urgency: Urgency) -> UIColor { urgency == .critical ? crit : warn }

    // MARK: Sound colours by severity
    // Vibrant, so they read at a glance: red is the most serious, then orange, then yellow. Sirens alternate red and
    // blue. Violet is for sounds from your own car. Daylight variants are a little deeper so they hold up on a light map.
    static let danger = dyn(0xFF3B30, 0xE5201A)
    static let sirenBlue = dyn(0x2F7BFF, 0x1B5FE6)
    static let warning = dyn(0xFF8A00, 0xEA6A00)
    static let notice = dyn(0xFFD60A, 0xD9A800)
    static let cabin = dyn(0xBF5AF2, 0x9B3BD6)

    static func color(for kind: SoundKind) -> UIColor {
        if kind.isInCabin { return cabin }
        switch kind {
        case .siren, .screech, .train, .help: return danger
        case .horn, .shout: return warning
        default: return notice  // reversing vehicle, bicycle bell, people
        }
    }

    /// Icon and text colour on top of `color(for:)`: dark on orange and yellow, white on red, blue and violet.
    static func ink(for kind: SoundKind) -> UIColor {
        let c = color(for: kind)
        return c === warning || c === notice ? UIColor(hex: 0x111111) : .white
    }
    /// Text and icon colour on top of `color(for:)`.
    static func ink(for urgency: Urgency) -> UIColor { urgency == .critical ? .white : UIColor(hex: 0x111111) }
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

enum Fonts {
    /// Condensed, like the prototype's Barlow Condensed.
    static func display(_ size: CGFloat) -> UIFont { .systemFont(ofSize: size, weight: .bold, width: .condensed) }
    static func mono(_ size: CGFloat) -> UIFont { .monospacedSystemFont(ofSize: size, weight: .medium) }
}

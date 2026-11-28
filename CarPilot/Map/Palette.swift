import SwiftUI
import UIKit

/// Colours from the prototype. Dark for night driving, light for daytime; CarPlay switches with the car.
enum Palette {
    private static func dyn(_ dark: UInt32, _ light: UInt32) -> UIColor {
        UIColor { $0.userInterfaceStyle == .light ? UIColor(hex: light) : UIColor(hex: dark) }
    }

    static let bg = dyn(0x070A0D, 0xE7ECEF)
    static let panel = dyn(0x0F151A, 0xF8FAFB)
    static let panel2 = dyn(0x151D24, 0xEDF1F4)
    static let line = dyn(0x222E37, 0xCBD5DC)
    static let fg = dyn(0xEEF3F6, 0x0E151A)
    static let muted = dyn(0x8193A0, 0x52626C)
    static let accent = dyn(0x3FD8C6, 0x0B8F83)
    static let crit = dyn(0xFF5252, 0xD42A2A)
    static let crit2 = dyn(0x4F7DFF, 0x2753D8)
    static let warn = dyn(0xFFB224, 0xB86E00)
    static let ok = dyn(0x4FD18B, 0x1D8F4E)
    static let route = dyn(0x3D8BFF, 0x2F7CF6)
    static let bubble = dyn(0x1B232A, 0xFFFFFF)

    static func color(for urgency: Urgency) -> UIColor { urgency == .critical ? crit : warn }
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

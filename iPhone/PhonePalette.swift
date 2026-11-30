import SwiftUI
import UIKit

enum PhonePalette {
    // The dark values are the phone's own (see `PhoneDS.Palette`).
    static let background = adaptive(light: 0xF4F4F6, dark: 0x0A0A0B)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x161617)
    static let accent = adaptive(light: 0x9E3813, dark: 0xFF9A6F)
    static let actionFill = adaptive(light: 0x9E3813, dark: 0xA23D18)
    static let accentSurface = adaptive(light: 0xFDECE3, dark: 0x2B1A11)

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: Double((hex >> 16) & 0xFF) / 255,
                green: Double((hex >> 8) & 0xFF) / 255,
                blue: Double(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}

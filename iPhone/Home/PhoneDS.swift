import OboloCore
import SwiftUI
import UIKit

/// The design system's dark tokens on iPhone, mirrored from the Mac's `DS`
/// (`App/DesignSystem/Instrument.swift`), which is AppKit-bound. Category colours are
/// shared outright through `CategoryHue.hex` in OboloCore.
///
/// Home is dark-only for now: the light theme is out of scope for this pass.
enum PhoneDS {
    enum Palette {
        // TEMPORARY: three sets under comparison (`PhoneBackground`).
        @MainActor static var bg000: Color { Color(hex: PhoneBackground.tokens.bg000) }
        @MainActor static var bg100: Color { Color(hex: PhoneBackground.tokens.bg100) }
        @MainActor static var bg200: Color { Color(hex: PhoneBackground.tokens.bg200) }
        @MainActor static var bg300: Color { Color(hex: PhoneBackground.tokens.bg300) }
        @MainActor static var bg400: Color { Color(hex: PhoneBackground.tokens.bg400) }
        @MainActor static var line: Color { Color(hex: PhoneBackground.tokens.line) }
        static let lineStrong = Color(hex: 0x6B6B70)
        static let ink = Color(hex: 0xF2F2F0)
        static let inkMuted = Color(hex: 0x9A9A9F)
        static let inkDisabled = Color(hex: 0x5C5C60)
        static let accent = Color(hex: 0xF2703A)
        static let accentInk = Color(hex: 0x150A05)
        static let accentTint = Color(hex: 0x2B1A11)
        static let positive = Color(hex: 0x4ADE80)
        static let warning = Color(hex: 0xF5C542)
        static let danger = Color(hex: 0xFF6B5E)
        /// A yearly charge's mark, as on the Mac.
        static let cycleYearly = Color(hex: 0xF5C542)
        /// The cube's floor grid.
        static let floorGrid = Color(hex: 0x303033)
    }

    static func category(_ hue: CategoryHue) -> Color { Color(hex: hue.hex) }

    // MARK: Type

    /// Geist and Geist Mono, bundled from `App/Resources/Fonts` and listed in
    /// `UIAppFonts`. A missing face falls back to the system font at the same size.
    enum Face: String {
        case sans = "Geist-Regular"
        case sansMedium = "Geist-Medium"
        case mono = "GeistMono-Regular"
        case monoMedium = "GeistMono-Medium"
    }

    static func font(_ face: Face, _ size: CGFloat) -> Font {
        .custom(face.rawValue, fixedSize: size)
    }
}

extension Color {
    /// An sRGB colour from a 0xRRGGBB literal.
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

extension View {
    /// Mono 12 pt, uppercase, tracked .08em: the design's label style.
    func phoneLabel(size: CGFloat = 12, color: Color = PhoneDS.Palette.inkMuted) -> some View {
        font(PhoneDS.font(.monoMedium, size))
            .tracking(size * 0.08)
            .textCase(.uppercase)
            .foregroundStyle(color)
    }
}

// MARK: - Haptics

/// The rail's haptics, as `PhoneRailSpec` lists them.
@MainActor
final class RailHaptics {
    private let medium = UIImpactFeedbackGenerator(style: .medium)
    private let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private let selection = UISelectionFeedbackGenerator()

    func prepare() {
        medium.prepare()
        selection.prepare()
        rigid.prepare()
    }

    /// Touch down: the first lock.
    func lock() { medium.impactOccurred() }

    /// Another tick in the same category.
    func tick() { selection.selectionChanged() }

    /// Into another category: 0.5–1.0 by the category's share of the total.
    func cross(share: Double) { medium.impactOccurred(intensity: 0.5 + 0.5 * min(1, max(0, share))) }

    /// Past either end, once per overshoot.
    func edge() { rigid.impactOccurred(intensity: 0.5) }
}

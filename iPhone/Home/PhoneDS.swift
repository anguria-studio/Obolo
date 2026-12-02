import OboloCore
import SwiftUI
import UIKit

/// The design system's tokens on iPhone, mirrored from the Mac's `DS`
/// (`App/DesignSystem/Instrument.swift`), which is AppKit-bound. Category colours are
/// shared outright through `CategoryHue.hex` in OboloCore.
enum PhoneDS {
    /// `PhoneTokens`, each in the theme it is drawn in.
    enum Palette {
        static let bg000 = Color(PhoneTokens.bg000)
        static let bg100 = Color(PhoneTokens.bg100)
        static let bg200 = Color(PhoneTokens.bg200)
        static let bg300 = Color(PhoneTokens.bg300)
        static let bg400 = Color(PhoneTokens.bg400)
        static let line = Color(PhoneTokens.line)
        static let lineStrong = Color(PhoneTokens.lineStrong)
        static let ink = Color(PhoneTokens.ink)
        static let inkMuted = Color(PhoneTokens.inkMuted)
        static let inkDisabled = Color(PhoneTokens.inkDisabled)
        static let accent = Color(PhoneTokens.accent)
        static let accentInk = Color(PhoneTokens.accentInk)
        static let accentTint = Color(PhoneTokens.accentTint)
        static let positive = Color(PhoneTokens.positive)
        static let warning = Color(PhoneTokens.warning)
        static let danger = Color(PhoneTokens.danger)
        static let cycleYearly = Color(PhoneTokens.cycleYearly)
        static let letterWhite = Color(PhoneTokens.letterWhite)
        static let letterOnWhite = Color(PhoneTokens.letterOnWhite)
        static let segmentTrack = Color(PhoneTokens.segmentTrack)
        static let segmentTrackEdge = Color(PhoneTokens.segmentTrackEdge)
        static let segmentOn = Color(PhoneTokens.segmentOn)
        static let segmentOnEdge = Color(PhoneTokens.segmentOnEdge)
        static let segmentShadow = Color(PhoneTokens.segmentShadow)
        static let grab = Color(PhoneTokens.grab)
        static let sheetEdge = Color(PhoneTokens.sheetEdge)
        static let scrim = Color(PhoneTokens.scrim)
        static let panelShadow = Color(PhoneTokens.panelShadow)
        static let retry = Color(PhoneTokens.retry)
        static let floorGrid = Color(PhoneTokens.floorGrid)
        static let attentionEdge = Color(PhoneTokens.attentionEdge)
        static let monthToCome = Color(PhoneTokens.monthToCome)
        static let monthToComeEdge = Color(PhoneTokens.monthToComeEdge)
        static let paidTop = Color(PhoneTokens.paidTop)
        static let paidLeft = Color(PhoneTokens.paidLeft)
        static let paidRight = Color(PhoneTokens.paidRight)
        static let paidEdge = Color(PhoneTokens.paidEdge)
        static let litTop = Color(PhoneTokens.litTop)
        static let litLeft = Color(PhoneTokens.litLeft)
        static let litRight = Color(PhoneTokens.litRight)
        static let litEdge = Color(PhoneTokens.litEdge)
        static let nextTop = Color(PhoneTokens.nextTop)
        static let nextLeft = Color(PhoneTokens.nextLeft)
        static let nextRight = Color(PhoneTokens.nextRight)
        static let nextEdge = Color(PhoneTokens.nextEdge)
        static let stripe = Color(PhoneTokens.stripe)
        static let toComeEdge = Color(PhoneTokens.toComeEdge)
        static let floorTile = Color(PhoneTokens.floorTile)
        static let frameEdge = Color(PhoneTokens.frameEdge)
        static let historyLabel = Color(PhoneTokens.historyLabel)
        static let paidSwatch = Color(PhoneTokens.paidSwatch)
    }

    static func category(_ hue: CategoryHue) -> Color { Color(hex: hue.hex) }

    /// A letter icon's colour, as the Mac maps them.
    static func letter(_ color: LetterColor) -> Color { color.hue.map(category) ?? Palette.letterWhite }

    /// The letter on it.
    static func letterInk(_ color: LetterColor) -> Color { color.hue == nil ? Palette.letterOnWhite : Palette.accentInk }

    // MARK: Type

    /// Geist and Geist Mono, bundled from `App/Resources/Fonts` and listed in
    /// `UIAppFonts`. A missing face falls back to the system font at the same size.
    /// Sizes are the design's at the default text size, and follow Larger Text from there
    /// (`PhoneTextScale`).
    enum Face: String {
        case sans = "Geist-Regular"
        case sansMedium = "Geist-Medium"
        case mono = "GeistMono-Regular"
        case monoMedium = "GeistMono-Medium"
    }

    static func font(_ face: Face, _ size: CGFloat) -> Font {
        .custom(face.rawValue, size: size, relativeTo: PhoneTextScale.style(for: size))
    }
}

extension Color {
    /// The token's value in whichever theme it is drawn.
    init(_ token: PhoneToken) {
        self.init(uiColor: UIColor { traits in
            let isLight = traits.userInterfaceStyle == .light
            let hex = isLight ? token.light : token.dark
            return UIColor(
                red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255,
                alpha: isLight ? token.lightAlpha : token.darkAlpha
            )
        })
    }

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
    /// Mono 12 pt, uppercase, tracked .08em: the design's label style. It grows with Larger
    /// Text up to `PhoneTextScale.labelCap`.
    func phoneLabel(size: CGFloat = 12, color: Color = PhoneDS.Palette.inkMuted) -> some View {
        modifier(PhoneLabel(size: size))
            .foregroundStyle(color)
            .dynamicTypeSize(...PhoneTextScale.labelCap)
    }

    /// An SF Symbol beside text, `size` pt at the default text size, growing with the text.
    func phoneSymbol(_ size: CGFloat, weight: Font.Weight = .regular) -> some View {
        modifier(PhoneSymbol(size: size, weight: weight))
    }
}

private struct PhoneLabel: ViewModifier {
    let size: CGFloat
    /// .08em of the size the text is drawn at.
    @ScaledMetric private var tracking: CGFloat

    init(size: CGFloat) {
        self.size = size
        _tracking = ScaledMetric(wrappedValue: size * 0.08, relativeTo: PhoneTextScale.style(for: size))
    }

    func body(content: Content) -> some View {
        content
            .font(PhoneDS.font(.monoMedium, size))
            .tracking(tracking)
            .textCase(.uppercase)
    }
}

private struct PhoneSymbol: ViewModifier {
    let weight: Font.Weight
    @ScaledMetric private var size: CGFloat

    init(size: CGFloat, weight: Font.Weight) {
        self.weight = weight
        _size = ScaledMetric(wrappedValue: size, relativeTo: PhoneTextScale.style(for: size))
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight))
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

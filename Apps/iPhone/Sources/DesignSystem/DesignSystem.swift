import OboloCore
import SwiftUI
import UIKit

/// The design system's tokens on iPhone, mirrored from the Mac's `DS`
/// (`Apps/Mac/Sources/DesignSystem/Instrument.swift`), which is AppKit-bound. Category colours are
/// shared outright through `CategoryHue.hex` in OboloCore.
enum DesignSystem {
    /// `ColorTokens`, each in the theme it is drawn in.
    enum Palette {
        static let bg000 = Color(ColorTokens.bg000)
        static let bg100 = Color(ColorTokens.bg100)
        static let bg200 = Color(ColorTokens.bg200)
        static let bg300 = Color(ColorTokens.bg300)
        static let bg400 = Color(ColorTokens.bg400)
        static let line = Color(ColorTokens.line)
        static let lineStrong = Color(ColorTokens.lineStrong)
        static let ink = Color(ColorTokens.ink)
        static let inkMuted = Color(ColorTokens.inkMuted)
        static let inkDisabled = Color(ColorTokens.inkDisabled)
        static let accent = Color(ColorTokens.accent)
        static let accentInk = Color(ColorTokens.accentInk)
        static let accentTint = Color(ColorTokens.accentTint)
        static let positive = Color(ColorTokens.positive)
        static let warning = Color(ColorTokens.warning)
        static let danger = Color(ColorTokens.danger)
        static let dangerInk = Color(ColorTokens.dangerInk)
        static let cycleYearly = Color(ColorTokens.cycleYearly)
        static let letterWhite = Color(ColorTokens.letterWhite)
        static let letterOnWhite = Color(ColorTokens.letterOnWhite)
        static let segmentTrack = Color(ColorTokens.segmentTrack)
        static let segmentTrackEdge = Color(ColorTokens.segmentTrackEdge)
        static let segmentOn = Color(ColorTokens.segmentOn)
        static let segmentOnEdge = Color(ColorTokens.segmentOnEdge)
        static let segmentShadow = Color(ColorTokens.segmentShadow)
        static let grab = Color(ColorTokens.grab)
        static let sheetEdge = Color(ColorTokens.sheetEdge)
        static let scrim = Color(ColorTokens.scrim)
        static let panelShadow = Color(ColorTokens.panelShadow)
        static let retry = Color(ColorTokens.retry)
        static let floorGrid = Color(ColorTokens.floorGrid)
        static let attentionEdge = Color(ColorTokens.attentionEdge)
        static let monthToCome = Color(ColorTokens.monthToCome)
        static let monthToComeEdge = Color(ColorTokens.monthToComeEdge)
        static let paidTop = Color(ColorTokens.paidTop)
        static let paidLeft = Color(ColorTokens.paidLeft)
        static let paidRight = Color(ColorTokens.paidRight)
        static let paidEdge = Color(ColorTokens.paidEdge)
        static let litTop = Color(ColorTokens.litTop)
        static let litLeft = Color(ColorTokens.litLeft)
        static let litRight = Color(ColorTokens.litRight)
        static let litEdge = Color(ColorTokens.litEdge)
        static let nextTop = Color(ColorTokens.nextTop)
        static let nextLeft = Color(ColorTokens.nextLeft)
        static let nextRight = Color(ColorTokens.nextRight)
        static let nextEdge = Color(ColorTokens.nextEdge)
        static let stripe = Color(ColorTokens.stripe)
        static let toComeEdge = Color(ColorTokens.toComeEdge)
        static let floorTile = Color(ColorTokens.floorTile)
        static let frameEdge = Color(ColorTokens.frameEdge)
        static let historyLabel = Color(ColorTokens.historyLabel)
        static let paidSwatch = Color(ColorTokens.paidSwatch)
    }

    static func category(_ hue: CategoryHue) -> Color { Color(hex: hue.hex) }

    /// A letter icon's colour, as the Mac maps them.
    static func letter(_ color: LetterColor) -> Color { color.hue.map(category) ?? Palette.letterWhite }

    /// The letter on it.
    static func letterInk(_ color: LetterColor) -> Color { color.hue == nil ? Palette.letterOnWhite : Palette.accentInk }

    // MARK: Type

    /// Geist and Geist Mono, bundled from `Shared/Resources/Fonts` and listed in
    /// `UIAppFonts`. A missing face falls back to the system font at the same size.
    /// Sizes are the design's at the default text size, and follow Larger Text from there
    /// (`TextScale`).
    enum Face: String {
        case sans = "Geist-Regular"
        case sansMedium = "Geist-Medium"
        case mono = "GeistMono-Regular"
        case monoMedium = "GeistMono-Medium"
    }

    static func font(_ face: Face, _ size: CGFloat) -> Font {
        .custom(face.rawValue, size: size, relativeTo: TextScale.style(for: size))
    }

    /// The same face at `size` whatever the text size: for text sized by the shape it sits
    /// in, like an icon's letter.
    static func fixedFont(_ face: Face, _ size: CGFloat) -> Font {
        .custom(face.rawValue, fixedSize: size)
    }
}

extension Color {
    /// The token's value in whichever theme it is drawn.
    init(_ token: ColorToken) {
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
    /// Text up to `TextScale.labelCap`.
    func phoneLabel(size: CGFloat = 12, color: Color = DesignSystem.Palette.inkMuted) -> some View {
        modifier(LabelStyleModifier(size: size))
            .foregroundStyle(color)
            .dynamicTypeSize(...TextScale.labelCap)
    }

    /// An SF Symbol beside text, `size` pt at the default text size, growing with the text.
    func phoneSymbol(_ size: CGFloat, weight: Font.Weight = .regular) -> some View {
        modifier(SymbolStyleModifier(size: size, weight: weight))
    }
}

extension TextScale {
    /// `value`, a length beside text of `style`, grown as that text grows at `size`, but no
    /// further than at `cap`: for frames sized in code, which a cap set on the view's own
    /// subtree does not reach.
    static func scaled(_ value: CGFloat, _ style: Font.TextStyle, at size: DynamicTypeSize, upTo cap: DynamicTypeSize = .accessibility5) -> CGFloat {
        let size = min(size, cap)
        // The design's own value, exactly, at the default size.
        guard size != .large else { return value }
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        return UIFontMetrics(forTextStyle: uiStyle(style)).scaledValue(for: value, compatibleWith: traits)
    }

    private static func uiStyle(_ style: Font.TextStyle) -> UIFont.TextStyle {
        switch style {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        default: .body
        }
    }
}

extension View {
    /// `fixedSize()` at the standard text sizes, as the design has it; at the accessibility
    /// sizes it may wrap instead, rather than push what shares its row past the edge.
    func phoneFixedSize() -> some View {
        modifier(FixedSize())
    }

    /// Room that only Larger Text adds, so that a row's text keeps clear of its edges as
    /// it wraps: none at the default size, where the row keeps the design's height.
    func largerTextPadding(_ edges: Edge.Set = .vertical) -> some View {
        modifier(LargerTextPadding(edges: edges))
    }

    /// A frame `height` tall at the default text size, grown as text of `style` is, up to `cap`.
    func scaledFrame(height: CGFloat, _ style: Font.TextStyle, upTo cap: DynamicTypeSize = .accessibility5) -> some View {
        modifier(ScaledHeight(height: height, style: style, cap: cap))
    }

    /// `lines` lines at the standard text sizes, as the design has it; as many as the
    /// text needs at the accessibility sizes, where it would otherwise be cut short.
    func phoneLineLimit(_ lines: Int = 1) -> some View {
        modifier(LineLimit(lines: lines))
    }
}

private struct LargerTextPadding: ViewModifier {
    let edges: Edge.Set
    @ScaledMetric(relativeTo: .body) private var room: CGFloat = 10

    func body(content: Content) -> some View {
        content.padding(edges, max(0, room - 10))
    }
}

private struct ScaledHeight: ViewModifier {
    let height: CGFloat
    let style: Font.TextStyle
    let cap: DynamicTypeSize
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        content.frame(height: TextScale.scaled(height, style, at: size, upTo: cap))
    }
}

private struct FixedSize: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        content.fixedSize(horizontal: !size.isAccessibilitySize, vertical: true)
    }
}

private struct LineLimit: ViewModifier {
    let lines: Int
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        content.lineLimit(size.isAccessibilitySize ? nil : lines)
    }
}

private struct LabelStyleModifier: ViewModifier {
    let size: CGFloat
    /// .08em of the size the text is drawn at.
    @ScaledMetric private var tracking: CGFloat

    init(size: CGFloat) {
        self.size = size
        _tracking = ScaledMetric(wrappedValue: size * 0.08, relativeTo: TextScale.style(for: size))
    }

    func body(content: Content) -> some View {
        content
            .font(DesignSystem.font(.monoMedium, size))
            .tracking(tracking)
            .textCase(.uppercase)
    }
}

private struct SymbolStyleModifier: ViewModifier {
    let weight: Font.Weight
    @ScaledMetric private var size: CGFloat

    init(size: CGFloat, weight: Font.Weight) {
        self.weight = weight
        _size = ScaledMetric(wrappedValue: size, relativeTo: TextScale.style(for: size))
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

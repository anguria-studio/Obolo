import SwiftUI

extension View {
    /// A sheet in the app's own look: a grab handle, the app's ground and a faint top edge.
    /// Large, unless it is told its height.
    func phoneSheet(height: CGFloat? = nil) -> some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(DesignSystem.Palette.grab)
                .frame(width: 38, height: 5)
                .padding(.top, 8)
                .accessibilityHidden(true)
            frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            UnevenRoundedRectangle(topLeadingRadius: SheetLayout.radius, topTrailingRadius: SheetLayout.radius, style: .continuous)
                .stroke(DesignSystem.Palette.sheetEdge, lineWidth: 2)
                // Only the top edge: it fades before the sides.
                .mask(alignment: .top) { Rectangle().frame(height: SheetLayout.radius) }
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
        .presentationDetents([height.map { .height($0) } ?? .large])
        .presentationDragIndicator(.hidden)
        .presentationCornerRadius(SheetLayout.radius)
        .presentationBackground(DesignSystem.Palette.bg100)
    }

    /// A small card: a group of facts.
    func phoneCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return background(shape.fill(DesignSystem.Palette.bg200))
            .clipShape(shape)
            .overlay(shape.strokeBorder(DesignSystem.Palette.line, lineWidth: 1))
    }
}

enum SheetLayout {
    static let radius: CGFloat = 38
}

/// A switch's picked option: a white pill in light, where `bg300` would vanish on the track.
struct SegmentOn: View {
    var body: some View {
        Capsule()
            .fill(DesignSystem.Palette.segmentOn)
            .shadow(color: DesignSystem.Palette.segmentShadow, radius: 1.5, y: 1)
            .overlay(Capsule().strokeBorder(DesignSystem.Palette.segmentOnEdge, lineWidth: 1))
    }
}

/// A 40 pt circle on a sheet's top row.
struct CircleButton: View {
    let symbol: String
    let label: LocalizedStringKey
    let tint: Color
    let action: () -> Void
    /// Where it is, in the screen's coordinates.
    var onFrame: (CGRect) -> Void = { _ in }

    init(
        symbol: String, label: LocalizedStringKey, tint: Color = DesignSystem.Palette.inkMuted,
        onFrame: @escaping (CGRect) -> Void = { _ in }, action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.label = label
        self.tint = tint
        self.onFrame = onFrame
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .background(Circle().fill(DesignSystem.Palette.bg200))
                .overlay(Circle().strokeBorder(DesignSystem.Palette.line, lineWidth: 1))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onFrame($0) }
                .padding(2)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(-2)
        .accessibilityLabel(label)
    }
}

/// A sheet's wide button: one orange, the others outlined.
struct AppButtonStyle: ButtonStyle {
    let isPrimary: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DesignSystem.font(.sansMedium, 17))
            .foregroundStyle(isPrimary ? DesignSystem.Palette.accentInk : DesignSystem.Palette.ink)
            // One line at the design's size; Larger Text may wrap it, and the pill grows.
            .lineLimit(3)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 50)
            .background(Capsule().fill(isPrimary ? DesignSystem.Palette.accent : .clear))
            .overlay(Capsule().strokeBorder(isPrimary ? .clear : DesignSystem.Palette.lineStrong, lineWidth: 1))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
            .contentShape(Capsule())
    }
}

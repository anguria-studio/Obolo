import SwiftUI

extension View {
    /// A sheet in the app's own look: a grab handle, the app's ground and a faint top edge.
    /// Large, unless it is told its height.
    func phoneSheet(height: CGFloat? = nil) -> some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(PhoneDS.Palette.grab)
                .frame(width: 38, height: 5)
                .padding(.top, 8)
                .accessibilityHidden(true)
            frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            UnevenRoundedRectangle(topLeadingRadius: PhoneSheet.radius, topTrailingRadius: PhoneSheet.radius, style: .continuous)
                .stroke(PhoneDS.Palette.sheetEdge, lineWidth: 2)
                // Only the top edge: it fades before the sides.
                .mask(alignment: .top) { Rectangle().frame(height: PhoneSheet.radius) }
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
        .presentationDetents([height.map { .height($0) } ?? .large])
        .presentationDragIndicator(.hidden)
        .presentationCornerRadius(PhoneSheet.radius)
        .presentationBackground(PhoneDS.Palette.bg100)
    }

    /// A small card: a group of facts.
    func phoneCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return background(shape.fill(PhoneDS.Palette.bg200))
            .clipShape(shape)
            .overlay(shape.strokeBorder(PhoneDS.Palette.line, lineWidth: 1))
    }
}

enum PhoneSheet {
    static let radius: CGFloat = 38
}

/// A switch's picked option: a white pill in light, where `bg300` would vanish on the track.
struct PhoneSegmentOn: View {
    var body: some View {
        Capsule()
            .fill(PhoneDS.Palette.segmentOn)
            .shadow(color: PhoneDS.Palette.segmentShadow, radius: 1.5, y: 1)
            .overlay(Capsule().strokeBorder(PhoneDS.Palette.segmentOnEdge, lineWidth: 1))
    }
}

/// A 40 pt circle on a sheet's top row.
struct PhoneCircleButton: View {
    let symbol: String
    let label: LocalizedStringKey
    let tint: Color
    let action: () -> Void
    /// Where it is, in the screen's coordinates.
    var onFrame: (CGRect) -> Void = { _ in }

    init(
        symbol: String, label: LocalizedStringKey, tint: Color = PhoneDS.Palette.inkMuted,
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
                .background(Circle().fill(PhoneDS.Palette.bg200))
                .overlay(Circle().strokeBorder(PhoneDS.Palette.line, lineWidth: 1))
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
struct PhoneButtonStyle: ButtonStyle {
    let isPrimary: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(PhoneDS.font(.sansMedium, 17))
            .foregroundStyle(isPrimary ? PhoneDS.Palette.accentInk : PhoneDS.Palette.ink)
            // One line at the design's size; Larger Text may wrap it, and the pill grows.
            .lineLimit(3)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 50)
            .background(Capsule().fill(isPrimary ? PhoneDS.Palette.accent : .clear))
            .overlay(Capsule().strokeBorder(isPrimary ? .clear : PhoneDS.Palette.lineStrong, lineWidth: 1))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
            .contentShape(Capsule())
    }
}

import OboloCore
import SwiftUI
import UIKit

/// ⚠ 2
struct AttentionPill: View {
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
                .phoneSymbol(12)
            Text(verbatim: "\(count)")
        }
        .phoneLabel(color: DesignSystem.Palette.warning)
        .padding(.horizontal, 13)
        .frame(minHeight: 32)
        .overlay(Capsule().stroke(DesignSystem.Palette.attentionEdge, lineWidth: 1))
    }
}

/// Home asked for what needs fixing, under its pill.
struct AttentionRequest: Identifiable {
    let id = UUID()
    /// The pill, in the screen's coordinates.
    let anchor: CGRect
    let rows: [SubscriptionSummary]
    let onPick: (Subscription.ID) -> Void
}

extension View {
    /// Shows the panel over everything, as the month panel is. A pick runs once it has closed.
    func attentionPanel(_ request: Binding<AttentionRequest?>, onDismiss: @escaping () -> Void = {}) -> some View {
        phonePanelWithSpotlight(request, anchor: \.anchor, edge: .trailing, gap: 8, onDismiss: onDismiss) { shown in
            AttentionPill(count: shown.rows.count)
        } panel: { shown, close in
            AttentionPanel(request: shown, onClose: { close() }) { id in
                close(onAccept: { UISelectionFeedbackGenerator().selectionChanged() }) { shown.onPick(id) }
            }
        }
    }
}

/// What needs fixing, by name.
private struct AttentionPanel: View {
    let request: AttentionRequest
    let onClose: () -> Void
    let onPick: (Subscription.ID) -> Void

    @AccessibilityFocusState private var isFocused: Bool

    /// A row, taller with Larger Text.
    @ScaledMetric(relativeTo: .callout) private var rowHeight: CGFloat = 60
    /// More than these scroll, with half of one showing that there are.
    private static let most: CGFloat = 7.5

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let count = CGFloat(request.rows.count)
        VStack(spacing: 0) {
            Text("Needs attention")
                .phoneLabel(size: 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .frame(minHeight: 40)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "Needs attention"))
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($isFocused)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(request.rows) { row in
                        if let issue = row.issue { self.row(row, issue) }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(count, count > 7 ? Self.most : 7) * rowHeight)
        }
        // Its trailing edge is the pill's: on a narrow phone it leaves the same margin as elsewhere.
        .frame(width: min(320, request.anchor.maxX - 16))
        .background(shape.fill(DesignSystem.Palette.bg200))
        .clipShape(shape)
        .overlay(shape.strokeBorder(DesignSystem.Palette.line, lineWidth: 1))
        .shadow(color: DesignSystem.Palette.panelShadow, radius: 25, y: 18)
        .contentShape(shape)
        .onTapGesture {}
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onClose)
        .accessibilityIdentifier("attention-panel")
        .onAppear { isFocused = true }
    }

    private func row(_ row: SubscriptionSummary, _ issue: AttentionIssue) -> some View {
        Button { onPick(row.id) } label: {
            HStack(spacing: 12) {
                SubscriptionIcon(subscription: row.subscription)
                VStack(alignment: .leading, spacing: 0) {
                    Text(row.name)
                        .font(DesignSystem.font(.sansMedium, 16))
                        .foregroundStyle(DesignSystem.Palette.ink)
                        .frame(minHeight: 20)
                    Text(issue.words)
                        .font(DesignSystem.font(.mono, 12))
                        .tracking(0.24)
                        .foregroundStyle(DesignSystem.Palette.warning)
                        .frame(minHeight: 17)
                }
                .phoneLineLimit()
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .phoneSymbol(13, weight: .medium)
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .frame(minWidth: 16)
            }
            .padding(.horizontal, 14)
            .largerTextPadding()
            .frame(minHeight: rowHeight)
            .overlay(alignment: .top) { DesignSystem.Palette.line.frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(AttentionRowStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: "\(row.name), \(issue.words)"))
        .accessibilityIdentifier("attention-\(row.name)")
    }
}

private struct AttentionRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(configuration.isPressed ? DesignSystem.Palette.bg300 : .clear)
    }
}

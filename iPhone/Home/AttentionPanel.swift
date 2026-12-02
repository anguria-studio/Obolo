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
        .phoneLabel(color: PhoneDS.Palette.warning)
        .padding(.horizontal, 13)
        .frame(minHeight: 32)
        .overlay(Capsule().stroke(PhoneDS.Palette.attentionEdge, lineWidth: 1))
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
    func attentionPanel(_ request: Binding<AttentionRequest?>) -> some View {
        modifier(AttentionPanelPresenter(request: request))
    }
}

private struct AttentionPanelPresenter: ViewModifier {
    @Binding var request: AttentionRequest?
    @State private var pending: (() -> Void)?

    func body(content: Content) -> some View {
        content.fullScreenCover(item: $request, onDismiss: {
            let action = pending
            pending = nil
            action?()
        }) { shown in
            PhonePanelLayer(anchor: shown.anchor, edge: .trailing) {
                PhonePanels.withoutAnimation { request = nil }
            } spotlight: {
                AttentionPill(count: shown.rows.count)
            } panel: { close in
                AttentionPanel(request: shown, onClose: close) { id in
                    UISelectionFeedbackGenerator().selectionChanged()
                    pending = { shown.onPick(id) }
                    close()
                }
            }
            .presentationBackground(.clear)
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
        .background(shape.fill(PhoneDS.Palette.bg200))
        .clipShape(shape)
        .overlay(shape.strokeBorder(PhoneDS.Palette.line, lineWidth: 1))
        .shadow(color: PhoneDS.Palette.panelShadow, radius: 25, y: 18)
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
                PhoneIcon(subscription: row.subscription)
                VStack(alignment: .leading, spacing: 0) {
                    Text(row.name)
                        .font(PhoneDS.font(.sansMedium, 16))
                        .foregroundStyle(PhoneDS.Palette.ink)
                        .frame(minHeight: 20)
                    Text(issue.words)
                        .font(PhoneDS.font(.mono, 12))
                        .tracking(0.24)
                        .foregroundStyle(PhoneDS.Palette.warning)
                        .frame(minHeight: 17)
                }
                .phoneLineLimit()
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .phoneSymbol(13, weight: .medium)
                    .foregroundStyle(PhoneDS.Palette.inkMuted)
                    .frame(minWidth: 16)
            }
            .padding(.horizontal, 14)
            .largerTextPadding()
            .frame(minHeight: rowHeight)
            .overlay(alignment: .top) { PhoneDS.Palette.line.frame(height: 1) }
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
        configuration.label.background(configuration.isPressed ? PhoneDS.Palette.bg300 : .clear)
    }
}

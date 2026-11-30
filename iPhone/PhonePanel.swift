import SwiftUI
import UIKit

/// A scrim whose tap only closes the panel, and the panel under its button, aligned with
/// one of its edges. Presented over everything, the tab bar included: it is a presentation
/// of its own, so that behind it nothing can be touched or read by VoiceOver. The
/// presentation itself does not move, and the panel plays its own short one.
struct PhonePanelLayer<Panel: View>: View {
    /// The button, in the screen's coordinates.
    let anchor: CGRect
    var edge: HorizontalAlignment = .leading
    let onClosed: () -> Void
    /// The panel, with what closes it.
    @ViewBuilder let panel: (_ close: @escaping () -> Void) -> Panel

    @State private var isShown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { screen in
            ZStack(alignment: Alignment(horizontal: edge, vertical: .top)) {
                PhoneDS.Palette.bg000.opacity(0.5)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: close)
                    .accessibilityHidden(true)

                panel(close)
                    .offset(y: isShown || reduceMotion ? 0 : 6)
                    .padding(.leading, edge == .leading ? anchor.minX : 0)
                    .padding(.trailing, edge == .trailing ? max(0, screen.size.width - anchor.maxX) : 0)
                    .padding(.top, anchor.maxY + 8)
            }
            .frame(width: screen.size.width, height: screen.size.height, alignment: Alignment(horizontal: edge, vertical: .top))
        }
        .opacity(isShown ? 1 : 0)
        .ignoresSafeArea()
        .onAppear { withAnimation(PhonePanels.animation) { isShown = true } }
    }

    private func close() {
        guard isShown else { return }
        withAnimation(PhonePanels.animation) { isShown = false } completion: { onClosed() }
    }
}

/// A presentation that comes and goes without the system's own motion.
enum PhonePanels {
    static let animation = Animation.easeOut(duration: 0.14)

    @MainActor
    static func withoutAnimation(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }
}

/// Asks for a menu panel under a button.
struct MenuPanelRequest: Identifiable {
    struct Row: Identifiable {
        let title: String
        /// A quiet word at the row's end: a sort's direction.
        var detail: String?
        var isCurrent = false
        var isDestructive = false
        let action: () -> Void

        var id: String { title }
    }

    let id = UUID()
    let anchor: CGRect
    /// What it is, for VoiceOver.
    let title: String
    let identifier: String
    /// Whether one row is the current one, and the others leave room for its tick.
    var picks = false
    let rows: [Row]
}

extension View {
    /// A menu in the month panel's style, under the trailing edge of its button. A row's
    /// action runs once the panel has closed, so that it can present something itself.
    func menuPanel(_ request: Binding<MenuPanelRequest?>) -> some View {
        modifier(MenuPanelPresenter(request: request))
    }
}

extension View {
    /// Any panel under a button.
    func phonePanel<Item: Identifiable, Panel: View>(
        _ item: Binding<Item?>,
        anchor: @escaping (Item) -> CGRect,
        edge: HorizontalAlignment = .leading,
        @ViewBuilder panel: @escaping (Item, _ close: @escaping () -> Void) -> Panel
    ) -> some View {
        fullScreenCover(item: item) { shown in
            PhonePanelLayer(anchor: anchor(shown), edge: edge) {
                PhonePanels.withoutAnimation { item.wrappedValue = nil }
            } panel: { close in
                panel(shown, close)
            }
            .presentationBackground(.clear)
            .preferredColorScheme(.dark)
        }
    }
}

private struct MenuPanelPresenter: ViewModifier {
    @Binding var request: MenuPanelRequest?
    @State private var pending: (() -> Void)?

    func body(content: Content) -> some View {
        content.fullScreenCover(item: $request, onDismiss: {
            let action = pending
            pending = nil
            action?()
        }) { shown in
            PhonePanelLayer(anchor: shown.anchor, edge: .trailing) {
                PhonePanels.withoutAnimation { request = nil }
            } panel: { close in
                MenuPanel(request: shown, onClose: close) { row in
                    UISelectionFeedbackGenerator().selectionChanged()
                    pending = row.action
                    close()
                }
            }
            .presentationBackground(.clear)
            .preferredColorScheme(.dark)
        }
    }
}

private struct MenuPanel: View {
    let request: MenuPanelRequest
    let onClose: () -> Void
    let onPick: (MenuPanelRequest.Row) -> Void

    @AccessibilityFocusState private var isFocused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(spacing: 0) {
            ForEach(request.rows) { row in
                Button { onPick(row) } label: {
                    HStack(spacing: 10) {
                        Text(row.title)
                            .font(PhoneDS.font(.sans, 16))
                            .foregroundStyle(row.isDestructive ? PhoneDS.Palette.danger : PhoneDS.Palette.ink)
                        Spacer(minLength: 8)
                        if let detail = row.detail {
                            Text(detail)
                                .font(PhoneDS.font(.mono, 13))
                                .foregroundStyle(PhoneDS.Palette.inkMuted)
                        }
                        if request.picks {
                            Image(systemName: "checkmark")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(PhoneDS.Palette.accent)
                                .opacity(row.isCurrent ? 1 : 0)
                                .frame(width: 18)
                        }
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 48)
                    .overlay(alignment: .top) {
                        if row.id != request.rows.first?.id {
                            Rectangle().fill(PhoneDS.Palette.line).frame(height: 1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PanelRowStyle())
                .accessibilityLabel(Text(verbatim: row.detail.map { "\(row.title), \($0)" } ?? row.title))
                .accessibilityAddTraits(row.isCurrent ? .isSelected : [])
                .accessibilityIdentifier("panel-\(row.title)")
            }
        }
        .frame(width: 264)
        .background(shape.fill(PhoneDS.Palette.bg200))
        .clipShape(shape)
        .overlay(shape.strokeBorder(PhoneDS.Palette.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.6), radius: 25, y: 18)
        .contentShape(shape)
        .onTapGesture {}
        .accessibilityElement(children: .contain)
        .accessibilityLabel(request.title)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onClose)
        .accessibilityIdentifier(request.identifier)
        .accessibilityFocused($isFocused)
        .onAppear { isFocused = true }
    }
}

private struct PanelRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(configuration.isPressed ? PhoneDS.Palette.bg300 : .clear)
    }
}

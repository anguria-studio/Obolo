import SwiftUI
import UIKit

private extension EnvironmentValues {
    @Entry var panelHeightLimit: CGFloat = .infinity
}

/// A scrim whose tap only closes the panel, and the panel under its button, aligned with
/// one of its edges. Presented over everything, the tab bar included: it is a presentation
/// of its own, so that behind it nothing can be touched or read by VoiceOver. The
/// presentation itself does not move, and the panel plays its own short one.
private struct PanelLayer<Panel: View, Spotlight: View>: View {
    private static var topMargin: CGFloat { 62 }
    /// The button, in the screen's coordinates.
    let anchor: CGRect
    let edge: HorizontalAlignment
    let gap: CGFloat
    let beginClose: ((() -> Void)?) -> Bool
    let onClosed: () -> Void
    let spotlight: Spotlight
    /// The panel, with what closes it.
    let panel: (PanelClose) -> Panel

    @State private var isShown = false
    @State private var isOpen = false
    @State private var size: CGSize = .zero
    /// The keyboard's top, from the screen's bottom: a panel with a field keeps clear of it.
    @State private var keyboard: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `spotlight` is drawn over the scrim where the button is, so that it stays bright.
    init(
        anchor: CGRect, edge: HorizontalAlignment, gap: CGFloat,
        beginClose: @escaping ((() -> Void)?) -> Bool, onClosed: @escaping () -> Void,
        @ViewBuilder spotlight: () -> Spotlight, @ViewBuilder panel: @escaping (PanelClose) -> Panel
    ) {
        self.anchor = anchor
        self.edge = edge
        self.gap = gap
        self.beginClose = beginClose
        self.onClosed = onClosed
        self.spotlight = spotlight()
        self.panel = panel
    }

    var body: some View {
        GeometryReader { screen in
            ZStack(alignment: Alignment(horizontal: edge, vertical: .top)) {
                DesignSystem.Palette.scrim
                    .contentShape(Rectangle())
                    .onTapGesture { close() }
                    .accessibilityHidden(true)

                spotlight
                    .position(x: anchor.midX, y: anchor.midY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                panel(PanelClose(request: close))
                    .environment(\.panelHeightLimit, max(0, screen.size.height - Self.topMargin - bottomMargin))
                    .environment(\.phonePanelIsOpen, isOpen)
                    .disabled(!isShown)
                    .fixedSize()
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                    .offset(y: isShown || reduceMotion ? 0 : 6)
                    .padding(.leading, edge == .leading ? max(0, min(anchor.minX, screen.size.width - 16 - size.width)) : 0)
                    .padding(.trailing, edge == .trailing ? max(0, screen.size.width - anchor.maxX) : 0)
                    .padding(.top, top(in: screen.size.height))
            }
            .frame(width: screen.size.width, height: screen.size.height, alignment: Alignment(horizontal: edge, vertical: .top))
        }
        .opacity(isShown ? 1 : 0)
        .allowsHitTesting(isShown)
        .ignoresSafeArea()
        .onAppear {
            withAnimation(Panels.animation) {
                isShown = true
            } completion: {
                if isShown { isOpen = true }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let screen = (note.object as? UIScreen)?.bounds.height ?? frame.maxY
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { keyboard = max(0, screen - frame.minY) }
        }
    }

    /// Under its button where it fits, or else over it, or else as near as the screen lets.
    private func top(in height: CGFloat) -> CGFloat {
        let under = anchor.maxY + gap, lowest = height - bottomMargin - size.height
        if under <= lowest { return under }
        let over = anchor.minY - gap - size.height
        return over >= Self.topMargin ? max(Self.topMargin, min(over, lowest)) : max(Self.topMargin, lowest)
    }

    private var bottomMargin: CGFloat { max(34, keyboard + 8) }

    private func close(onAccept: (() -> Void)? = nil, then action: (() -> Void)? = nil) {
        guard isShown, beginClose(action) else { return }
        isOpen = false
        onAccept?()
        withAnimation(Panels.animation) { isShown = false } completion: { onClosed() }
    }
}

extension EnvironmentValues {
    /// The panel's opening animation has finished and it can give a field focus.
    @Entry var phonePanelIsOpen = false
}

/// A presentation that comes and goes without the system's own motion.
enum Panels {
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
        /// Leads to another list: set apart from the rows over it, with a chevron.
        var leadsOn = false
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
    func menuPanel(_ request: Binding<MenuPanelRequest?>, onDismiss: @escaping () -> Void = {}) -> some View {
        phonePanel(request, anchor: \.anchor, edge: .trailing, onDismiss: onDismiss) { shown, close in
            MenuPanel(request: shown, onClose: { close() }) { row in
                close(onAccept: { UISelectionFeedbackGenerator().selectionChanged() }, then: row.action)
            }
        }
    }
}

/// Closes a panel. What is given as `then` runs once the panel's presentation has gone, so
/// that it can present something itself, or bring the keyboard, without waiting a guessed
/// time for the panel to leave.
struct PanelClose {
    fileprivate let request: (_ onAccept: (() -> Void)?, _ then: (() -> Void)?) -> Void

    func callAsFunction() { request(nil, nil) }

    func callAsFunction(then action: @escaping () -> Void) { request(nil, action) }

    /// Gives immediate feedback only if this request started the close.
    func callAsFunction(onAccept: @escaping () -> Void, then action: @escaping () -> Void) {
        request(onAccept, action)
    }
}

extension View {
    /// Any panel under a button.
    func phonePanel<Item: Identifiable, Panel: View>(
        _ item: Binding<Item?>,
        anchor: @escaping (Item) -> CGRect,
        edge: HorizontalAlignment = .leading,
        gap: CGFloat = 8,
        onDismiss: @escaping () -> Void = {},
        @ViewBuilder panel: @escaping (Item, _ close: PanelClose) -> Panel
    ) -> some View {
        phonePanelWithSpotlight(item, anchor: anchor, edge: edge, gap: gap, onDismiss: onDismiss, spotlight: { _ in EmptyView() }, panel: panel)
    }
}

extension View {
    /// Any panel under a row, which stays bright over the scrim.
    func phonePanelWithSpotlight<Item: Identifiable, Spotlight: View, Panel: View>(
        _ item: Binding<Item?>,
        anchor: @escaping (Item) -> CGRect,
        edge: HorizontalAlignment = .leading,
        gap: CGFloat = 6,
        onDismiss: @escaping () -> Void = {},
        @ViewBuilder spotlight: @escaping (Item) -> Spotlight,
        @ViewBuilder panel: @escaping (Item, _ close: PanelClose) -> Panel
    ) -> some View {
        modifier(PanelPresenter(item: item, anchor: anchor, edge: { _ in edge }, gap: { _ in gap }, onDismiss: onDismiss, spotlight: spotlight, panel: panel))
    }
}

/// Every panel under a button comes and goes here, and so does what a pick runs once the
/// panel has gone: the cover's `onDismiss` is when it has.
struct PanelPresenter<Item: Identifiable, Spotlight: View, Panel: View>: ViewModifier {
    @Binding var item: Item?
    let anchor: (Item) -> CGRect
    let edge: (Item) -> HorizontalAlignment
    let gap: (Item) -> CGFloat
    let onDismiss: () -> Void
    let spotlight: (Item) -> Spotlight
    let panel: (Item, PanelClose) -> Panel

    @State private var dismissal = PanelDismissal()

    func body(content: Content) -> some View {
        content.fullScreenCover(item: $item, onDismiss: {
            dismissal.finish()?()
            onDismiss()
        }) { shown in
            PanelLayer(anchor: anchor(shown), edge: edge(shown), gap: gap(shown)) { action in
                guard item?.id == shown.id else { return false }
                return dismissal.begin(then: action)
            } onClosed: {
                guard item?.id == shown.id else { return }
                Panels.withoutAnimation { item = nil }
            } spotlight: {
                spotlight(shown)
            } panel: { close in
                panel(shown, close)
            }
            .presentationBackground(.clear)
        }
    }
}

private struct MenuPanel: View {
    let request: MenuPanelRequest
    let onClose: () -> Void
    let onPick: (MenuPanelRequest.Row) -> Void

    @AccessibilityFocusState private var isFocused: Bool
    @Environment(\.panelHeightLimit) private var heightLimit
    @State private var rowsHeight: CGFloat?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ScrollView {
            VStack(spacing: 0) {
                ForEach(request.rows) { row in
                    if row.leadsOn {
                        DesignSystem.Palette.bg000
                            .frame(height: 6)
                            .overlay(alignment: .top) { DesignSystem.Palette.line.frame(height: 1) }
                    }
                    PanelRow(
                        title: row.title, detail: row.detail, isCurrent: row.isCurrent, isDestructive: row.isDestructive,
                        hasLine: row.id != request.rows.first?.id, picks: request.picks, leadsOn: row.leadsOn
                    ) { onPick(row) }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowsHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 264, height: min(rowsHeight ?? initialHeight, heightLimit))
        .background(shape.fill(DesignSystem.Palette.bg200))
        .clipShape(shape)
        .overlay(shape.strokeBorder(DesignSystem.Palette.line, lineWidth: 1))
        .shadow(color: DesignSystem.Palette.panelShadow, radius: 25, y: 18)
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

    private var initialHeight: CGFloat {
        CGFloat(48 * request.rows.count + 6 * request.rows.count(where: \.leadsOn))
    }
}

/// A panel's row, 48 pt tall, taller when Larger Text wraps it.
struct PanelRow: View {
    let title: String
    var detail: String?
    var isCurrent = false
    var isDestructive = false
    /// A line over it: every row but the first.
    var hasLine = false
    /// The list has a current row, so each leaves room for the tick.
    var picks = false
    /// A chevron in the tick's place.
    var leadsOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(title)
                    .font(DesignSystem.font(.sans, 16))
                    .foregroundStyle(isDestructive ? DesignSystem.Palette.danger : DesignSystem.Palette.ink)
                Spacer(minLength: 8)
                if let detail {
                    Text(detail)
                        .font(DesignSystem.font(.mono, 13))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                }
                if leadsOn {
                    Image(systemName: "chevron.right")
                        .phoneSymbol(13, weight: .medium)
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .frame(minWidth: picks ? 18 : 16)
                } else if picks {
                    Image(systemName: "checkmark")
                        .phoneSymbol(14, weight: .medium)
                        .foregroundStyle(DesignSystem.Palette.accent)
                        .opacity(isCurrent ? 1 : 0)
                        .frame(minWidth: 18)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 48)
            .overlay(alignment: .top) {
                if hasLine { Rectangle().fill(DesignSystem.Palette.line).frame(height: 1) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PanelRowStyle())
        .accessibilityLabel(Text(verbatim: detail.map { "\(title), \($0)" } ?? title))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier("panel-\(title)")
    }
}

struct PanelRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(configuration.isPressed ? DesignSystem.Palette.bg300 : .clear)
    }
}

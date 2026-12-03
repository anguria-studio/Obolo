import SwiftUI
import UIKit

private extension EnvironmentValues {
    @Entry var panelHeightLimit: CGFloat = .infinity
}

/// A scrim whose tap only closes the panel, and the panel under its button, aligned with
/// one of its edges. Presented over everything, the tab bar included: it is a presentation
/// of its own, so that behind it nothing can be touched or read by VoiceOver. The
/// presentation itself does not move, and the panel plays its own short one.
struct PhonePanelLayer<Panel: View, Spotlight: View>: View {
    private static var topMargin: CGFloat { 62 }
    /// The button, in the screen's coordinates.
    let anchor: CGRect
    let edge: HorizontalAlignment
    let gap: CGFloat
    let onClosed: () -> Void
    let spotlight: Spotlight
    /// The panel, with what closes it.
    let panel: (_ close: @escaping () -> Void) -> Panel

    @State private var isShown = false
    @State private var size: CGSize = .zero
    /// The keyboard's top, from the screen's bottom: a panel with a field keeps clear of it.
    @State private var keyboard: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `spotlight` is drawn over the scrim where the button is, so that it stays bright.
    init(
        anchor: CGRect, edge: HorizontalAlignment = .leading, gap: CGFloat = 8, onClosed: @escaping () -> Void,
        @ViewBuilder spotlight: () -> Spotlight, @ViewBuilder panel: @escaping (_ close: @escaping () -> Void) -> Panel
    ) {
        self.anchor = anchor
        self.edge = edge
        self.gap = gap
        self.onClosed = onClosed
        self.spotlight = spotlight()
        self.panel = panel
    }

    var body: some View {
        GeometryReader { screen in
            ZStack(alignment: Alignment(horizontal: edge, vertical: .top)) {
                PhoneDS.Palette.scrim
                    .contentShape(Rectangle())
                    .onTapGesture(perform: close)
                    .accessibilityHidden(true)

                spotlight
                    .position(x: anchor.midX, y: anchor.midY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                panel(close)
                    .environment(\.panelHeightLimit, max(0, screen.size.height - Self.topMargin - bottomMargin))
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
        .ignoresSafeArea()
        .onAppear { withAnimation(PhonePanels.animation) { isShown = true } }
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

    private func close() {
        guard isShown else { return }
        withAnimation(PhonePanels.animation) { isShown = false } completion: { onClosed() }
    }
}

extension PhonePanelLayer where Spotlight == EmptyView {
    init(
        anchor: CGRect, edge: HorizontalAlignment = .leading, gap: CGFloat = 8, onClosed: @escaping () -> Void,
        @ViewBuilder panel: @escaping (_ close: @escaping () -> Void) -> Panel
    ) {
        self.init(anchor: anchor, edge: edge, gap: gap, onClosed: onClosed, spotlight: { EmptyView() }, panel: panel)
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
        }
    }
}

extension View {
    /// Any panel under a row, which stays bright over the scrim.
    func phonePanelWithSpotlight<Item: Identifiable, Spotlight: View, Panel: View>(
        _ item: Binding<Item?>,
        anchor: @escaping (Item) -> CGRect,
        @ViewBuilder spotlight: @escaping (Item) -> Spotlight,
        @ViewBuilder panel: @escaping (Item, _ close: @escaping () -> Void) -> Panel
    ) -> some View {
        fullScreenCover(item: item) { shown in
            PhonePanelLayer(anchor: anchor(shown), gap: 6) {
                PhonePanels.withoutAnimation { item.wrappedValue = nil }
            } spotlight: {
                spotlight(shown)
            } panel: { close in
                panel(shown, close)
            }
            .presentationBackground(.clear)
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
                        PhoneDS.Palette.bg000
                            .frame(height: 6)
                            .overlay(alignment: .top) { PhoneDS.Palette.line.frame(height: 1) }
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
        .background(shape.fill(PhoneDS.Palette.bg200))
        .clipShape(shape)
        .overlay(shape.strokeBorder(PhoneDS.Palette.line, lineWidth: 1))
        .shadow(color: PhoneDS.Palette.panelShadow, radius: 25, y: 18)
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
                    .font(PhoneDS.font(.sans, 16))
                    .foregroundStyle(isDestructive ? PhoneDS.Palette.danger : PhoneDS.Palette.ink)
                Spacer(minLength: 8)
                if let detail {
                    Text(detail)
                        .font(PhoneDS.font(.mono, 13))
                        .foregroundStyle(PhoneDS.Palette.inkMuted)
                }
                if leadsOn {
                    Image(systemName: "chevron.right")
                        .phoneSymbol(13, weight: .medium)
                        .foregroundStyle(PhoneDS.Palette.inkMuted)
                        .frame(minWidth: picks ? 18 : 16)
                } else if picks {
                    Image(systemName: "checkmark")
                        .phoneSymbol(14, weight: .medium)
                        .foregroundStyle(PhoneDS.Palette.accent)
                        .opacity(isCurrent ? 1 : 0)
                        .frame(minWidth: 18)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 48)
            .overlay(alignment: .top) {
                if hasLine { Rectangle().fill(PhoneDS.Palette.line).frame(height: 1) }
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
        configuration.label.background(configuration.isPressed ? PhoneDS.Palette.bg300 : .clear)
    }
}

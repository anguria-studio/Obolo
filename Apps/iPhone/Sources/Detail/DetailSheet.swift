import OboloCore
import SwiftUI

/// One subscription, over All: what it costs, its facts, its payments and its prices.
struct DetailSheet: View {
    let model: Library
    let id: Subscription.ID
    let onClose: () -> Void

    @State private var picked: Date?
    @State private var editor: EditorRoute?
    @State private var isDismissingChild = false
    @State private var menu: MenuPanelRequest?
    @State private var moreFrame: CGRect = .zero
    @State private var cancelling: CancelRoute?
    @State private var deleting: Subscription?
    @State private var problem: String?
    /// The room under the sheet's content: the home indicator's, or none.
    @State private var bottomInset: CGFloat = 0
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var textSize

    private var isGone: Bool { model.subscription(id) == nil }

    var body: some View {
        Group {
            if let summary = model.ledger.summary(id: id) {
                let figures = DetailFigures(summary, ledger: model.ledger, locale: locale)
                content(figures, subscription: summary.subscription)
            } else {
                Color.clear
            }
        }
        .phoneSheet()
        .sheet(item: $editor.trackingDismissal($isDismissingChild), onDismiss: childDismissed) { route in
            SubscriptionFormSheet(model: model, original: route.original, draft: route.draft, copying: route.copying)
        }
        .menuPanel($menu.trackingDismissal($isDismissingChild), onDismiss: childDismissed)
        // The same short sheet as a card swiped open in All.
        .sheet(item: $cancelling.trackingDismissal($isDismissingChild), onDismiss: childDismissed) { route in
            CancelSheet(name: route.name, end: route.end, calendar: model.calendar, onKeep: closeCancelling) { end in
                closeCancelling()
                write { try await model.cancel(id, endsOn: end) }
            }
        }
        .alert(Text(verbatim: DeleteQuestion.title(deleting?.name)), isPresented: isPresented($deleting), presenting: deleting) { subscription in
            Button("Keep", role: .cancel) {}
            Button("Delete", role: .destructive) { write { try await model.delete(subscription.id) } }
        } message: { _ in
            Text(DeleteQuestion.message)
        }
        .alert("Couldn’t save", isPresented: isPresented($problem)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
        .onChange(of: isGone, initial: true) { _, _ in closeIfNeeded() }
        .onChange(of: ReminderRoute.shared.roomWanted) { _, _ in closeIfNeeded() }
    }

    /// Leave the form in charge of its own dismissal, even if the subscription is gone.
    private func closeIfNeeded() {
        guard isGone || ReminderRoute.shared.isWaitingForRoom, editor == nil, !isDismissingChild else { return }
        if menu != nil {
            $menu.trackingDismissal($isDismissingChild).wrappedValue = nil
        } else if cancelling != nil {
            $cancelling.trackingDismissal($isDismissingChild).wrappedValue = nil
        } else {
            onClose()
        }
    }

    private func closeCancelling() {
        $cancelling.trackingDismissal($isDismissingChild).wrappedValue = nil
    }

    private func childDismissed() {
        isDismissingChild = false
        closeIfNeeded()
    }

    private func content(_ figures: DetailFigures, subscription: Subscription) -> some View {
        VStack(spacing: 0) {
            topRow(figures, subscription: subscription)
            ScrollView {
                VStack(spacing: 0) {
                    if textSize.isAccessibilitySize {
                        title(figures.name)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 20)
                            .padding(.top, 8)
                    }
                    DetailReadout(figures: figures)
                        .padding(.horizontal, 20)
                        .padding(.top, textSize.isAccessibilitySize ? 18 : 28)
                    DetailFacts(figures: figures)
                        .padding(.horizontal, 16)
                        .padding(.top, figures.underPrice == nil ? 24 : 14)
                    history(figures, subscription: subscription)
                        .padding(.top, 20)
                    DetailPrices(figures: figures)
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                    if let reminder = figures.reminder {
                        reminderRow(reminder)
                            .padding(.horizontal, 22)
                            .padding(.top, 14)
                    }
                }
                .padding(.bottom, 20)
                // A tap on anything else puts a lit payment out.
                .contentShape(Rectangle())
                .onTapGesture { picked = nil }
            }
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier("detail-scroll")
            .safeAreaInset(edge: .bottom, spacing: 0) { buttons(figures, subscription: subscription) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomInset = $0 }
    }

    // MARK: Top

    private func topRow(_ figures: DetailFigures, subscription: Subscription) -> some View {
        HStack(spacing: 10) {
            CircleButton(symbol: "xmark", label: "Close") { onClose() }
                .accessibilityIdentifier("detail-close")
            Spacer(minLength: 0)
            SubscriptionIcon(subscription: subscription, size: 32)
            if !textSize.isAccessibilitySize {
                title(figures.name)
            }
            Spacer(minLength: 0)
            CircleButton(symbol: "ellipsis", label: "More", onFrame: { moreFrame = $0 }) {
                openMenu(subscription)
            }
            .accessibilityIdentifier("detail-more")
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }

    private func title(_ name: String) -> some View {
        Text(name)
            .font(DesignSystem.font(.sansMedium, 17))
            .foregroundStyle(DesignSystem.Palette.ink)
            .phoneLineLimit()
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("detail-name")
    }

    // MARK: More

    private func openMenu(_ subscription: Subscription) {
        Panels.withoutAnimation {
            menu = MenuPanelRequest(anchor: moreFrame, title: "More", identifier: "detail-menu", rows: [
                .init(title: "Duplicate") {
                    let copy = model.duplicate(subscription)
                    editor = EditorRoute(original: nil, draft: model.editDraft(copy), copying: subscription)
                },
                subscription.status.isBilling
                    ? .init(title: "Mark as cancelled…") {
                        Panels.withoutAnimation {
                            cancelling = CancelRoute(name: subscription.name, end: model.defaultEnd(for: id))
                        }
                    }
                    : .init(title: "Reactivate") {
                        editor = EditorRoute(original: subscription, draft: model.editDraft(model.reactivated(subscription)))
                    },
                .init(title: "Delete…", isDestructive: true) { deleting = subscription },
            ])
        }
    }

    private func write(_ change: @escaping () async throws -> Void) {
        Task {
            do { try await change() } catch { problem = error.localizedDescription }
        }
    }

    private func isPresented<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding { value.wrappedValue != nil } set: { if !$0 { value.wrappedValue = nil } }
    }

    // MARK: History

    private func history(_ figures: DetailFigures, subscription: Subscription) -> some View {
        let items = figures.history.items
        return VStack(spacing: 7) {
            if items.isEmpty {
                Text("Add the first payment to see the price history.")
                    .font(DesignSystem.font(.sans, 15))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 150)
                    .padding(.horizontal, 32)
            } else {
                DetailHistoryChart(
                    scene: scene(figures, subscription: subscription),
                    items: items,
                    picked: $picked,
                    label: figures.spokenHistory(calendar: model.calendar, locale: locale),
                    text: { figures.text($0, calendar: model.calendar, locale: locale) }
                )
                .frame(height: 150)
                // Its labels sit in the scene's fixed geometry.
                .dynamicTypeSize(...TextScale.chartCap)
                .padding(.horizontal, 4)
            }
            if !items.isEmpty || figures.next != nil {
                legend(figures)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: 16)
                    .padding(.horizontal, 20)
            }
        }
    }

    @ViewBuilder
    private func legend(_ figures: DetailFigures) -> some View {
        let items = figures.history.items
        if let item = figures.history.item(id: picked) {
            Text(figures.text(item, calendar: model.calendar, locale: locale))
                .phoneLabel(size: 11, color: DesignSystem.Palette.ink)
                .monospacedDigit()
                .accessibilityIdentifier("detail-payment")
        } else {
            DetailLegend(
                hasPayments: !items.isEmpty,
                hasToCome: items.contains { $0.state == .toCome },
                next: figures.next.map {
                    ($0, figures.spokenNext ?? "", figures.isNextSoon, items.contains { $0.state == .next })
                }
            )
        }
    }

    private func scene(_ figures: DetailFigures, subscription: Subscription) -> IsoScene {
        switch figures.kind {
        case .yearTrays: .yearTrays(figures.history)
        case .yearStrip: .yearStrip(figures.history)
        case .coinColumns: .coinColumns(figures.history, subscription: subscription)
        }
    }

    // MARK: Bottom

    private func reminderRow(_ reminder: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "bell")
                .phoneSymbol(15, weight: .light)
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .frame(minWidth: 18)
            (Text("Remind ") + Text(reminder).foregroundStyle(DesignSystem.Palette.ink)).phoneLabel()
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "Remind \(reminder)"))
        .accessibilityIdentifier("detail-reminder")
    }

    private func buttons(_ figures: DetailFigures, subscription: Subscription) -> some View {
        HStack(spacing: 10) {
            if let page = figures.accountPage {
                Button { openURL(page) } label: {
                    HStack(spacing: 8) {
                        Text("Account page")
                        Image(systemName: "arrow.up.right").phoneSymbol(12, weight: .medium)
                    }
                }
                .buttonStyle(AppButtonStyle(isPrimary: false))
                .accessibilityLabel("Account page")
                .accessibilityHint("Opens in the browser")
            }
            Button("Edit") { editor = EditorRoute(original: subscription, draft: model.editDraft(subscription)) }
                .buttonStyle(AppButtonStyle(isPrimary: true))
                .accessibilityIdentifier("detail-edit")
        }
        .padding(.horizontal, 16)
        .padding(.top, 24)
        // Where there is no home indicator, off the screen's edge by as much as its sides.
        .padding(.bottom, bottomInset > 0 ? 0 : 16)
        .background {
            LinearGradient(
                stops: [.init(color: DesignSystem.Palette.bg100.opacity(0), location: 0), .init(color: DesignSystem.Palette.bg100, location: 0.3)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        }
    }

    private struct EditorRoute: Identifiable {
        let id = UUID()
        let original: Subscription?
        let draft: SubscriptionDraft
        var copying: Subscription?
    }

    private struct CancelRoute: Identifiable {
        let id = UUID()
        let name: String
        let end: BillingDay
    }
}

// MARK: - Parts

/// The label and the charge with its period, and under it only a foreign currency's charge
/// in the base one, or the rate it lacks.
private struct DetailReadout: View {
    let figures: DetailFigures
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                CategorySquare(category: figures.category)
                Text(figures.category.name)
                    .foregroundStyle(DesignSystem.Palette.ink)
                    .lineLimit(1)
                if let status = figures.status {
                    Text("· \(status)")
                        .foregroundStyle(figures.statusTone == .trial ? DesignSystem.Palette.accent : DesignSystem.Palette.inkDisabled)
                        .lineLimit(1)
                        .fixedSize()
                        .layoutPriority(1)
                }
            }
            .phoneLabel()
            .frame(minHeight: 16)

            HangingLayout(gap: 8) {
                Text(amount)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.2)
                    // Its own height, then the row's: proposed 64 pt, it would shrink to it.
                    .fixedSize(horizontal: false, vertical: true)
                Text(figures.period)
                    .font(DesignSystem.font(.mono, 15))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(height: TextScale.scaled(64, .largeTitle, at: textSize, upTo: TextScale.figureCap))
            .padding(.top, 6)

            if let line = figures.underPrice {
                Text(line)
                    .font(DesignSystem.font(.mono, 13))
                    .tracking(0.26)
                    .monospacedDigit()
                    .foregroundStyle(figures.missingRate == nil ? DesignSystem.Palette.inkMuted : DesignSystem.Palette.warning)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(minHeight: 20)
                    .padding(.top, 2)
            }
        }
        // A big figure: it grows with Larger Text only so far.
        .dynamicTypeSize(...TextScale.figureCap)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: figures.spoken))
        .accessibilityIdentifier("detail-readout")
    }

    /// One text, so that the number and its symbol shrink together.
    private var amount: AttributedString {
        let parts = HomeText.split(figures.amount)
        func piece(_ text: String, _ face: DesignSystem.Face, _ size: CGFloat, _ color: Color, gap: CGFloat = 0) -> AttributedString {
            var result = AttributedString(text)
            result.font = DesignSystem.font(face, size)
            result.foregroundColor = color
            if face == .sans { result.kern = -0.025 * size }
            if gap > 0, let last = result.characters.indices.last { result[last...].kern = gap }
            return result
        }
        var text = AttributedString()
        if figures.isEstimate { text += piece("~", .sans, 60, DesignSystem.Palette.warning) }
        if !parts.prefix.isEmpty { text += piece(parts.prefix, .sans, 28, DesignSystem.Palette.inkMuted, gap: 8) }
        text += piece(parts.number, .sans, 60, DesignSystem.Palette.ink, gap: parts.suffix.isEmpty ? 0 : 8)
        if !parts.suffix.isEmpty { text += piece(parts.suffix, .sans, 28, DesignSystem.Palette.inkMuted) }
        return text
    }

    /// The first view is centred, and the second hangs from its trailing edge on its baseline.
    /// The first takes no more than leaves the second inside, so that both stay whole.
    private struct HangingLayout: Layout {
        let gap: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let hanging = subviews[1].sizeThatFits(.unspecified).width + gap
            let width = proposal.width ?? subviews[0].sizeThatFits(.unspecified).width + 2 * hanging
            return CGSize(width: width, height: subviews[0].sizeThatFits(.init(width: max(0, width - 2 * hanging), height: nil)).height)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            let hanging = subviews[1].dimensions(in: .unspecified)
            let room = ProposedViewSize(width: max(0, bounds.width - 2 * (hanging.width + gap)), height: nil)
            let amount = subviews[0].dimensions(in: room)
            let top = bounds.midY - amount.height / 2
            subviews[0].place(at: CGPoint(x: bounds.midX - amount.width / 2, y: top), proposal: room)
            subviews[1].place(
                at: CGPoint(
                    x: bounds.midX + amount.width / 2 + gap,
                    y: top + amount[.lastTextBaseline] - hanging[.lastTextBaseline]
                ),
                proposal: .unspecified
            )
        }
    }
}

private extension DetailFigures {
    var underPrice: String? { missingRate ?? baseCharge }
}

private struct DetailFacts: View {
    let figures: DetailFigures
    @Environment(\.dynamicTypeSize) private var textSize

    private var layout: AnyLayout {
        textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(FactsLayout())
    }

    var body: some View {
        layout {
            fact(figures.otherTitle, figures.otherAmount, isMissing: figures.isOtherMissing)
            fact("Total spent", figures.spent, isSeparated: true)
            fact("Since", figures.since, isSeparated: true)
        }
        .padding(.vertical, textSize.isAccessibilitySize ? 0 : 15)
        .phoneCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail-facts")
    }

    private func fact(_ title: String, _ value: String, isMissing: Bool = false, isSeparated: Bool = false) -> some View {
        VStack(alignment: textSize.isAccessibilitySize ? .leading : .center, spacing: 4) {
            Text(title)
                .phoneLabel(size: 10.5)
                .frame(minHeight: 16)
            Text(value)
                .font(DesignSystem.font(.mono, 15))
                .tracking(0.3)
                .monospacedDigit()
                .foregroundStyle(isMissing ? DesignSystem.Palette.warning : DesignSystem.Palette.ink)
                .phoneLineLimit()
                .minimumScaleFactor(textSize.isAccessibilitySize ? 1 : 0.6)
                .frame(minHeight: 20)
        }
        .padding(.horizontal, textSize.isAccessibilitySize ? 16 : 8)
        .padding(.vertical, textSize.isAccessibilitySize ? 12 : 0)
        .frame(maxWidth: .infinity, alignment: textSize.isAccessibilitySize ? .leading : .center)
        .overlay(alignment: textSize.isAccessibilitySize ? .top : .leading) {
            if isSeparated {
                Rectangle().fill(DesignSystem.Palette.line)
                    .frame(width: textSize.isAccessibilitySize ? nil : 1, height: textSize.isAccessibilitySize ? 1 : nil)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(value)
    }

    /// Three columns, the middle one widest: a long total fits.
    private struct FactsLayout: Layout {
        private let weights: [CGFloat] = [1, 1.15, 1]

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let width = proposal.width ?? 336
            let height = subviews.map { $0.sizeThatFits(.init(width: width / 3, height: nil)).height }.max() ?? 0
            return CGSize(width: width, height: height)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            var x = bounds.minX
            for (subview, weight) in zip(subviews, weights) {
                let width = bounds.width * weight / weights.reduce(0, +)
                subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: .init(width: width, height: bounds.height))
                x += width
            }
        }
    }
}

private struct DetailPrices: View {
    let figures: DetailFigures
    @Environment(\.dynamicTypeSize) private var textSize

    private func rowLayout(spacing: CGFloat) -> AnyLayout {
        textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: spacing))
    }

    var body: some View {
        VStack(spacing: 0) {
            if let one = figures.onePrice {
                let layout = rowLayout(spacing: 0)
                layout {
                    // On a narrow phone the text shrinks a little, so its date, at the end,
                    // is never cut off.
                    Text(one.text)
                        .font(DesignSystem.font(.sans, 14))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .phoneLineLimit()
                        .minimumScaleFactor(textSize.isAccessibilitySize ? 1 : 0.65)
                    if !textSize.isAccessibilitySize { Spacer(minLength: 8) }
                    if let payments = one.payments {
                        Text(payments)
                            .font(DesignSystem.font(.mono, 13))
                            .tracking(0.26)
                            .foregroundStyle(DesignSystem.Palette.ink)
                            .fixedSize(horizontal: !textSize.isAccessibilitySize, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .largerTextPadding()
                .frame(minHeight: 42)
                .accessibilityElement(children: .combine)
            }
            ForEach(figures.prices) { price in
                let layout = rowLayout(spacing: 8)
                layout {
                    Text(price.start)
                        .font(DesignSystem.font(.sans, 14))
                        .foregroundStyle(price.isCurrent ? DesignSystem.Palette.ink : DesignSystem.Palette.inkMuted)
                        .frame(width: textSize.isAccessibilitySize ? nil : 120, alignment: .leading)
                    Text(price.amount)
                        .font(DesignSystem.font(.mono, 14))
                        .tracking(0.28)
                        .foregroundStyle(DesignSystem.Palette.ink)
                        .minimumScaleFactor(textSize.isAccessibilitySize ? 1 : 0.7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(price.note)
                        .font(DesignSystem.font(.mono, 13))
                        .tracking(0.26)
                        .foregroundStyle(
                            price.direction > 0 ? DesignSystem.Palette.danger
                                : price.direction < 0 ? DesignSystem.Palette.positive : DesignSystem.Palette.inkMuted
                        )
                        .fixedSize(horizontal: !textSize.isAccessibilitySize, vertical: true)
                }
                .monospacedDigit()
                .phoneLineLimit()
                .largerTextPadding()
                .frame(minHeight: 42)
                .overlay(alignment: .top) {
                    if price.id > 0 { Rectangle().fill(DesignSystem.Palette.line).frame(height: 1) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("detail-price-\(price.id)")
            }
        }
        .padding(.horizontal, 19)
        .padding(.vertical, 3)
        .phoneCard()
    }
}

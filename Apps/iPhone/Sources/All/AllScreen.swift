import OboloCore
import SwiftUI

/// Every subscription as a card, filtered and sorted, with a search that a pull reveals.
struct AllScreen: View {
    let model: Library
    @Binding var sortPanel: MenuPanelRequest?
    let onDetail: (Subscription.ID) -> Void
    let onAdd: () -> Void
    let onReactivate: (Subscription.ID) -> Void

    @AppStorage("allSorting") private var sorting = AllSorting()
    @State private var filter = AllFilter.active
    @State private var query = ""
    @State private var showsSearch = false
    /// The list is held pulled past the mark: let go, and the search stays.
    @State private var isPulledForSearch = false
    /// The list is pulled down past its top.
    @State private var isPulling = false
    /// Where the shown field came to rest, in the list's own space: it stays there while the
    /// list scrolls on. `nil` until it has.
    @State private var searchRest: CGFloat?
    /// The field's place in the list's space as laid out, before it is held.
    @State private var searchPlace: CGFloat = 0
    @State private var isScrollIdle = true
    @FocusState private var isTyping: Bool
    @State private var position = ScrollPosition(edge: .top)
    /// Read only by the header itself, so that following a finger redraws nothing else.
    @State private var headerState = AllHeaderState()
    /// The one card swiped open, and where it is on the screen.
    @State private var openCard: Subscription.ID?
    @State private var openFrame: CGRect = .null
    /// Cards on their way out of the list while their write is done.
    @State private var leaving: Set<Subscription.ID> = []
    @State private var cancelling: CancelRoute?
    @State private var deleting: Subscription?
    @State private var problem: String?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn

    /// How far the list is pulled before the search field appears.
    private static let pull: CGFloat = 56
    /// The field and the gap under it: taller with Larger Text.
    @ScaledMetric(relativeTo: .callout) private var searchRoom: CGFloat = 52
    /// The field.
    private var searchHeight: CGFloat { searchRoom - 12 }

    var body: some View {
        let contents = AllContents(ledger: model.ledger, filter: filter, sorting: sorting, query: searched, hiding: leaving)
        Group {
            if !model.isLoaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.loadError {
                LibraryFailure(model: model, error: error)
            } else if model.document.subscriptions.isEmpty {
                nothing
            } else {
                list(contents)
            }
        }
        .background(DesignSystem.Palette.bg100)
        .onChange(of: contents.inactiveCount, initial: true) { _, count in
            if count == 0 { filter = .active }
        }
        #if DEBUG
        .onChange(of: model.isLoaded, initial: true) { _, isLoaded in
            guard isLoaded, let name = UserDefaults.standard.string(forKey: "detail") else { return }
            if let row = model.document.subscriptions.first(where: { $0.name == name }) { onDetail(row.id) }
        }
        .onAppear { if UserDefaults.standard.bool(forKey: "allCancelled") { filter = .inactive } }
        #endif
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.refreshLedger() }
        }
        .sheet(item: $cancelling, onDismiss: closeSwipe) { route in
            CancelSheet(name: route.name, end: route.end, calendar: model.calendar, onKeep: { cancelling = nil }) { end in
                cancelling = nil
                change(route.id, leaves: !isSearching) { try await model.cancel(route.id, endsOn: end) }
            }
        }
        .alert(Text(verbatim: DeleteQuestion.title(deleting?.name)), isPresented: isPresented($deleting), presenting: deleting) { subscription in
            Button("Keep", role: .cancel) { closeSwipe() }
            Button("Delete", role: .destructive) {
                change(subscription.id, leaves: true) { try await model.delete(subscription.id) }
            }
        } message: { _ in
            Text(DeleteQuestion.message)
        }
        .alert("Couldn’t save", isPresented: isPresented($problem)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }

    private var searched: String { showsSearch ? query : "" }
    private var isSearching: Bool { !searched.trimmingCharacters(in: .whitespaces).isEmpty }

    // MARK: List

    /// What a change of cross-fades the list.
    private struct ListKey: Hashable {
        let filter: AllFilter
        let sorting: String
        let isSearching: Bool
    }

    private func list(_ contents: AllContents) -> some View {
        let key = ListKey(filter: filter, sorting: sorting.rawValue, isSearching: isSearching)
        return ScrollView {
            // The old list and the new one over each other while they cross-fade.
            ZStack(alignment: .top) {
                cards(contents)
                    .id(key)
                    .transition(.opacity)
            }
            .animation(.easeOut(duration: 0.18), value: key)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            // Part of the list, just over its first card: hidden under the header until a pull
            // uncovers it, and moving with the list, never on its own.
            .overlay(alignment: .top) {
                let isShown = isPulledForSearch || showsSearch
                searchField(isLive: true)
                    .padding(.horizontal, 16)
                    .padding(.bottom, searchRoom - searchHeight)
                    .background(alignment: .top) { if searchRest != nil { searchGround } }
                    // Over the first card, in the room that is only there while it shows.
                    .alignmentGuide(.top) { [searchRoom] dimensions in dimensions[.top] + searchRoom }
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).minY } action: { place in
                        searchPlace = place
                        if showsSearch, isScrollIdle, searchRest == nil { searchRest = place }
                    }
                    // Once at rest it stays there; pulled down, it goes with the list.
                    .offset(y: searchRest.map { max(0, $0 - searchPlace) } ?? 0)
                    .opacity(isShown ? 1 : 0)
                    .offset(y: isShown || reduceMotion ? 0 : 8)
                    .animation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.2), value: isShown)
                    .allowsHitTesting(showsSearch)
                    .accessibilityHidden(!showsSearch)
            }
        }
        // Let go with the field uncovered: this room makes the list come to rest under it, in
        // the one motion it springs back with.
        .contentMargins(.top, showsSearch ? searchRoom : 0, for: .scrollContent)
        // Before the header: an identifier covers everything inside it.
        .accessibilityIdentifier("subscriptions-list")
        .scrollPosition($position)
        .scrollDismissesKeyboard(.immediately)
        .onScrollGeometryChange(for: AllHeaderSlide.Place.self) { geometry in
            AllHeaderSlide.Place(
                y: geometry.contentOffset.y + geometry.contentInsets.top,
                // The container is what the insets leave of the list's own height.
                end: geometry.contentSize.height - geometry.containerSize.height,
                inset: geometry.contentInsets.top
            )
        } action: { old, new in
            headerState.slide.scroll(from: old, to: new)
            scrolled(to: new.y)
        }
        .onScrollPhaseChange { old, phase in
            if phase == .interacting { closeSwipe() }
            if phase == .idle { headerState.settle() }
            // Let go past the mark: the list comes to rest under the field, in the one motion it
            // springs back with. Let go short of it: the field goes with the list.
            if old == .interacting, phase != .interacting, isPulledForSearch {
                if !showsSearch { reveal(focusing: false) }
                isPulledForSearch = false
            }
            isScrollIdle = phase == .idle
            // Come to rest: that is where it stays.
            if showsSearch, phase == .idle, searchRest == nil { searchRest = searchPlace }
        }
        // With the header gone, the cards run on under the clock, blurred and dimmed by the system.
        .scrollEdgeEffectStyle(.soft, for: .top)
        .safeAreaInset(edge: .top, spacing: 0) {
            header(contents)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerState.slide.height = $0 }
                // Only what is drawn moves: the room it leaves over the first card stays.
                .modifier(AllHeaderSliding(state: headerState))

        }
        .onChange(of: showsSearch || sortPanel != nil || isVoiceOverOn, initial: true) { _, pinned in headerState.pin(pinned) }
        // A tap anywhere but on the open card closes it.
        .simultaneousGesture(
            SpatialTapGesture(coordinateSpace: .global).onEnded { tap in
                if !openFrame.contains(tap.location) { closeSwipe() }
            },
            including: openCard == nil ? .subviews : .all
        )
        .onChange(of: key) { _, _ in
            closeSwipe()
            headerState.show()
            position.scrollTo(edge: .top)
        }
    }

    @ViewBuilder
    private func cards(_ contents: AllContents) -> some View {
        if contents.isEmpty {
            Text(isSearching ? "No results for “\(query.trimmingCharacters(in: .whitespaces))”"
                : filter == .active ? "No active subscriptions." : "Nothing cancelled.")
                .font(DesignSystem.font(.sans, 15))
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, 96)
                .accessibilityIdentifier("all-empty")
        } else {
            LazyVStack(spacing: 6) {
                ForEach(contents.groups) { group in
                    if let category = group.category {
                        AllGroupHeader(
                            category: category, total: group.total, share: group.share,
                            currency: model.document.settings.baseCurrency
                        )
                        .padding(.top, group.id == contents.groups.first?.id ? 2 : 12)
                    } else if let label = group.label {
                        AllDueHeader(label: label, due: group.due, currency: model.document.settings.baseCurrency)
                            .padding(.top, group.id == contents.groups.first?.id ? 2 : 12)
                    }
                    ForEach(group.rows) { row in
                        swipeRow(row, showsCategory: group.category == nil)
                    }
                }
            }
        }
    }

    // MARK: Swipe

    /// A card, and what a swipe to the left uncovers behind it.
    private func swipeRow(_ row: SubscriptionSummary, showsCategory: Bool) -> some View {
        let actions = AllSwipeAction.actions(isBilling: row.status.isBilling)
        // As it was drawn: a tap that closes the open card must not then open this one.
        let isAnyOpen = openCard != nil
        return AllSwipeRow(
            actions: actions,
            isOpen: openCard == row.id,
            onBegin: { if openCard != row.id { closeSwipe() } },
            onRest: { rest in
                switch rest {
                case .closed: if openCard == row.id { openCard = nil }
                case .open: openCard = row.id
                case .full:
                    openCard = row.id
                    perform(.delete, on: row)
                }
            },
            onAction: { perform($0, on: row) },
            onFrame: { openFrame = $0 }
        ) {
            AllCard(
                row: row,
                text: AllCardText(row, sort: sorting.sort, ledger: model.ledger),
                showsCategory: showsCategory,
                onOpen: { if isAnyOpen { closeSwipe() } else { onDetail(row.id) } }
            )
            .accessibilityAction(named: Text(actions[0].spokenTitle)) { perform(actions[0], on: row) }
            .accessibilityAction(named: Text(actions[1].spokenTitle)) { perform(actions[1], on: row) }
        }
        .transition(.opacity)
    }

    private func perform(_ action: AllSwipeAction, on row: SubscriptionSummary) {
        switch action {
        case .cancel:
            cancelling = CancelRoute(id: row.id, name: row.name, end: model.defaultEnd(for: row.id))
        case .reactivate:
            closeSwipe()
            onReactivate(row.id)
        case .delete:
            deleting = row.subscription
        }
    }

    private func closeSwipe() {
        guard openCard != nil else { return }
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.32, dampingFraction: 0.86)) {
            openCard = nil
        }
        openFrame = .null
    }

    /// Writes a change to one card. One that takes it off this list (a delete; a cancel
    /// outside a search) goes at once, the way a list removes a row, and comes back
    /// if the write fails.
    private func change(_ id: Subscription.ID, leaves: Bool, _ write: @escaping () async throws -> Void) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.3)) {
            openCard = nil
            if leaves { leaving.insert(id) }
        }
        openFrame = .null
        Task {
            do {
                try await write()
                leaving.remove(id)
            } catch {
                withAnimation(.smooth(duration: 0.3)) { _ = leaving.remove(id) }
                problem = error.localizedDescription
            }
        }
    }

    private func isPresented<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding { value.wrappedValue != nil } set: { if !$0 { value.wrappedValue = nil } }
    }

    private struct CancelRoute: Identifiable {
        let id: Subscription.ID
        let name: String
        let end: BillingDay
    }

    // MARK: Header

    /// The list of cancelled ones; a search spans both lists.
    private var isCancelledList: Bool { filter == .inactive && !isSearching }

    private func header(_ contents: AllContents) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 0) {
                if isCancelledList {
                    backTitle
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("All")
                            .font(DesignSystem.font(.sansMedium, 26))
                            .tracking(-0.26)
                            .foregroundStyle(DesignSystem.Palette.ink)
                            .fixedSize()
                            .accessibilityAddTraits(.isHeader)
                            // The pull that reveals the search has no VoiceOver gesture.
                            .accessibilityAction(named: "Search") { reveal(focusing: true) }
                        total(contents)
                    }
                    .padding(.leading, 4)
                }
                Spacer(minLength: 12)
                AllSortButton(title: sorting.sort.title(cancelled: isCancelledList), isOpen: sortPanel != nil) { button in
                    openSorts(under: button, cancelledCount: contents.inactiveCount)
                }
            }
            .frame(minHeight: 44)

        }
        .padding(.horizontal, 16)
        // As far up as Home's own bar.
        .padding(.top, -2)
        .padding(.bottom, 12)
    }

    /// What the shown ones cost a month, beside the title. Where it does not fit, its period
    /// goes first, and then it is set smaller.
    private func total(_ contents: AllContents) -> some View {
        let currency = model.document.settings.baseCurrency
        let amount = contents.monthly.total.map { Money.amount($0, currency: currency) } ?? "–"
        let figure = Text(amount).foregroundStyle(DesignSystem.Palette.ink)
        let period = Text(verbatim: " / mo").font(DesignSystem.font(.mono, 12)).foregroundStyle(DesignSystem.Palette.inkMuted)
        return ViewThatFits(in: .horizontal) {
            (figure + period).fixedSize()
            figure.fixedSize()
            figure.minimumScaleFactor(0.4)
        }
        .font(DesignSystem.font(.mono, 17))
        .tracking(0.34)
        .monospacedDigit()
        .lineLimit(1)
        // A big figure: it grows with Larger Text only so far.
        .dynamicTypeSize(...TextScale.figureCap)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(contents.monthly.total.map { HomeText.spokenAmount($0, currency: currency) } ?? "Unknown") a month"))
        .accessibilityIdentifier("all-total")
    }

    /// ‹ Cancelled: back to All.
    private var backTitle: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            filter = .active
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "chevron.left")
                    .phoneSymbol(17, weight: .medium)
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                cancelledTitle.foregroundStyle(DesignSystem.Palette.ink)
            }
            .padding(.leading, 4)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "All subscriptions"))
        .accessibilityIdentifier("all-back")
        // The title, to VoiceOver, beside the button it is part of.
        .overlay(alignment: .trailing) {
            cancelledTitle
                .foregroundStyle(.clear)
                .allowsHitTesting(false)
                .accessibilityAddTraits(.isHeader)
                .accessibilityAction(named: "Search") { reveal(focusing: true) }
        }
    }

    private var cancelledTitle: some View {
        Text("Cancelled")
            .font(DesignSystem.font(.sansMedium, 26))
            .tracking(-0.26)
            .fixedSize()
    }

    private func openSorts(under button: CGRect, cancelledCount: Int) {
        let cancelled = isCancelledList
        var rows = AllSort.allCases.map { sort in
            let isCurrent = sort == sorting.sort
            return MenuPanelRequest.Row(
                title: sort.title(cancelled: cancelled),
                detail: sort.word(reversed: isCurrent && sorting.reversed, cancelled: cancelled),
                isCurrent: isCurrent
            ) { sorting = sorting.picking(sort) }
        }
        // Not a sort: the other list.
        if cancelledCount > 0, !cancelled, !isSearching {
            rows.append(.init(title: "Cancelled", detail: "\(cancelledCount)", leadsOn: true) { filter = .inactive })
        }
        Panels.withoutAnimation {
            sortPanel = MenuPanelRequest(anchor: button, title: "Sort by", identifier: "sort-panel", picks: true, rows: rows)
        }
    }

    // MARK: Search

    /// `isLive` is the one to type in; the other only looks like it.
    private func searchField(isLive: Bool) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .phoneSymbol(15)
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                if isLive { liveField } else {
                    Text(query.isEmpty ? "Search subscriptions" : query)
                        .font(DesignSystem.font(.sans, 16))
                        .foregroundStyle(query.isEmpty ? DesignSystem.Palette.inkDisabled : DesignSystem.Palette.ink)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !query.isEmpty, isLive {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(DesignSystem.Palette.inkMuted)
                            .frame(width: 32, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear text")
                }
            }
            .padding(.leading, 13)
            .padding(.trailing, 6)
            .frame(height: searchHeight)
            .background(Capsule().fill(DesignSystem.Palette.bg200))
            .overlay(Capsule().strokeBorder(DesignSystem.Palette.line, lineWidth: 1))

            Button("Cancel", action: endSearch)
                .font(DesignSystem.font(.sans, 16))
                .foregroundStyle(DesignSystem.Palette.accent)
                .frame(minHeight: 44)
                .buttonStyle(.plain)
        }
    }

    private var liveField: some View {
                TextField("", text: $query, prompt: Text("Search subscriptions").foregroundStyle(DesignSystem.Palette.inkDisabled))
                    .font(DesignSystem.font(.sans, 16))
                    .foregroundStyle(DesignSystem.Palette.ink)
                    .focused($isTyping)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Search subscriptions")
                    .accessibilityIdentifier("all-search")
    }

    /// Under the held field, which hides the results that pass beneath it. From the list's
    /// edge, so that nothing shows past it on either side.
    private var searchGround: some View {
        VStack(spacing: 0) {
            DesignSystem.Palette.bg100.frame(height: searchRoom)
            LinearGradient(colors: [DesignSystem.Palette.bg100, DesignSystem.Palette.bg100.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 12)
        }
        .padding(.horizontal, -16)
        .allowsHitTesting(false)
    }

    /// Pulled past the mark, the field fades in, and stays once the list is let go; pulled back
    /// short of it first, it goes. Scrolled on with nothing in it, it goes.
    private func scrolled(to y: CGFloat) {
        let pulling = y < -8
        if pulling != isPulling { isPulling = pulling }
        if !showsSearch, isPulling || isPulledForSearch {
            let isPast = y < -Self.pull
            if isPast, !isPulledForSearch { UISelectionFeedbackGenerator().selectionChanged() }
            if isPast != isPulledForSearch { isPulledForSearch = isPast }
        } else if y > 24, showsSearch, query.isEmpty, !isTyping {
            endSearch()
        }
    }

    /// Without an animation of its own: where the list is let go, its spring back does it.
    /// Asked for by VoiceOver, it is at rest at once.
    private func reveal(focusing: Bool) {
        searchRest = nil
        if isPulling {
            showsSearch = true
        } else {
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.35)) { showsSearch = true }
        }
        if focusing { isTyping = true }
    }

    private func endSearch() {
        isTyping = false
        withAnimation(.easeOut(duration: 0.2)) {
            showsSearch = false
            searchRest = nil
            query = ""
        }
    }

    // MARK: Nothing to list

    private var nothing: some View {
        VStack(spacing: 6) {
            Text("No subscriptions yet")
                .font(DesignSystem.font(.sansMedium, 17))
                .foregroundStyle(DesignSystem.Palette.ink)
            Text("Everything you add shows up here, with its next date, price and cycle.")
                .font(DesignSystem.font(.sans, 15))
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            Button("Add subscription", action: onAdd)
                .font(DesignSystem.font(.sansMedium, 15))
                .foregroundStyle(DesignSystem.Palette.ink)
                .padding(.horizontal, 18)
                .largerTextPadding()
                .frame(minHeight: 44)
                .overlay(Capsule().strokeBorder(DesignSystem.Palette.lineStrong, lineWidth: 1))
                .contentShape(Capsule())
                .buttonStyle(.plain)
                .padding(.top, 12)
                .accessibilityIdentifier("all-add")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

// MARK: - Parts

/// Where the header is; what moves it is `AllHeaderSlide`.
@MainActor @Observable
private final class AllHeaderState {
    var slide = AllHeaderSlide()

    private static let animation = Animation.easeOut(duration: 0.25)

    func settle() {
        guard slide.rest != slide.hidden else { return }
        withAnimation(Self.animation) { slide.settle() }
    }

    func show() {
        guard slide.hidden > 0 else { return }
        withAnimation(Self.animation) { slide.show() }
    }

    func pin(_ pinned: Bool) {
        guard slide.hidden > 0 else { return slide.pin(pinned) }
        withAnimation(Self.animation) { slide.pin(pinned) }
    }
}

/// Moves with the list; with Reduce Motion it fades at the same points instead. Off the
/// screen, it can be neither tapped nor read. Its ground goes with it, by as much of it as is
/// hidden, and leaves the cards to run on under the clock.
private struct AllHeaderSliding: ViewModifier {
    let state: AllHeaderState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let slide = state.slide
        let isFaded = reduceMotion && slide.hidden > slide.height / 2
        let gone = reduceMotion ? (isFaded ? 1 : 0) : slide.height > 0 ? slide.hidden / slide.height : 0
        ZStack {
            // Its place, whether it is there or not.
            Color.clear.frame(height: slide.height)
            // Not only hidden: what is only hidden can still be found by VoiceOver.
            if !slide.isGone {
                content
                    .opacity(isFaded ? 0 : 1)
                    .allowsHitTesting(!isFaded)
                    .accessibilityHidden(isFaded)
                    .transition(.identity)
            }
        }
        .offset(y: reduceMotion ? 0 : -slide.hidden)
        // What passes under the clock is gone before it gets there.
        .mask(alignment: .top) {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(gone > 0 ? 0 : 1), .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: 14)
                Color.black.padding(.bottom, -20)
            }
        }
        .background(alignment: .top) {
            ZStack(alignment: .top) {
                if reduceTransparency {
                    ground.offset(y: reduceMotion ? 0 : -slide.hidden).opacity(isFaded ? 0 : 1)
                    solid
                } else {
                    ground.offset(y: reduceMotion ? 0 : -slide.hidden).opacity(1 - gone)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : nil, value: isFaded)
    }

    /// Cards go behind it, fading out just under the pills.
    private var ground: some View {
        VStack(spacing: 0) {
            DesignSystem.Palette.bg100
            LinearGradient(colors: [DesignSystem.Palette.bg100, DesignSystem.Palette.bg100.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 12)
        }
        .ignoresSafeArea(edges: .top)
    }

    /// With Reduce Transparency the clock always has the ground behind it.
    private var solid: some View {
        LinearGradient(colors: [DesignSystem.Palette.bg100, DesignSystem.Palette.bg100.opacity(0)], startPoint: .top, endPoint: .bottom)
            .frame(height: 12)
            .background(alignment: .top) {
                Color.clear.frame(height: 0).background(DesignSystem.Palette.bg100.ignoresSafeArea(edges: .top))
            }
    }
}

/// The library could not be read.
struct LibraryFailure: View {
    let model: Library
    let error: String

    var body: some View {
        ContentUnavailableView {
            Label("Couldn’t open your library", systemImage: "exclamationmark.circle")
        } description: {
            Text(error)
        } actions: {
            Button("Try Again") { Task { await model.load() } }
                .buttonStyle(.borderedProminent)
                .tint(DesignSystem.Palette.retry)
                .disabled(model.isBusy)
        }
    }
}

private struct AllSortButton: View {
    let title: String
    let isOpen: Bool
    /// Its frame, in the screen's coordinates.
    let onOpen: (CGRect) -> Void

    @State private var frame: CGRect = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button { onOpen(frame) } label: {
            HStack(spacing: 5) {
                Text(title)
                Image(systemName: "chevron.down")
                    .phoneSymbol(10, weight: .medium)
                    .rotationEffect(.degrees(isOpen ? -180 : 0))
                    .animation(reduceMotion ? nil : Panels.animation, value: isOpen)
            }
            .phoneLabel()
            .lineLimit(1)
            .padding(.horizontal, 12)
            .largerTextPadding()
            .frame(minHeight: 32)
            .overlay(Capsule().strokeBorder(DesignSystem.Palette.lineStrong, lineWidth: 1))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(Text(verbatim: "Sort by \(title)"))
        .accessibilityIdentifier("all-sort")
    }
}

private struct AllGroupHeader: View {
    let category: OboloCore.Category
    let total: Decimal?
    let share: Double?
    let currency: String
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 8) {
            CategorySquare(category: category)
            Text(category.name)
                .font(DesignSystem.font(.sansMedium, 15))
                .foregroundStyle(DesignSystem.Palette.ink)
                .phoneLineLimit()
            Spacer(minLength: 8)
            if let total {
                Text(Money.amount(total, currency: currency, locale: locale))
                    .foregroundStyle(DesignSystem.Palette.ink)
                    .fixedSize()
                if let share {
                    Text(SharePercent.text(share, locale: locale))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .frame(minWidth: 36, alignment: .trailing)
                        .fixedSize()
                }
            }
        }
        .font(DesignSystem.font(.mono, 13))
        .tracking(0.26)
        .monospacedDigit()
        .frame(minHeight: 20)
        .padding(.horizontal, 4)
        .padding(.bottom, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("group-\(category.name)")
    }

    private var spoken: String {
        var parts = [category.name]
        if let total { parts.append("\(HomeText.spokenAmount(total, currency: currency, locale: locale)) a month") }
        if total != nil, let share { parts.append("\(SharePercent.text(share, spoken: true, locale: locale)) of total") }
        return parts.joined(separator: ", ")
    }
}

/// DUE SOON with what it comes to, or LATER.
private struct AllDueHeader: View {
    let label: AllContents.Label
    let due: ConvertedSum?
    let currency: String
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 8) {
            Text(label.rawValue)
            Spacer(minLength: 8)
            if let due {
                Text(due.total.map { Money.amount($0, currency: currency, locale: locale) } ?? "–")
                    .foregroundStyle(due.total == nil ? DesignSystem.Palette.warning : DesignSystem.Palette.ink)
                    .monospacedDigit()
                    .fixedSize()
            }
        }
        .phoneLabel(size: 11)
        .lineLimit(1)
        .frame(minHeight: 16)
        .padding(.horizontal, 4)
        .padding(.bottom, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("group-\(label.rawValue)")
    }

    private var spoken: String {
        guard let due else { return label.rawValue }
        return "\(label.rawValue), \(due.total.map { HomeText.spokenAmount($0, currency: currency, locale: locale) } ?? "total unknown")"
    }
}

/// A category's 8 pt square.
struct CategorySquare: View {
    let category: OboloCore.Category

    var body: some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(DesignSystem.category(category.tint))
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }
}

/// A subscription, or a payment of it, as a card that opens its Detail.
struct AllCard: View {
    let row: SubscriptionSummary
    let text: AllCardText
    let showsCategory: Bool
    let onOpen: () -> Void

    private var isInactive: Bool { !row.status.isBilling }
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        // At the accessibility sizes the price goes under the name, which has the width.
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        Button(action: onOpen) {
            layout {
                HStack(spacing: 12) {
                    SubscriptionIcon(subscription: row.subscription)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(row.name)
                            .font(DesignSystem.font(.sansMedium, 17))
                            .foregroundStyle(isInactive ? DesignSystem.Palette.inkMuted : DesignSystem.Palette.ink)
                            .phoneLineLimit()
                            .frame(minHeight: 22)
                        HStack(spacing: 7) {
                            if showsCategory { CategorySquare(category: row.category) }
                            Text(text.date)
                                .font(DesignSystem.font(.mono, 13))
                                .tracking(0.26)
                                .foregroundStyle(dateColor)
                                .phoneLineLimit()
                        }
                        .frame(minHeight: 18)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                VStack(alignment: textSize.isAccessibilitySize ? .leading : .trailing, spacing: 0) {
                    if textSize.isAccessibilitySize {
                        ViewThatFits(in: .horizontal) {
                            figure
                            VStack(alignment: .leading, spacing: 2) {
                                amount
                                periodText()
                            }
                            .font(DesignSystem.font(.mono, 17))
                            .tracking(0.34)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        figure.frame(minHeight: 22)
                    }
                    if text.note != nil || text.noteIsMissing {
                        Text(text.note ?? "–")
                            .font(DesignSystem.font(.mono, 12))
                            .tracking(0.24)
                            .foregroundStyle(text.noteIsMissing ? DesignSystem.Palette.warning : DesignSystem.Palette.inkMuted)
                            .frame(minHeight: 18)
                    }
                }
                .phoneLineLimit()
                .phoneFixedSize()
                .layoutPriority(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 64)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: row.name))
            .accessibilityValue(text.spoken)
        }
        .buttonStyle(AllCardStyle())
    }

    private var figure: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            amount
            periodText(spaced: true)
        }
        .font(DesignSystem.font(.mono, 17))
        .tracking(0.34)
        .monospacedDigit()
    }

    private var amount: Text {
        let ink = isInactive ? DesignSystem.Palette.inkDisabled : DesignSystem.Palette.ink
        let value = Text(text.amount ?? "–").foregroundStyle(text.amount == nil ? DesignSystem.Palette.warning : ink)
        if text.isEstimate, text.amount != nil {
            let estimate = Text(verbatim: "~").foregroundStyle(DesignSystem.Palette.warning)
            return Text("\(estimate)\(value)")
        }
        return value
    }

    private func periodText(spaced: Bool = false) -> some View {
        Text(verbatim: spaced ? " \(text.period)" : text.period)
            .font(DesignSystem.font(.mono, 12))
            .foregroundStyle(isInactive ? DesignSystem.Palette.inkDisabled : DesignSystem.Palette.inkMuted)
    }

    private var dateColor: Color {
        switch text.dateTone {
        case .soon, .missing: DesignSystem.Palette.warning
        case .plain: DesignSystem.Palette.inkMuted
        case .ended: DesignSystem.Palette.inkDisabled
        }
    }
}

private struct AllCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        configuration.label
            .background(shape.fill(configuration.isPressed ? DesignSystem.Palette.bg300 : DesignSystem.Palette.bg200))
            .overlay(shape.strokeBorder(DesignSystem.Palette.line, lineWidth: 1))
    }
}

import AppKit
import SwiftUI
import OboloCore
#if OBOLO_MAIL_PREVIEW
import OboloImport
#endif

/// The New subscription sheet, in the instrument style.
///
/// Three cards: identity (icon, name, website, category), money (price, price changes,
/// cycle, first payment) and a collapsed More options (status, reminder, account page,
/// notes, price may vary). The footer restates the price per month and per year and holds
/// Cancel and the one orange button.
///
/// Everything it saves goes through `SubscriptionDraft` in OboloCore.
/// In `.edit` the same sheet opens pre-filled, titled
/// "Edit <name>", with Save in place of Add and a last card to mark it cancelled (or
/// reactivate it) and to delete it, asked first in place; this is where price changes
/// are mainly managed.
///
/// The shared draft carries stored fields through an edit, including fields this form does not show.
struct SubscriptionForm: View {
    enum Mode {
        case add(SubscriptionFormPrefill)
        case edit(Subscription, focus: SubscriptionEditorFocus, prefill: SubscriptionFormPrefill? = nil)
        /// New, pre-filled with the copy `AppModel.presentDuplicate` prepared (Duplicate,
        /// from the detail's ⋮, a row's menu or ⌘D).
        case duplicate(Subscription)
    }

    @Bindable var model: AppModel
    let mode: Mode
    let sheetID: WindowSheet.ID
    let onAdded: (Subscription) -> Void
    let onDeleted: () -> Void
    private let reviewLastPayment: Bool

    @State private var draft: SubscriptionDraft
    @State private var hasConfirmedCycle: Bool
    @State private var tracksFromNextRenewal = false
    @FocusState private var focus: Field?
    @State private var isIconOpen = false
    @State private var isCategoryOpen = false
    @State private var isMoreOpen = false
    @State private var isOtherCycle: Bool
    @State private var otherCount: Int = 2
    @State private var otherUnit: OtherUnit = .years
    /// The Delete row has turned into its confirmation.
    @State private var asksDelete = false
    /// "Mark as cancelled" asking when access ends, in place of its row.
    @State private var asksCancel = false
    @State private var cancelEnd: BillingDay
    /// The status fields as they were before "Mark as cancelled", for Reactivate to put
    /// back within the same sheet.
    @State private var beforeCancel: StatusFields?
    /// The change row whose date picker opens by itself.
    @State private var autoOpenChange: UUID?
    /// A logo fetched from the icon popover, shown at once and stored only on Save.
    @State private var fetchedLogo: AppModel.FetchedLogo?
    /// The domain `fetchedLogo` came from: a website changed afterwards fetches again.
    @State private var fetchedLogoDomain: String?
    @State private var logoFetchState: LogoFetchState = .idle
    #if OBOLO_MAIL_PREVIEW
    /// "+ Earlier price" made the oldest row and its date is still to pick.
    @State private var earlierDateUnpicked = false
    /// The earlier prices added while this sheet is open: removing one puts the start
    /// date back as it was.
    @State private var earlierAdded: [PriceCardPresentation.Earlier] = []
    /// The services matching the name typed so far (New only).
    @State private var suggest = ServiceSuggest()
    /// Which of website, category and account page the list filled, and which are the user's.
    @State private var serviceFill: ServiceFill
    /// The panel's keys, while it shows.
    @State private var suggestKeys = ServiceSuggestKeys()
    #endif

    private enum LogoFetchState: Equatable {
        case idle
        case fetching
        case notFound(String)
    }

    enum Field: Hashable { case name, website, price, change(UUID), paymentMethod, account, notes, otherCount }
    enum OtherUnit: String, CaseIterable { case months, years }

    init(
        model: AppModel,
        mode: Mode,
        sheetID: WindowSheet.ID,
        onAdded: @escaping (Subscription) -> Void,
        onDeleted: @escaping () -> Void
    ) {
        self.model = model
        self.mode = mode
        self.sheetID = sheetID
        self.onAdded = onAdded
        self.onDeleted = onDeleted
        if case .add(let prefill) = mode {
            reviewLastPayment = prefill.reviewLastPayment
            _hasConfirmedCycle = State(initialValue: prefill.cycle != nil || (!prefill.reviewLastPayment && !prefill.requiresCycleSelection))
            if let logo = prefill.logoData {
                _fetchedLogo = State(initialValue: AppModel.FetchedLogo(logo: logo, dark: prefill.darkLogoData))
                _fetchedLogoDomain = State(initialValue: Subscription.normalizedDomain(prefill.website))
            }
        } else if case .edit(let subscription, _, let prefill) = mode {
            reviewLastPayment = prefill?.reviewLastPayment ?? false
            _hasConfirmedCycle = State(initialValue: true)
            if subscription.icon == .initial, let logo = prefill?.logoData {
                _fetchedLogo = State(initialValue: AppModel.FetchedLogo(logo: logo, dark: prefill?.darkLogoData))
                _fetchedLogoDomain = State(initialValue: Subscription.normalizedDomain(prefill?.website ?? subscription.website))
            }
        } else {
            reviewLastPayment = false
            _hasConfirmedCycle = State(initialValue: true)
        }

        let draft: SubscriptionDraft
        switch mode {
        case .add(let prefill):
            var template = model.newSubscriptionTemplate()
            // Logo mode by default: the quiet initial until a logo arrives.
            template.icon = .initial
            draft = SubscriptionDraft(template, isNew: true, prefill: prefill, calendar: model.calendar)
        case .edit(let subscription, _, let prefill):
            draft = SubscriptionDraft(subscription, isNew: false, prefill: prefill, calendar: model.calendar)
        case .duplicate(let copy):
            // The copy shows the original's logo. `AppModel.add` gives it its own file on
            // Add, so Cancel leaves no file behind.
            draft = SubscriptionDraft(copy, isNew: false, calendar: model.calendar)
        }
        _draft = State(initialValue: draft)
        #if OBOLO_MAIL_PREVIEW
        if case .add(let prefill) = mode {
            _serviceFill = State(initialValue: ServiceFill(newSheet: draft, prefill: prefill))
        } else {
            _serviceFill = State(initialValue: ServiceFill(opened: ServiceFill.Values(draft), fillable: []))
        }
        #endif
        _cancelEnd = State(initialValue: BillingDay(model.today, calendar: model.calendar))
        _isOtherCycle = State(initialValue: Self.isOther(draft.cycle))

        // An existing 2-year plan opens on Other with "Every 2 Years".
        switch draft.cycle {
        case .everyTwoYears:
            _otherCount = State(initialValue: 2)
            _otherUnit = State(initialValue: .years)
        case .custom(let months):
            let years = months % 12 == 0
            _otherCount = State(initialValue: years ? months / 12 : months)
            _otherUnit = State(initialValue: years ? .years : .months)
        default:
            break
        }

        // More options opens by itself when anything in it differs from the defaults.
        if case .edit(_, _, let prefill) = mode {
            let defaultReminder = model.document.settings.defaultReminderLeadDays
            let reminderIsDefault = draft.reminderLeadDays == nil || draft.reminderLeadDays == defaultReminder
            let differs = draft.status != .active
                || !reminderIsDefault
                || !draft.manageURLText.trimmingCharacters(in: .whitespaces).isEmpty
                || !draft.notes.trimmingCharacters(in: .whitespaces).isEmpty
                || draft.isEstimate
                || prefill?.paymentMethod != nil
            _isMoreOpen = State(initialValue: differs)
        } else if case .add(let prefill) = mode {
            #if OBOLO_MAIL_PREVIEW
            // An Add from Import always carries a status: the drawer stays closed while
            // that is the default, Active, as in a plain Add.
            let opens = (prefill.status ?? .active) != .active || prefill.paymentMethod != nil
            #else
            let opens = prefill.status != nil || prefill.paymentMethod != nil
            #endif
            if opens { _isMoreOpen = State(initialValue: true) }
        }
    }

    private var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    /// The subscription as it was when the sheet opened.
    private var original: Subscription? {
        if case .edit(let subscription, _, _) = mode { return subscription }
        return nil
    }

    private var openingFocus: SubscriptionEditorFocus {
        if case .edit(_, let focus, _) = mode { return focus }
        return .name
    }

    /// The whole form inside the scroll view, to scroll to its end.
    private static let formContentID = "formContent"

    private var title: String {
        guard let original else { return "New subscription" }
        return "Edit \(original.name)"
    }

    private var currency: String { Subscription.normalizedCurrency(draft.currency) }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { reader in
                ScrollView(.vertical) {
                    VStack(spacing: 8) {
                        identityCard
                        #if OBOLO_MAIL_PREVIEW
                        priceCard
                        #else
                        moneyCard
                        #endif
                        moreCard
                        if isEditing { manageCard }
                    }
                    .padding(8)
                    .id(Self.formContentID)
                }
                .scrollIndicators(.automatic)
                // Finish tabbing through the fields before moving to the fixed footer.
                .focusSection()
                // The questions in the last card are taller than the rows they replace,
                // so they open partly under the footer: `reveal` scrolls them into view.
                .onChange(of: asksCancel) { _, asks in
                    if asks { reveal(.cancel, with: reader) }
                }
                .onChange(of: asksDelete) { _, asks in
                    if asks { reveal(.delete, with: reader) }
                }
            }
            footer
        }
        .frame(width: 580, height: 600)
        .background(DS.Palette.bg100)
        #if OBOLO_MAIL_PREVIEW
        // A click on nothing in particular leaves the field being typed in: the cursor and
        // the selection go, and a price is written out in full.
        .onTapGesture { leaveField() }
        #endif
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(DS.Palette.lineStrong, lineWidth: DS.hairline)
        )
        #if OBOLO_MAIL_PREVIEW
        // Above the cards and outside the sheet's click-outside, so a click on a row reaches
        // the row and the Name field keeps the keyboard.
        .overlayPreferenceValue(NameFieldAnchor.self) { anchor in suggestionPanel(under: anchor) }
        .onChange(of: draft.name) { _, _ in nameChanged() }
        .onChange(of: focus) { left, new in focusChanged(from: left, to: new) }
        .onChange(of: suggest.isOpen) { _, open in suggestOpenChanged(open) }
        .onChange(of: isIconOpen || isCategoryOpen) { _, open in if open { suggest.close() } }
        .onChange(of: draftDomain) { _, _ in websiteChanged() }
        .onAppear { suggestAppeared() }
        .onDisappear { suggestKeys.stop() }
        #endif
        // A price stays as typed while its field has focus, and is written out with the
        // currency's fraction digits once the person leaves it: "108,8" → "108,80".
        .onChange(of: focus) { left, _ in
            switch left {
            case .price:
                draft.priceText = SubscriptionDraft.tidied(draft.priceText, currency: draft.currency)
            case .change(let id):
                if let index = draft.priceChanges.firstIndex(where: { $0.id == id }) {
                    let row = draft.priceChanges[index]
                    draft.priceChanges[index].priceText = SubscriptionDraft.tidied(row.priceText, currency: row.currency)
                }
            default:
                break
            }
        }
        .onAppear {
            switch openingFocus {
            case .newPriceChange:
                #if OBOLO_MAIL_PREVIEW
                addNewPrice(opensPicker: true)
                #else
                addPriceChange(opensPicker: true)
                #endif
            case .name:
                Task { @MainActor in focus = .name }
            case .firstPayment:
                break
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    // MARK: - Header and footer

    private var header: some View {
        HStack {
            Text(title)
                .dsStyle(.heading)
                .foregroundStyle(DS.Palette.ink)
                .lineLimit(1)
            Spacer()
            Button(action: close) {
                Image(systemName: "xmark")
            }
            .buttonStyle(DSIconButtonStyle(size: 30))
            .dsFocusRing(Circle())
            .keyboardShortcut(.cancelAction)
            .help("Close")
            .accessibilityLabel("Close")
        }
        .padding(.leading, 22)
        .padding(.trailing, 12)
        .frame(height: 52)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            summary
                .dsLabel()
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button("Cancel", action: close)
                .buttonStyle(DSSecondaryButtonStyle())
                .dsFocusRing(Capsule())

            Button(isEditing ? "Save" : "Add subscription") { submit() }
                .buttonStyle(DSPrimaryButtonStyle())
                .dsFocusRing(Capsule())
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(!hasConfirmedCycle || draft.subscription() == nil || isPriceBlocked)
        }
        .padding(.leading, 16)
        .padding(.trailing, 16)
        .frame(height: 60)
        .overlay(alignment: .top) { Rectangle().fill(DS.Palette.line).frame(height: DS.hairline) }
    }

    private var summary: Text {
        #if OBOLO_MAIL_PREVIEW
        if let blocker = PriceCardPresentation.blocker(draft, earlierUnpicked: earlierDateUnpicked) { return Text(blocker) }
        #endif
        switch draft.priceSummary {
        case .unreadableChange:
            return Text("Price change needs a price")
        case .missingStartingPrice:
            return Text("Price is required")
        case .currentPrice(let amount, let currency):
            guard hasConfirmedCycle else { return Text("Choose a billing cycle") }
            if !draft.status.isBilling { return Text(draft.status.displayName) }
            let monthly = MoneyFormatting.amount(
                Normalizer.monthlyEquivalent(price: amount, cycle: draft.cycle), currency: currency
            )
            let yearly = MoneyFormatting.amount(
                Normalizer.yearlyEquivalent(price: amount, cycle: draft.cycle), currency: currency
            )
            let figures = Text("\(Text.ink(monthly)) / mo · \(Text.ink(yearly)) / yr")
            if draft.status == .trial {
                let until = DateFormatting.dayAndMonth(draft.endDate.startOfDay(in: model.calendar), calendar: model.calendar)
                return Text("Free until \(Text.ink(until)), then \(figures)")
            }
            return figures
        }
    }

    // MARK: - Card 1: identity

    private var identityCard: some View {
        FormCard {
            HStack(spacing: 14) {
                Button { isIconOpen.toggle() } label: {
                    SubscriptionIcon(subscription: previewSubscription, size: 48, unsavedLogo: unsavedLogoImages)
                        .contentShape(SubscriptionIcon.shape(size: 48))
                }
                .buttonStyle(.plain)
                .dsFocusRing(SubscriptionIcon.shape(size: 48))
                .help("Change icon")
                .accessibilityLabel("Change icon")
                .popover(isPresented: $isIconOpen, arrowEdge: .bottom) { iconPopover }

                VStack(alignment: .leading, spacing: 4) {
                    FormLabel("Name", isFocused: focus == .name)
                    TextField("", text: $draft.name, prompt: placeholder("Netflix"))
                        .textFieldStyle(.plain)
                        .font(DSFonts.font(DSFonts.sansRegular, size: 22))
                        .foregroundStyle(DS.Palette.ink)
                        .focused($focus, equals: .name)
                        #if OBOLO_MAIL_PREVIEW
                        .anchorPreference(key: NameFieldAnchor.self, value: .bounds) { $0 }
                        #endif
                }
            }
            .padding(.vertical, 14)
            .formRow()

            FormDivider()

            HStack {
                FormLabel("Website", isFocused: focus == .website)
                TrailingField(text: $draft.websiteText, placeholder: "netflix.com", font: DSFonts.font(DSFonts.monoRegular, size: 14))
                    .focused($focus, equals: .website)
            }
            .frame(height: 46)
            .formRow()

            FormDivider()

            HStack {
                FormLabel("Category", isFocused: isCategoryOpen)
                Spacer()
                Button { isCategoryOpen.toggle() } label: {
                    HStack(spacing: 8) {
                        if let category = model.category(draft.categoryID) {
                            CategoryMarker(category.tint)
                            Text(category.name)
                        }
                        Image(systemName: "chevron.down").font(.system(size: 10))
                            .foregroundStyle(DS.Palette.inkMuted)
                    }
                }
                .buttonStyle(DSSecondaryButtonStyle(height: 30))
                .dsFocusRing(Capsule())
                .popover(isPresented: $isCategoryOpen, arrowEdge: .bottom) { categoryPopover }
            }
            .frame(height: 46)
            .formRow()
        }
    }

    /// The icon button draws the draft's appearance while the person edits other fields.
    private var previewSubscription: Subscription {
        var subscription = model.newSubscriptionTemplate()
        subscription.name = draft.name.isEmpty ? "?" : draft.name
        subscription.icon = draft.icon
        subscription.tint = draft.tint
        return subscription
    }

    /// The fetched logo as images, for the icon button before Save.
    private var unsavedLogoImages: (logo: NSImage, dark: NSImage?)? {
        guard let fetchedLogo, let logo = NSImage(data: fetchedLogo.logo) else { return nil }
        return (logo, fetchedLogo.dark.flatMap(NSImage.init(data:)))
    }

    /// The domain the draft would fetch a logo from, as typed so far.
    private var draftDomain: String? {
        Subscription.normalizedDomain(draft.websiteText) ?? Subscription.normalizedDomain(draft.manageURLText)
    }

    /// The popover's "Fetch logo": fetches now and shows the result on the icon button,
    /// but stores nothing until Save.
    private func fetchLogo(from domain: String) {
        logoFetchState = .fetching
        Task {
            if let found = await model.fetchLogoData(domain: domain) {
                fetchedLogo = found
                fetchedLogoDomain = domain
                if draft.icon.imageFilename == nil { draft.icon = .initial }
                logoFetchState = .idle
            } else {
                logoFetchState = .notFound(domain)
            }
        }
    }

    private var isLetterMode: Bool {
        if case .letter = draft.icon { return true }
        return false
    }

    /// The icon popover, built like the date picker: the Logo |
    /// Letter switch across the top, one cell for the chosen mode, and a mono Done pill.
    private var iconPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            DSSegmentedSwitch(
                options: [(false, "Logo"), (true, "Letter")],
                selection: isLetterMode,
                onSelect: { letter in
                    if letter {
                        if !isLetterMode { draft.icon = .letter(.blue) }
                    } else {
                        draft.icon = .initial
                    }
                },
                accessibilityLabel: "Icon",
                itemHeight: 24,
                itemPadding: 14,
                trackFill: DS.Palette.bg100,
                fillsWidth: true
            )

            if isLetterMode {
                letterGrid
            } else {
                logoCell
            }

            HStack {
                Spacer()
                Button("Done") { isIconOpen = false }
                    .buttonStyle(DSSecondaryButtonStyle(height: 30, mono: true))
                    .dsFocusRing(Capsule())
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 300 - 24)
        .dsPopoverPanel(padding: 12)
    }

    /// Logo mode: where the logo comes from and a Fetch pill, then what happens if there
    /// is none. Without a website there is only that last line.
    private var logoCell: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let domain = draftDomain {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("FROM")
                            .font(DSFonts.font(DSFonts.monoMedium, size: 11))
                            .tracking(0.88)
                            .foregroundStyle(DS.Palette.inkMuted)
                        Text(domain)
                            .font(DSFonts.font(DSFonts.monoRegular, size: 14))
                            .foregroundStyle(DS.Palette.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    // No ellipsis while it runs, as everywhere in the interface. No pill
                    // at all while Fetch logos is off: the line below offers to turn it on.
                    if model.canFetchLogos {
                        Button(fetchTitle(for: domain)) { fetchLogo(from: domain) }
                            .buttonStyle(DSSecondaryButtonStyle(height: 28, mono: true))
                            .dsFocusRing(Capsule())
                            .disabled(logoFetchState == .fetching)
                    }
                }
                Rectangle()
                    .fill(DS.Palette.line)
                    .frame(height: 1)
                    .padding(.vertical, 10)
            }
            Group {
                if model.canFetchLogos {
                    logoNote
                } else {
                    fetchingOffNote
                }
            }
            .font(DSFonts.font(DSFonts.monoRegular, size: 12))
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DS.Palette.bg300))
    }

    private func fetchTitle(for domain: String) -> String {
        switch logoFetchState {
        case .fetching: "Fetching"
        case .notFound(let tried) where tried == domain: "Try again"
        default: "Fetch"
        }
    }

    private var logoNote: Text {
        guard let domain = draftDomain else {
            return Text("Add a website to fetch its logo").foregroundStyle(DS.Palette.inkMuted)
        }
        if logoFetchState == .notFound(domain) {
            return Text("Nothing found on this site").foregroundStyle(DS.Palette.warning)
        }
        return Text("Falls back to the letter").foregroundStyle(DS.Palette.inkMuted)
    }

    /// In place of fetching while Fetch logos is off on this Mac: one quiet line, and a
    /// "Turn on" that allows it (as Settings › General does) and then fetches this
    /// draft's logo, when it has a website.
    private var fetchingOffNote: some View {
        HStack(spacing: 0) {
            Text("Logo fetching is off · ").foregroundStyle(DS.Palette.inkMuted)
            // A text button in `accent`, as Undo is.
            Button {
                model.setFetchLogos(true)
                if let domain = draftDomain { fetchLogo(from: domain) }
            } label: {
                Text("Turn on").foregroundStyle(DS.Palette.accent)
            }
            .buttonStyle(.plain)
            .dsFocusRing(Rectangle())
            .accessibilityHint("Allows Obolo to fetch logos from websites on this Mac.")
        }
    }

    /// Letter mode: the eight colours as 4 × 2 cells, each with the name's initial. The
    /// picked one has a 1pt `ink` ring 2pt outside it.
    private var letterGrid: some View {
        let initial = IconInitial.initial(of: draft.name.isEmpty ? "?" : draft.name)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
            ForEach(LetterColor.allCases, id: \.self) { color in
                let isSelected = draft.icon == .letter(color)
                let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                Button { draft.icon = .letter(color) } label: {
                    Text(initial)
                        .font(DSFonts.font(DSFonts.monoRegular, size: 15))
                        .foregroundStyle(DS.Palette.accentInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(shape.fill(DS.letterColor(color)))
                        .overlay {
                            if isSelected {
                                shape.inset(by: -3).strokeBorder(DS.Palette.ink, lineWidth: 1)
                            }
                        }
                        .contentShape(shape)
                }
                .buttonStyle(.plain)
                .dsFocusRing(shape)
                .accessibilityLabel(color.rawValue.capitalized)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
    }

    /// Category rows show the colour, name and active subscription count. A checkmark marks the selection.
    private var categoryPopover: some View {
        ScrollViewReader { reader in
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                ForEach(model.document.categories.sorted { $0.sortOrder < $1.sortOrder }) { category in
                    let isSelected = category.id == draft.categoryID
                    CategoryListRow(
                        title: category.name,
                        tint: category.tint,
                        trailing: isSelected ? "✓" : "\(model.activeCount(in: category.id))"
                    ) {
                        draft.categoryID = category.id
                        #if OBOLO_MAIL_PREVIEW
                        serviceFill.choose(.category)
                        #endif
                        isCategoryOpen = false
                    }
                    .id(category.id)
                }
            }
            .padding(6)
        }
        .scrollBounceBehavior(.basedOnSize)
        // Opens on the category already picked.
        .onAppear { reader.scrollTo(draft.categoryID, anchor: .center) }
        }
        .frame(width: 230)
        .frame(maxHeight: 34 * 13 + 12)
        .fixedSize(horizontal: false, vertical: true)
        .background(DS.Palette.bg300)
    }

    // MARK: - Card 2: money

    private var moneyCard: some View {
        FormCard {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        FormLabel(draft.priceChanges.isEmpty ? "Price" : "Starting price", isFocused: focus == .price)
                        TextField("", text: $draft.priceText, prompt: placeholder(pricePlaceholder(for: currency)))
                            .textFieldStyle(.plain)
                            .font(DSTextStyle.numLG.font)
                            .foregroundStyle(DS.Palette.ink)
                            .focused($focus, equals: .price)
                    }
                    Spacer()
                    currencyMenu
                }
                if reviewLastPayment {
                    Text("Price from your last payment. Confirm it for future renewals.")
                        .font(.callout)
                        .foregroundStyle(DS.Palette.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 12)
            .formRow()

            ForEach($draft.priceChanges) { $change in
                FormDivider()
                HStack(spacing: 10) {
                    FormLabel("From", isFocused: focus == .change(change.id))
                    DatePill(
                        date: $change.date,
                        today: model.today,
                        calendar: model.calendar,
                        opensOnAppear: change.id == autoOpenChange
                    )
                    Spacer()
                    TrailingField(
                        text: $change.priceText,
                        placeholder: pricePlaceholder(for: change.currency),
                        font: DSFonts.font(DSFonts.monoRegular, size: 17)
                    )
                        .frame(width: 110)
                        .focused($focus, equals: .change(change.id))
                    Text(currencySymbol(for: change.currency))
                        .font(DSFonts.font(DSFonts.monoRegular, size: 17))
                        .foregroundStyle(DS.Palette.inkMuted)
                    Button {
                        draft.priceChanges.removeAll { $0.id == change.id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(DSIconButtonStyle(size: 28))
                    .dsFocusRing(Circle())
                    .help("Remove this price change")
                    .accessibilityLabel("Remove price change")
                }
                .frame(height: 46)
                .formRow()
            }

            FormDivider()

            HStack {
                FormLabel(priceChangesLabel, isFocused: false)
                Spacer()
                Button { addPriceChange() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus").font(.system(size: 11))
                        Text("Add price change")
                    }
                }
                .buttonStyle(DSSecondaryButtonStyle(height: 28, mono: true))
                .dsFocusRing(Capsule())
            }
            .frame(height: 46)
            .formRow()

            FormDivider()

            everyRow

            if isOtherCycle {
                FormDivider()
                otherCycleRow
            }

            FormDivider()

            if draft.status == .active, let next = draft.nextRenewalDate {
                HStack(spacing: 10) {
                    FormLabel("Confirmed next charge", isFocused: false)
                    Spacer()
                    Text(DateFormatting.full(next.startOfDay(in: model.calendar), calendar: model.calendar))
                        .font(.callout)
                    if !draft.hasAnchor {
                        Button("Track from this date") {
                            draft.anchorDate = next
                            draft.hasAnchor = true
                            tracksFromNextRenewal = true
                        }
                        .buttonStyle(DSSecondaryButtonStyle(height: 28))
                        .dsFocusRing(Capsule())
                    }
                }
                .frame(minHeight: 46)
                .formRow()
                FormDivider()
            }

            HStack {
                FormLabel(tracksFromNextRenewal && draft.hasAnchor ? "Tracking starts" : "First payment", isFocused: false)
                Spacer()
                DatePill(
                    date: $draft.anchorDate,
                    isSet: $draft.hasAnchor,
                    allowsClear: true,
                    today: model.today,
                    calendar: model.calendar,
                    opensOnAppear: openingFocus == .firstPayment
                )
            }
            .frame(height: 46)
            .formRow()
            if case .add(let prefill) = mode, prefill.usesPurchaseEmailDate,
               draft.hasAnchor, draft.anchorDate == prefill.anchorDate {
                Text("Suggested from your purchase confirmation email.")
                    .font(.callout)
                    .foregroundStyle(DS.Palette.inkMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 10)
                    .formRow()
            }
        }
    }

    /// The billing cycle's switch.
    private var everyRow: some View {
        HStack {
            FormLabel("Every", isFocused: false)
            Spacer()
            DSSegmentedSwitch(
                options: CycleChoice.allCases.map { ($0, $0.title) },
                selection: hasConfirmedCycle ? cycleChoice : nil,
                onSelect: selectCycle,
                accessibilityLabel: "Billing cycle",
                itemHeight: 24,
                itemPadding: 10,
                trackFill: DS.Palette.bg100
            )
        }
        .frame(height: 46)
        .formRow()
    }

    /// Other's count and unit, under the cycle's switch.
    private var otherCycleRow: some View {
        HStack(spacing: 10) {
            FormLabel("Every", isFocused: focus == .otherCount)
            Spacer()
            TextField("", value: $otherCount, format: .number)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .font(DSFonts.font(DSFonts.monoRegular, size: 17))
                .foregroundStyle(DS.Palette.ink)
                .frame(width: 44)
                .focused($focus, equals: .otherCount)
                .onChange(of: otherCount) { _, _ in applyOtherCycle() }
            DSSegmentedSwitch(
                options: [(OtherUnit.months, "Months"), (.years, "Years")],
                selection: otherUnit,
                onSelect: { otherUnit = $0; applyOtherCycle() },
                accessibilityLabel: "Unit",
                itemHeight: 24,
                itemPadding: 10,
                trackFill: DS.Palette.bg100
            )
        }
        .frame(height: 46)
        .formRow()
    }

    private func pricePlaceholder(for currency: String) -> String {
        SubscriptionDraft.format(0, currency: currency)
    }

    private func currencySymbol(for currency: String) -> String {
        // The symbol as the locale writes it, read off a formatted zero ("0,00 €" → "€").
        let symbol = MoneyFormatting.amount(0, currency: currency)
            .filter { !$0.isNumber && $0 != "," && $0 != "." && !$0.isWhitespace && $0 != "-" }
        return symbol.isEmpty ? currency : symbol
    }

    private var currencyMenu: some View {
        DSMenuPill("\(currency) \(currencySymbol(for: currency))", size: .large,
                   accessibilityLabel: "Currency", accessibilityValue: currency) {
            ForEach(model.currencyChoices, id: \.self) { code in
                Button(code) { draft.setCurrency(code) }
            }
        }
    }

    private var priceChangesLabel: String {
        switch draft.priceChanges.count {
        case 0: "Price changes"
        case 1: "1 price change"
        default: "\(draft.priceChanges.count) price changes"
        }
    }

    /// A new change on the next payment after the latest date on file (the draft's rule, the
    /// phone's too), so it lands on a payment rather than on today.
    private func addPriceChange(opensPicker: Bool = false) {
        let id = draft.addPriceChange(calendar: model.calendar)
        if opensPicker {
            autoOpenChange = id
        } else {
            Task { @MainActor in focus = .change(id) }
        }
    }

    // MARK: Cycle

    /// Common cycles and Other for a custom number of months or years.
    enum CycleChoice: CaseIterable, Hashable {
        case weekly, everyFourWeeks, monthly, quarterly, yearly, other

        var title: String {
            switch self {
            case .weekly: "Weekly"
            case .everyFourWeeks: "4 Weeks"
            case .monthly: "Monthly"
            case .quarterly: "Quarterly"
            case .yearly: "Yearly"
            case .other: "Other"
            }
        }
    }

    private static func isOther(_ cycle: BillingCycle) -> Bool {
        switch cycle {
        case .weekly, .everyFourWeeks, .monthly, .quarterly, .yearly: false
        case .everyTwoYears, .custom: true
        }
    }

    private var cycleChoice: CycleChoice {
        if isOtherCycle { return .other }
        switch draft.cycle {
        case .weekly: return .weekly
        case .everyFourWeeks: return .everyFourWeeks
        case .monthly: return .monthly
        case .quarterly: return .quarterly
        case .yearly: return .yearly
        case .everyTwoYears, .custom: return .other
        }
    }

    private func selectCycle(_ choice: CycleChoice) {
        hasConfirmedCycle = true
        switch choice {
        case .weekly: draft.cycle = .weekly
        case .everyFourWeeks: draft.cycle = .everyFourWeeks
        case .monthly: draft.cycle = .monthly
        case .quarterly: draft.cycle = .quarterly
        case .yearly: draft.cycle = .yearly
        case .other:
            isOtherCycle = true
            applyOtherCycle()
            Task { @MainActor in focus = .otherCount }
            return
        }
        isOtherCycle = false
    }

    /// "Every 2 years" and the like, folded onto the cycles the model already names.
    private func applyOtherCycle() {
        let count = max(1, otherCount)
        let months = otherUnit == .years ? count * 12 : count
        draft.cycle = switch months {
        case 1: .monthly
        case 3: .quarterly
        case 12: .yearly
        case 24: .everyTwoYears
        default: .custom(months: months)
        }
    }

    // MARK: - Card 3: more options

    private var moreCard: some View {
        FormCard {
            Button {
                withAnimation(.easeOut(duration: 0.2)) { isMoreOpen.toggle() }
            } label: {
                HStack(spacing: 10) {
                    FormLabel("More options", isFocused: false)
                    if !isMoreOpen {
                        Text(moreSummary)
                            .dsStyle(.label)
                            .foregroundStyle(DS.Palette.inkDisabled)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11))
                        .foregroundStyle(DS.Palette.inkMuted)
                        .rotationEffect(.degrees(isMoreOpen ? 180 : 0))
                }
                .frame(height: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .dsFocusRing(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .formRow()
            .accessibilityLabel("More options")
            .accessibilityValue(isMoreOpen ? "Expanded" : "Collapsed")

            if isMoreOpen {
                FormDivider()
                HStack {
                    FormLabel("Status", isFocused: false)
                    Spacer()
                    DSSegmentedSwitch(
                        options: statusChoices,
                        selection: selectedStatus,
                        onSelect: selectStatus,
                        accessibilityLabel: "Status",
                        itemHeight: 24,
                        itemPadding: 12,
                        trackFill: DS.Palette.bg100
                    )
                }
                .frame(height: 46)
                .formRow()

                if draft.status == .trial {
                    FormDivider()
                    HStack {
                        FormLabel("Trial ends", isFocused: false)
                        Spacer()
                        DatePill(date: $draft.endDate, isSet: $draft.hasEndDate, allowsClear: true,
                                 isAccent: true, today: model.today, calendar: model.calendar)
                    }
                    .frame(height: 46)
                    .formRow()
                } else if !draft.status.isBilling {
                    FormDivider()
                    HStack {
                        FormLabel("Access ends", isFocused: false)
                        Spacer()
                        DatePill(date: $draft.endDate, isSet: $draft.hasEndDate, allowsClear: true,
                                 today: model.today, calendar: model.calendar)
                    }
                    .frame(height: 46)
                    .formRow()
                    FormDivider()
                    HStack {
                        FormLabel("Billing stopped", isFocused: false)
                        Spacer()
                        DatePill(date: $draft.billingStopDate, isSet: $draft.hasBillingStop, allowsClear: true,
                                 today: model.today, calendar: model.calendar)
                    }
                    .frame(height: 46)
                    .formRow()
                }

                if draft.status.isBilling {
                    FormDivider()
                    HStack {
                        FormLabel("Remind me", isFocused: false)
                        Spacer()
                        // Four segments, and a fifth for a lead that has none of its own.
                        let reminderSwitch = SubscriptionReminderSwitch(
                            stored: draft.reminderLeadDays,
                            defaultLead: model.document.settings.defaultReminderLeadDays
                        )
                        DSSegmentedSwitch(
                            options: reminderSwitch.segments.map { ($0.days, $0.title) },
                            selection: reminderSwitch.selected,
                            onSelect: { draft.reminderLeadDays = $0 },
                            accessibilityLabel: "Remind me",
                            itemHeight: 24,
                            itemPadding: 10,
                            trackFill: DS.Palette.bg100
                        )
                    }
                    .frame(height: 46)
                    .formRow()
                }

                if showsPaymentMethod {
                    FormDivider()
                    textRow("Payment method", text: $draft.paymentMethod, prompt: "Card", field: .paymentMethod, mono: false)
                }

                FormDivider()
                textRow("Account page", text: $draft.manageURLText, prompt: "netflix.com/account", field: .account, mono: true)

                FormDivider()
                textRow("Notes", text: $draft.notes, prompt: "Anything to remember", field: .notes, mono: false)

                FormDivider()
                HStack {
                    FormLabel("Price may vary", isFocused: false)
                    Spacer()
                    Toggle("Price may vary", isOn: $draft.isEstimate)
                        .dsSwitch()
                        .tint(DS.Palette.accent)
                        .help("The price is an estimate: totals that include it show ~")
                }
                .frame(height: 46)
                .formRow()
            }
        }
    }

    private func textRow(_ label: String, text: Binding<String>, prompt: String, field: Field, mono: Bool) -> some View {
        HStack(spacing: 12) {
            FormLabel(label, isFocused: focus == field)
                .fixedSize()
            TrailingField(text: text, placeholder: prompt, font: mono ? DSFonts.font(DSFonts.monoRegular, size: 14) : DSTextStyle.body.font)
                .focused($focus, equals: field)
        }
        .frame(height: 46)
        .formRow()
    }

    /// The reminder as it will apply: the subscription's own, or the default from
    /// Settings when it has none.
    private var reminderDays: Int {
        draft.reminderLeadDays ?? model.document.settings.defaultReminderLeadDays
    }

    private var statusChoices: [(Status, String)] {
        let standard: [(Status, String)] = [(.active, "Active"), (.trial, "Trial")]
        if case .add(let prefill) = mode, prefill.status != nil { return standard + [(.cancelled, "Cancelled")] }
        return draft.status.isBilling ? standard : standard + [(.cancelled, "Cancelled")]
    }

    private var selectedStatus: Status {
        draft.status.isBilling ? draft.status : .cancelled
    }

    private var showsPaymentMethod: Bool {
        switch mode {
        case .add(let prefill): prefill.paymentMethod != nil
        case .edit(let subscription, _, let prefill): !subscription.paymentMethod.isEmpty || prefill?.paymentMethod != nil
        case .duplicate(let subscription): !subscription.paymentMethod.isEmpty
        }
    }

    private func selectStatus(_ status: Status) {
        guard status != selectedStatus else { return }
        if !draft.status.isBilling || !status.isBilling {
            // Dates from the old status do not apply after the transition.
            draft.hasBillingStop = false
            draft.hasEndDate = false
            beforeCancel = nil
        }
        draft.status = status
        if status == .trial, !draft.hasEndDate {
            draft.hasEndDate = true
            let date = model.calendar.date(byAdding: .day, value: 7, to: model.today) ?? model.today
            draft.endDate = BillingDay(date, calendar: model.calendar)
        }
    }

    private var moreSummary: String {
        guard draft.status.isBilling else { return draft.status.displayName }
        return "\(draft.status.displayName) · \(reminderSummary)"
    }

    private var reminderSummary: String {
        switch reminderDays {
        case Subscription.noReminder: "No reminder"
        case 0: "Remind on the day"
        case 1: "Remind 1 day"
        case 7: "Remind 1 week"
        default: "Remind \(reminderDays) days"
        }
    }

    /// A price or a date the preview's price card still needs: the sheet cannot save yet.
    private var isPriceBlocked: Bool {
        #if OBOLO_MAIL_PREVIEW
        return PriceCardPresentation.blocker(draft, earlierUnpicked: earlierDateUnpicked) != nil
        #else
        return false
        #endif
    }

    // MARK: - Save

    private func submit() {
        #if OBOLO_MAIL_PREVIEW
        // ↩ straight from the Name field never leaves it: a name typed out exactly is filled
        // from the list here, by the same rule, and takes the logo the list keeps.
        if isNew, let service = services.service(named: draft.name) {
            fill(from: service, setsName: false)
            websiteChanged()
        }
        #endif
        guard hasConfirmedCycle, !isPriceBlocked, model.activeSheet?.id == sheetID,
              let subscription = draft.subscription() else { return }
        #if OBOLO_MAIL_PREVIEW
        // Import's demo: the sheet is real, the row it saves stays in the demo.
        if original == nil, model.mailImport.keepsDemoRow(subscription, sheetID: sheetID) {
            close()
            return
        }
        #endif
        if let original {
            model.update(subscription)
            // In Logo mode only (a letter or an icon the person chose stays as it is): a
            // logo fetched in the popover is stored now; otherwise a new website, or no
            // usable logo at all (Letter and back drops it), fetches one.
            let websiteChanged = original.effectiveDomain != subscription.effectiveDomain
            if !storeFetchedLogo(for: subscription),
               subscription.effectiveDomain != nil,
               Self.isLogoMode(subscription.icon),
               websiteChanged || model.logoFetchDomain(for: subscription) != nil {
                Task { await model.fetchLogo(for: subscription.id) }
            }
            close()
        } else {
            let copy: Subscription?
            if case .duplicate(let source) = mode { copy = source } else { copy = nil }
            let added = model.add(subscription, copyingHistoryFrom: copy)
            // The logo is fetched from the website once the subscription exists, so
            // Cancel never fetches anything; the row shows the initial until it arrives.
            // A duplicate keeps the original's logo unless its website changed: as in
            // Edit, a new website means a new logo.
            var needsLogo = added.icon == .initial
            if let copy, added.icon.imageFilename != nil {
                needsLogo = copy.effectiveDomain != added.effectiveDomain
            }
            let storedLogo = storeFetchedLogo(for: added)
            close()
            onAdded(added)
            // Re-check after `onAdded`: Import may have already applied its cached logo.
            let alreadyHasLogo = storedLogo || (copy == nil && model.subscription(added.id)?.icon != .initial)
            if !alreadyHasLogo, needsLogo, added.effectiveDomain != nil {
                Task { await model.fetchLogo(for: added.id) }
            }
        }
    }

    private func close() {
        model.dismissSheet(sheetID)
    }

    private static func isLogoMode(_ icon: Icon) -> Bool {
        icon == .initial || icon.imageFilename != nil
    }

    /// Stores the logo fetched in the popover, if there is one, the icon is still in
    /// Logo mode and the website is still the one it came from. `true` once stored.
    private func storeFetchedLogo(for saved: Subscription) -> Bool {
        guard let fetchedLogo, Self.isLogoMode(saved.icon),
              fetchedLogoDomain == Subscription.normalizedDomain(saved.effectiveDomain)
        else { return false }
        return model.applyLogo(fetchedLogo.logo, dark: fetchedLogo.dark, to: saved.id)
    }

    // MARK: - Card 4: cancel or delete (edit only)

    /// The status fields "Mark as cancelled" changes.
    private struct StatusFields {
        var status: Status
        var hasBillingStop: Bool
        var billingStopDate: BillingDay
        var hasEndDate: Bool
        var endDate: BillingDay
    }

    private var statusFields: StatusFields {
        StatusFields(
            status: draft.status,
            hasBillingStop: draft.hasBillingStop,
            billingStopDate: draft.billingStopDate,
            hasEndDate: draft.hasEndDate,
            endDate: draft.endDate
        )
    }

    private func apply(_ fields: StatusFields) {
        draft.status = fields.status
        draft.hasBillingStop = fields.hasBillingStop
        draft.billingStopDate = fields.billingStopDate
        draft.hasEndDate = fields.hasEndDate
        draft.endDate = fields.endDate
    }

    private var isCancelled: Bool { !draft.status.isBilling }

    /// The last card, in Edit only: Mark as cancelled (or Reactivate) and Delete. Both
    /// rows 42pt with a line icon, a label and a hint on the right; Delete turns into its
    /// confirmation in place.
    private var manageCard: some View {
        FormCard {
            if asksCancel {
                CancelPrompt(
                    name: draft.name.trimmingCharacters(in: .whitespaces).isEmpty ? "it" : draft.name,
                    endDate: $cancelEnd,
                    today: model.today,
                    calendar: model.calendar,
                    onKeep: { withAnimation(.easeOut(duration: 0.15)) { asksCancel = false } },
                    onConfirm: {
                        markCancelled(endingOn: cancelEnd)
                        withAnimation(.easeOut(duration: 0.15)) { asksCancel = false }
                    }
                )
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .id(Self.cancelQuestionID)
                .transition(Self.questionFade)
            } else {
                manageRow(
                    icon: isCancelled ? "arrow.uturn.backward" : "nosign",
                    title: isCancelled ? "Reactivate" : "Mark as cancelled",
                    hint: isCancelled ? endsHint : "Keeps history",
                    hintColor: isCancelled ? DS.Palette.warning : DS.Palette.inkDisabled,
                    isDanger: false,
                    action: toggleCancelled
                )
                .transition(Self.questionFade)
            }
            FormDivider()
            if asksDelete {
                deleteConfirmation
                    .transition(Self.questionFade)
            } else {
                manageRow(
                    icon: "trash",
                    title: "Delete subscription",
                    hint: "Removes history",
                    hintColor: DS.Palette.inkDisabled,
                    isDanger: true
                ) {
                    // Only the fade is animated, not the card growing: a scroll view
                    // drops a scroll asked for while its content is still animating, and
                    // the growth is under the footer, out of sight, anyway.
                    asksDelete = true
                }
                .transition(Self.questionFade)
            }
        }
    }

    /// Each row and its question fade into each other in 0.15 s.
    private static let questionFade = AnyTransition.opacity.animation(.easeOut(duration: 0.15))
    /// The Mark as cancelled question, to scroll into view.
    private static let cancelQuestionID = "cancelQuestion"

    /// A question that opens in place of its row in the last card.
    private enum Question { case cancel, delete }

    /// Scrolls the question that just opened into view, in the same 0.15 s as it fades
    /// in, and only as far as needed: nothing moves when it is already in view, and Keep
    /// does not scroll back. The delete question is the last thing in the form, so the
    /// form goes to its end; the Delete row stays under the cancel question, so the form
    /// goes only as far as the question's own bottom, or to its top when it is taller
    /// than the visible part of the form (a very long name).
    private func reveal(_ question: Question, with reader: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.15)) {
            switch question {
            case .cancel: reader.scrollTo(Self.cancelQuestionID)
            case .delete: reader.scrollTo(Self.formContentID, anchor: .bottom)
            }
        }
    }

    /// "Ends 3 Dec", or "Cancelled" when no end date is known.
    private var endsHint: String {
        guard draft.hasEndDate else { return "Cancelled" }
        return "Ends " + DateFormatting.dayAndMonth(draft.endDate.startOfDay(in: model.calendar), calendar: model.calendar)
    }

    /// Applies on Save, like the rest of the form. Cancelling ends access on the next
    /// payment, which will not be charged; Reactivate puts back what was there, or makes
    /// it active with no stop and no end.
    private func toggleCancelled() {
        if isCancelled {
            if let beforeCancel {
                apply(beforeCancel)
                self.beforeCancel = nil
            } else {
                draft.status = .active
                draft.hasBillingStop = false
                draft.hasEndDate = false
                if !draft.hasAnchor {
                    draft.hasAnchor = true
                    draft.anchorDate = BillingDay(model.today, calendar: model.calendar)
                }
            }
        } else {
            // Asks when access ends first (`CancelPrompt`), the next payment by default.
            let today = BillingDay(model.today, calendar: model.calendar)
            cancelEnd = original.map { CancelPrompt.defaultEnd(for: $0.id, model: model) } ?? today
            asksDelete = false
            // Only the fade is animated, as for Delete (`reveal`).
            asksCancel = true
        }
    }

    /// The answer to the prompt. Applies on Save, like the rest of the form.
    private func markCancelled(endingOn end: BillingDay) {
        beforeCancel = statusFields
        let today = BillingDay(model.today, calendar: model.calendar)
        draft.status = .cancelled
        draft.hasBillingStop = true
        draft.billingStopDate = today
        draft.hasEndDate = true
        draft.endDate = max(today, end)
    }

    private func manageRow(
        icon: String,
        title: String,
        hint: String,
        hintColor: Color,
        isDanger: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .regular))
                    .frame(width: 16, height: 16)
                    .foregroundStyle(isDanger ? DS.Palette.danger : DS.Palette.inkMuted)
                Text(title)
                    .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                    .foregroundStyle(isDanger ? DS.Palette.danger : DS.Palette.ink)
                Spacer(minLength: 8)
                Text(hint)
                    .dsStyle(.label)
                    .font(DSFonts.font(DSFonts.monoMedium, size: 10))
                    .foregroundStyle(hintColor)
                    .lineLimit(1)
            }
            .frame(height: 42)
            .padding(.horizontal, 18)
            .contentShape(Rectangle())
        }
        // The highlight fills the card's width at 4% opacity. The card clips its outer corners
        // and keeps the divider between rows straight.
        .buttonStyle(CardRowStyle())
        .dsFocusRing(Rectangle())
        .focusEffectDisabled()
    }

    /// "Delete Claude Max?" with what goes with it, in place of the Delete row.
    private var deleteConfirmation: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(DeletePrompt.title(name: original?.name))
                .font(DSFonts.font(DSFonts.sansMedium, size: 15))
                .foregroundStyle(DS.Palette.ink)
            Text(DeletePrompt.message(for: original?.id, model: model))
                .font(DSFonts.font(DSFonts.sansRegular, size: 13))
                .foregroundStyle(DS.Palette.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button("Keep") {
                    withAnimation(.easeOut(duration: 0.15)) { asksDelete = false }
                }
                .buttonStyle(DSSecondaryButtonStyle(height: 30))
                .dsFocusRing(Capsule())
                Button("Delete") { confirmDelete() }
                    .buttonStyle(DangerFillStyle())
                    .dsFocusRing(Capsule())
            }
            .padding(.top, 8)
        }
        .padding(.vertical, 14)
        .formRow()
    }

    private func confirmDelete() {
        guard model.activeSheet?.id == sheetID, let original else { return }
        model.delete(original.id)
        onDeleted()
    }

    private func placeholder(_ text: String) -> Text {
        Text(text).foregroundStyle(DS.Palette.inkDisabled)
    }
}

// MARK: - Pieces

/// A card in the form: `bg200`, 1pt `line`, 18pt corners (`DS.panelShape`). Rows pad themselves, so the lines between them run edge to edge.
private struct FormCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .dsCard(border: DS.hairline)
    }
}

/// A card row that is a button: `ink` at 4% across the whole row on hover, press and
/// keyboard focus, with square edges (the card clips it to its corners).
private struct CardRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @State private var isHovering = false
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            let lit = configuration.isPressed || isHovering || (isFocused && InputModality.shared.isKeyboard)
            configuration.label
                .background(Rectangle().fill(DS.Palette.ink.opacity(lit ? 0.04 : 0)))
                .animation(.easeOut(duration: 0.1), value: lit)
                .onHover { isHovering = $0 }
        }
    }
}

private struct FormDivider: View {
    var body: some View {
        Rectangle().fill(DS.Palette.line).frame(height: DS.hairline)
    }
}

/// The mono uppercase label; orange while its field has focus, in place of a focus ring.
private struct FormLabel: View {
    let text: String
    let isFocused: Bool

    init(_ text: String, isFocused: Bool) {
        self.text = text
        self.isFocused = isFocused
    }

    var body: some View {
        Text(text)
            .dsStyle(.label)
            .foregroundStyle(isFocused ? DS.Palette.accent : DS.Palette.inkMuted)
            .lineLimit(1)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

private extension View {
    func formRow() -> some View {
        padding(.horizontal, 18)
            .focusEffectDisabled()
    }
}

/// A right-aligned text field whose placeholder is right-aligned too: a plain
/// `TextField` on macOS keeps its prompt on the left whatever the text alignment.
private struct TrailingField: View {
    @Binding var text: String
    let placeholder: String
    let font: Font

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .font(font)
            .foregroundStyle(DS.Palette.ink)
            .lineLimit(1)
            .background(alignment: .trailing) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(font)
                        .foregroundStyle(DS.Palette.inkDisabled)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityLabel(placeholder)
    }
}

/// A date as a pill (calendar icon and mono date) that opens the day picker. Reads
/// "Pick date" while unset; its border turns `ink` while the picker is open.
struct DatePill: View {
    @Binding var date: BillingDay
    /// For a date that may be unset; `.constant(true)` for one that always has a value.
    var isSet: Binding<Bool> = .constant(true)
    /// Offer Clear in the picker (only where an empty date is allowed).
    var allowsClear = false
    var isAccent = false
    let today: Date
    let calendar: Calendar
    /// Open the picker as soon as the pill appears.
    var opensOnAppear = false
    @State private var isOpen = false

    private var localDate: Binding<Date> {
        Binding(
            get: { date.startOfDay(in: calendar) },
            set: { date = BillingDay($0, calendar: calendar) }
        )
    }

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "calendar").font(.system(size: 11))
                Text(isSet.wrappedValue ? DateFormatting.full(localDate.wrappedValue, calendar: calendar) : "Pick date")
                    .font(DSFonts.font(DSFonts.monoRegular, size: 13))
            }
            .foregroundStyle(isAccent ? DS.Palette.accent : isSet.wrappedValue ? DS.Palette.ink : DS.Palette.inkMuted)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Capsule().fill(isAccent ? DS.Palette.accentTint : .clear))
            .overlay(Capsule().strokeBorder(borderColor, lineWidth: DS.hairline))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .dsFocusRing(Capsule())
        .accessibilityLabel(isSet.wrappedValue ? localDate.wrappedValue.formatted(
            Date.FormatStyle(date: .long, time: .omitted, calendar: calendar, timeZone: calendar.timeZone)
        ) : "Pick date")
        .onAppear {
            if opensOnAppear {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    isOpen = true
                }
            }
        }
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            DayPicker(
                date: localDate,
                isSet: isSet,
                allowsClear: allowsClear,
                today: today,
                calendar: calendar,
                onDone: { isOpen = false }
            )
        }
    }

    private var borderColor: Color {
        if isAccent { return DS.Palette.accent }
        return isOpen ? DS.Palette.ink : DS.Palette.lineStrong
    }
}
#Preview("New subscription") {
    let model = AppModel.handoffPreview()
    model.presentAdd()
    return MainWindow(model: model)
}

// MARK: - Danger buttons

/// The confirming Delete: a `danger` fill with dark text.
private struct DangerFillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .dsStyle(.button)
            .foregroundStyle(DS.Palette.dangerInk)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Capsule().fill(DS.Palette.danger).brightness(configuration.isPressed ? -0.08 : 0))
            .contentShape(Capsule())
    }
}

#Preview("Edit subscription") {
    let model = AppModel.handoffPreview { document in
        // A plan with a price history and options set, so the edit form has work to show.
        guard let index = document.subscriptions.firstIndex(where: { $0.name == "NordVPN" }) else { return }
        document.subscriptions[index].priceChanges = [
            PriceChange(effectiveFrom: SampleData.billingDay(2024, 8, 31), price: 79, currency: "EUR")
        ]
        document.subscriptions[index].currentPriceSince = SampleData.billingDay(2026, 8, 31)
        document.subscriptions[index].notes = "Family plan"
    }
    model.section = .all
    if let id = model.document.subscriptions.first(where: { $0.name == "NordVPN" })?.id {
        model.selectSubscriptionRow(id)
        model.presentEdit(id)
    }
    return MainWindow(model: model)
}

#if OBOLO_MAIL_PREVIEW
// MARK: - Card 2 in the preview app: prices newest first

/// The price card of the preview app, the same in Add, Add from Import and Edit: the
/// prices as one list, newest first, then the price buttons, Every and the confirmed next
/// charge. Every word and decision comes from `PriceCardPresentation`; the draft and what
/// it saves are the same as with `moneyCard`.
extension SubscriptionForm {
    private typealias Prices = PriceCardPresentation

    private var priceCard: some View {
        let rows = Prices.rows(draft)
        return FormCard {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 { FormDivider() }
                if row.isCurrent {
                    currentPriceRow(row)
                } else {
                    olderPriceRow(row)
                }
                priceHint(for: row)
            }

            if let buttons = Prices.buttons(draft, earlierUnpicked: earlierDateUnpicked, kind: isEditing ? .edit : .add) {
                FormDivider()
                HStack(spacing: 6) {
                    Spacer()
                    if let quiet = buttons.quiet {
                        Button(quiet.title) { perform(quiet) }
                            .buttonStyle(QuietTextButtonStyle())
                            .dsFocusRing(Capsule())
                    }
                    Button { perform(buttons.pill) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus").font(.system(size: 11))
                            Text(buttons.pill.title)
                        }
                    }
                    .buttonStyle(DSSecondaryButtonStyle(height: 28, mono: true))
                    .dsFocusRing(Capsule())
                }
                .frame(height: 44)
                .formRow()
            }

            FormDivider()
            everyPillRow

            if isOtherCycle {
                FormDivider()
                otherCycleRow
            }

            if draft.status == .active, let next = draft.nextRenewalDate {
                FormDivider()
                HStack(spacing: 10) {
                    FormLabel("Confirmed next charge", isFocused: false)
                    Spacer()
                    Text(DateFormatting.full(next.startOfDay(in: model.calendar), calendar: model.calendar))
                        .font(DSFonts.font(DSFonts.monoRegular, size: 14))
                        .foregroundStyle(DS.Palette.ink)
                }
                .frame(height: 44)
                .formRow()
            }
        }
        // The list stays in date order, so the top row is always the price in force now.
        .onChange(of: draft.priceChanges.map(\.date)) { _, _ in
            let ordered = Prices.ordered(draft.priceChanges)
            if ordered.map(\.id) != draft.priceChanges.map(\.id) { draft.priceChanges = ordered }
        }
    }

    /// Every, as a pill with a menu: the label in the prices' label column, the pill on
    /// the right. Other… keeps its count and unit under the row.
    private var everyPillRow: some View {
        let current: Prices.Every? = hasConfirmedCycle ? Self.every(cycleChoice) : nil
        let pill = Prices.everyPill(current)
        return HStack(spacing: 0) {
            FormLabel("Every", isFocused: false)
                .fixedSize()
                .frame(minWidth: 52, alignment: .leading)
                .padding(.trailing, 10)
            Spacer(minLength: 12)
            DSMenuPill(pill.title, isPlaceholder: !pill.isChosen, accessibilityLabel: "Billing cycle",
                       accessibilityValue: pill.title) {
                ForEach(Array(Prices.everyMenu.enumerated()), id: \.offset) { index, group in
                    if index > 0 { Divider() }
                    ForEach(group, id: \.self) { item in
                        // A toggle draws the menu's check beside the current cycle.
                        Toggle(item.menuTitle, isOn: Binding(
                            get: { current == item },
                            set: { _ in selectCycle(Self.choice(item)) }
                        ))
                    }
                }
            }
        }
        .frame(height: 44)
        .formRow()
    }

    private static func every(_ choice: CycleChoice) -> Prices.Every {
        switch choice {
        case .weekly: .weekly
        case .everyFourWeeks: .fourWeeks
        case .monthly: .monthly
        case .quarterly: .quarterly
        case .yearly: .yearly
        case .other: .other
        }
    }

    private static func choice(_ every: Prices.Every) -> CycleChoice {
        switch every {
        case .weekly: .weekly
        case .fourWeeks: .everyFourWeeks
        case .monthly: .monthly
        case .quarterly: .quarterly
        case .yearly: .yearly
        case .other: .other
        }
    }

    /// The price in force now: the label and date on the left, the big price and the
    /// currency pill on the right.
    private func currentPriceRow(_ row: Prices.Row) -> some View {
        HStack(spacing: 0) {
            priceLabel(row)
            priceDatePill(row)
            removePriceButton(row)
            Spacer(minLength: 12)
            PriceField(
                text: priceBinding(row.source),
                placeholder: pricePlaceholder(for: Prices.currency(row.source, in: draft)),
                font: DSTextStyle.numLG.font,
                height: 40
            )
            .focused($focus, equals: field(for: row.source))
            currencyPill(for: row.source)
                .padding(.leading, 12)
        }
        .frame(height: 56)
        .formRow()
    }

    /// An older price: mono, with the currency symbol muted in the pill's slot.
    private func olderPriceRow(_ row: Prices.Row) -> some View {
        let rowCurrency = Prices.currency(row.source, in: draft)
        return HStack(spacing: 0) {
            priceLabel(row)
            priceDatePill(row)
            removePriceButton(row)
            Spacer(minLength: 12)
            PriceField(
                text: priceBinding(row.source),
                placeholder: pricePlaceholder(for: rowCurrency),
                font: DSFonts.font(DSFonts.monoRegular, size: 17),
                height: 22
            )
            .focused($focus, equals: field(for: row.source))
            Text(currencySymbol(for: rowCurrency))
                .font(DSFonts.font(DSFonts.monoRegular, size: 15))
                .foregroundStyle(DS.Palette.inkMuted)
                .lineLimit(1)
                .frame(minWidth: 34)
                .frame(minWidth: 48, alignment: .leading)
                .padding(.leading, 12)
        }
        .frame(height: 44)
        .formRow()
    }

    /// The label column: just wide enough for SINCE, so the date pills line up close to
    /// the left; PRICE SINCE takes what it needs.
    private func priceLabel(_ row: Prices.Row) -> some View {
        FormLabel(row.label, isFocused: focus == field(for: row.source))
            .fixedSize()
            .frame(minWidth: 52, alignment: .leading)
            .padding(.trailing, 10)
    }

    /// ⊖ right after the date pill, on every row once there are two prices: it keeps clear
    /// of the price column. The date picker's "Remove this price" does the same.
    @ViewBuilder
    private func removePriceButton(_ row: Prices.Row) -> some View {
        if row.isRemovable {
            Button { removePrice(row.source) } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(RemovePriceButtonStyle())
            .dsFocusRing(Circle())
            .padding(.leading, 4)
            .help(Prices.removeTitle)
            .accessibilityLabel(Prices.removeTitle)
        }
    }

    private func priceDatePill(_ row: Prices.Row) -> some View {
        let isFirst = row.source == .first
        let opens: Bool = switch row.source {
        case .first: openingFocus == .firstPayment
        case .change(let id): id == autoOpenChange
        }
        return PriceDatePill(
            date: dateBinding(row.source),
            isSet: dateIsSetBinding(row.source),
            // The first payment may stay unknown, as in today's form.
            allowsClear: isFirst,
            today: model.today,
            calendar: model.calendar,
            opensOnAppear: opens,
            onRemove: row.isRemovable ? { removePrice(row.source) } : nil
        )
    }

    /// The hints today's form shows: under the price now while it comes from the last
    /// payment, and under the first payment while it is the date the email suggested.
    @ViewBuilder
    private func priceHint(for row: Prices.Row) -> some View {
        if row.isCurrent, reviewLastPayment {
            Text("Price from your last payment. Confirm it for future renewals.")
                .font(.callout)
                .foregroundStyle(DS.Palette.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 10)
                .formRow()
        }
        if row.source == .first, case .add(let prefill) = mode, prefill.usesPurchaseEmailDate,
           draft.hasAnchor, draft.anchorDate == prefill.anchorDate {
            Text("Suggested from your purchase confirmation email.")
                .font(.callout)
                .foregroundStyle(DS.Palette.inkMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 10)
                .formRow()
        }
    }

    /// The currency as a 48pt pill, "€ ▾", in the slot the older rows' symbols use.
    private func currencyPill(for source: Prices.Source) -> some View {
        let rowCurrency = Prices.currency(source, in: draft)
        return DSMenuPill(
            currencySymbol(for: rowCurrency),
            size: .symbol,
            accessibilityLabel: "Currency",
            accessibilityValue: rowCurrency
        ) {
            ForEach(model.currencyChoices, id: \.self) { code in
                Button(code) { Prices.setCurrency(code, for: source, in: &draft) }
            }
        }
    }

    // MARK: Bindings

    private func field(for source: Prices.Source) -> Field {
        switch source {
        case .first: .price
        case .change(let id): .change(id)
        }
    }

    private func priceBinding(_ source: Prices.Source) -> Binding<String> {
        switch source {
        case .first:
            return $draft.priceText
        case .change(let id):
            return Binding(
                get: { draft.priceChanges.first { $0.id == id }?.priceText ?? "" },
                set: { text in
                    if let index = draft.priceChanges.firstIndex(where: { $0.id == id }) {
                        draft.priceChanges[index].priceText = text
                    }
                }
            )
        }
    }

    /// The first price's date is the stored first payment; a change's is its own.
    private func dateBinding(_ source: Prices.Source) -> Binding<BillingDay> {
        switch source {
        case .first:
            return $draft.anchorDate
        case .change(let id):
            return Binding(
                get: { draft.priceChanges.first { $0.id == id }?.date ?? draft.anchorDate },
                set: { day in
                    if let index = draft.priceChanges.firstIndex(where: { $0.id == id }) {
                        draft.priceChanges[index].date = day
                    }
                }
            )
        }
    }

    private func dateIsSetBinding(_ source: Prices.Source) -> Binding<Bool> {
        switch source {
        case .first:
            // "Pick date" while the first payment is unknown, or an earlier price waits for its own.
            return Binding(
                get: { Prices.isDatePicked(.first, in: draft, earlierUnpicked: earlierDateUnpicked) },
                set: { isSet in
                    draft.hasAnchor = isSet
                    if isSet { earlierDateUnpicked = false }
                }
            )
        case .change:
            // A change always has its date.
            return .constant(true)
        }
    }

    // MARK: Actions

    private func perform(_ action: Prices.Action) {
        switch action {
        case .earlierPrice: addEarlierPrice()
        case .newPrice: addNewPrice()
        }
    }

    /// "+ Earlier price": every price keeps its date, and an empty row below asks for the
    /// earlier price and the day it started.
    private func addEarlierPrice() {
        draft.priceText = SubscriptionDraft.tidied(draft.priceText, currency: draft.currency)
        apply(Prices.addingEarlierPrice(to: draft, added: earlierAdded), opensPicker: false)
    }

    /// "+ New price": an empty big field from the next charge; the old price moves down.
    private func addNewPrice(opensPicker: Bool = false) {
        apply(Prices.addingNewPrice(to: draft, earlierUnpicked: earlierDateUnpicked, earlierAdded: earlierAdded,
                                    today: model.today, calendar: model.calendar),
              opensPicker: opensPicker)
    }

    private func apply(_ change: Prices.Change, opensPicker: Bool) {
        draft = change.draft
        earlierDateUnpicked = change.earlierUnpicked
        earlierAdded = change.earlierAdded
        if opensPicker, case .change(let id) = change.focus {
            autoOpenChange = id
        } else {
            let target = field(for: change.focus)
            Task { @MainActor in focus = target }
        }
    }

    // MARK: Services (New only)

    /// The sheet is a New subscription (also from Import); never Edit or Duplicate.
    private var isNew: Bool {
        if case .add = mode { return true }
        return false
    }

    private var services: ServiceCatalog { model.mailImport.services }

    /// The panel under the Name field, while it is open.
    @ViewBuilder
    private func suggestionPanel(under anchor: Anchor<CGRect>?) -> some View {
        if isNew, suggest.isOpen, let anchor {
            GeometryReader { proxy in
                let field = proxy[anchor]
                ServiceSuggestPanel(
                    rows: suggest.rows,
                    highlighted: suggest.highlighted,
                    category: { model.category(ServiceCatalog.categoryID(for: $0.category, in: model.document.categories)) },
                    logo: { model.mailImport.serviceLogos.images(for: $0) },
                    onHover: { suggest.hover($0) },
                    onPick: { index in
                        if let service = suggest.click(index) { fill(from: service, setsName: true) }
                    }
                )
                // Its left edge under the name's first letter, just below the field.
                .offset(x: field.minX, y: field.maxY + 10)
            }
        }
    }

    /// Fills the name (from a pick) and the website, category and account page the user has
    /// not made their own, by `ServiceFill`'s rule.
    private func fill(from service: ServiceCatalog.Service, setsName: Bool) {
        let categoryID = ServiceCatalog.categoryID(for: service.category, in: model.document.categories)
        (draft, serviceFill) = serviceFill.applying(service, categoryID: categoryID, to: draft, setsName: setsName)
    }

    /// The Name field changed while it had focus: the panel follows what was typed.
    private func nameChanged() {
        guard isNew, focus == .name else { return }
        suggest.typed(draft.name, in: services)
    }

    /// Focus moved. Leaving Name closes the panel, and a name that is a service's exactly
    /// fills what the user has not made their own.
    private func focusChanged(from left: Field?, to new: Field?) {
        guard isNew, left == .name, new != .name else { return }
        suggest.close()
        if let service = services.service(named: draft.name) { fill(from: service, setsName: false) }
    }

    /// A key while the panel shows: true when the panel used it.
    private func suggestKey(_ key: ServiceSuggest.Key) -> Bool {
        guard isNew, focus == .name else { return false }
        switch suggest.press(key, typed: draft.name) {
        case .passOn: return false
        case .handled: return true
        case .pick(let service):
            fill(from: service, setsName: true)
            return true
        }
    }

    /// The panel opened or closed: its keys go to it only while it shows.
    private func suggestOpenChanged(_ open: Bool) {
        if open {
            suggestKeys.start { suggestKey($0) }
        } else {
            suggestKeys.stop()
        }
    }

    /// The website changed: a logo the service list keeps for it is shown at once, with no
    /// request. Anything else is fetched after Save, as before.
    private func websiteChanged() {
        guard isNew, let domain = draftDomain, fetchedLogoDomain != domain, Self.isLogoMode(draft.icon),
              let cached = model.mailImport.serviceLogos.logo(for: domain) else { return }
        fetchedLogo = AppModel.FetchedLogo(logo: cached.data.logo, dark: cached.data.dark)
        fetchedLogoDomain = domain
    }

    /// The sheet opened: a New one starts the service logo prefetch (once per launch).
    private func suggestAppeared() {
        guard isNew else { return }
        model.mailImport.startServiceLogos(model)
        websiteChanged()
    }

    /// A click on the sheet outside every control. One that lands in a text field is that
    /// field's own, whatever the gesture says.
    private func leaveField() {
        if let event = NSApp.currentEvent,
           let hit = event.window?.contentView?.hitTest(event.locationInWindow),
           hit is NSText || hit is NSTextField {
            return
        }
        focus = nil
    }

    /// "Remove this price", from the ⊖ or a row's date picker.
    private func removePrice(_ source: Prices.Source) {
        if focus == field(for: source) { focus = nil }
        (draft, earlierDateUnpicked, earlierAdded) = Prices.removing(source, from: draft, earlierUnpicked: earlierDateUnpicked,
                                                                    added: earlierAdded)
    }
}

/// A price, right-aligned in a field of a set height. Not single-line mode (`lineLimit(1)`):
/// with a large font that mode draws the text above the field, cut off by the card's edge.
private struct PriceField: View {
    @Binding var text: String
    let placeholder: String
    let font: Font
    let height: CGFloat

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .font(font)
            .foregroundStyle(DS.Palette.ink)
            .frame(height: height)
            // The field's own prompt ignores the alignment and sits on the left: this one
            // is drawn where the price will be.
            .background(alignment: .trailing) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(font)
                        .foregroundStyle(DS.Palette.inkDisabled)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityLabel(placeholder)
    }
}

/// The ⊖ that removes a price: a 16pt glyph in a 26pt circle, `inkDisabled` at rest and
/// `danger` on hover, so it stays quiet beside the date.
private struct RemovePriceButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label(configuration: configuration)
    }

    private struct Label: View {
        let configuration: ButtonStyleConfiguration
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(isHovering || configuration.isPressed ? DS.Palette.danger : DS.Palette.inkDisabled)
                .frame(width: 26, height: 26)
                .contentShape(Circle())
                .onHover { isHovering = $0 }
        }
    }
}

/// A quiet text button: mono, `inkMuted`, no border; `ink` on hover.
private struct QuietTextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label(configuration: configuration)
    }

    private struct Label: View {
        let configuration: ButtonStyleConfiguration
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .dsStyle(.column)
                .foregroundStyle(isHovering || configuration.isPressed ? DS.Palette.ink : DS.Palette.inkMuted)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .contentShape(Capsule())
                .onHover { isHovering = $0 }
        }
    }
}
#endif

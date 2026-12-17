import OboloCore
import OboloImport
import SwiftUI
import UIKit

/// New and Edit: one form over the draft both apps share.
struct SubscriptionFormSheet: View {
    enum Field: Hashable {
        case name, website, amount, count, account, notes, rate
        case price(SubscriptionDraft.PriceTarget)
    }

    let model: Library
    let original: Subscription?
    /// What a new one is a copy of.
    let copying: Subscription?
    /// Opened to fill in what is missing, which is marked until it has a value.
    let marksMissing: Bool
    /// Invoked right after Save writes the subscription (for example `MailImport.sheetSaved`).
    let onSaved: ((Subscription) -> Void)?

    @State private var rate = FormRate()
    @State private var draft: SubscriptionDraft
    @State private var logo: FormLogo
    @State private var cycle: FormCycle
    @State private var isMoreOpen: Bool
    @State private var suggest = ServiceSuggest()
    @State private var serviceFill: ServiceFill
    /// The price the large amount edits, held while it is being typed.
    @State private var typedTarget: SubscriptionDraft.PriceTarget?
    @State private var panel: FormPanel?
    @State private var isPanelActive = false
    @State private var wantsCustomCountFocus = false
    @State private var hasPresented = false
    /// The date whose wheels are open.
    @State private var openDay: FormDay?
    @State private var dayOpening: UUID?
    @State private var dayToReveal: FormDay?
    @State private var hasKeyboard = false
    @State private var frames: [FormPanel.Anchor: CGRect] = [:]
    @State private var confirmsDiscard = false
    @State private var restoringPayments = 0
    @State private var isSaving = false
    @State private var isSaved = false
    @State private var isFetchingRate = false
    @State private var problem: String?
    @FocusState private var focus: Field?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let initialDraft: SubscriptionDraft
    private let initialCycle: FormCycle
    private let initialLogo: FormLogo.Found?

    init(
        model: Library,
        original: Subscription?,
        draft: SubscriptionDraft,
        copying: Subscription? = nil,
        prefill: SubscriptionFormPrefill? = nil,
        marksMissing: Bool = false,
        onSaved: ((Subscription) -> Void)? = nil
    ) {
        self.model = model
        self.marksMissing = marksMissing
        self.original = original
        self.copying = copying
        self.onSaved = onSaved
        initialDraft = draft
        initialCycle = FormCycle(draft.cycle)
        let formLogo = FormLogo(
            fetcher: model.logoFetcher, original: original ?? copying, prefill: prefill,
            syncedVersion: original.flatMap { model.syncedLogoVersion(for: $0.id) }
        )
        initialLogo = formLogo.logo(for: draft)
        _draft = State(initialValue: draft)
        _logo = State(initialValue: formLogo)
        _cycle = State(initialValue: FormCycle(draft.cycle))
        if original == nil, copying == nil {
            _serviceFill = State(initialValue: ServiceFill(newSheet: draft, prefill: prefill))
        } else {
            _serviceFill = State(initialValue: ServiceFill(opened: ServiceFill.Values(draft), fillable: []))
        }
        let isFilled = original != nil || copying != nil || prefill != nil
        _isMoreOpen = State(initialValue: isFilled && draft.opensMoreOptions(
            defaultReminder: model.document.settings.defaultReminderLeadDays
        ))
    }

    private var today: BillingDay { BillingDay(model.ledger.today, calendar: model.calendar) }
    private var target: SubscriptionDraft.PriceTarget { typedTarget ?? draft.priceTarget(today: today) }
    private var isDirty: Bool { draft != initialDraft || cycle != initialCycle || !rate.isEmpty || logo.logo(for: draft) != initialLogo }
    private var supportsServiceSuggestions: Bool { original == nil && copying == nil }
    private var originalWasDeleted: Bool {
        original.map { model.subscription($0.id) == nil } ?? false
    }
    /// The currency of today's price.
    private var currency: String { Subscription.normalizedCurrency(draft.currency(at: target)) }
    private var asksRate: Bool { model.document.rates.canSetProvisionalRate(for: currency) }
    private var showsRateRow: Bool { asksRate && !rate.hasAutomaticRate(currency, base: model.document.rates.base) }
    private var rateLookupKey: String {
        guard asksRate, model.document.settings.autoUpdateRates else { return "" }
        return "\(model.document.rates.base):\(currency)"
    }

    /// The draft as it would be saved, or `nil` while something is missing.
    private var prepared: SubscriptionDraft? {
        guard !originalWasDeleted, let repeats = cycle.cycle else { return nil }
        var result = draft
        result.cycle = repeats
        return result.subscription() == nil ? nil : result
    }

    var body: some View {
        VStack(spacing: 0) {
            topRow
            ScrollViewReader { fields($0) }
        }
        .phoneSheet()
        .disabled(isSaving)
        .sheetDismissal(isBlocked: isDirty || isSaving, onPresented: { hasPresented = true }) { askToClose() }
        .onAppear {
            if original == nil, copying == nil {
                model.mailImport.startServiceLogos(model)
                if draft.name.isEmpty { focus = .name }
            }
        }
        .onChange(of: draft.name) { _, name in
            guard supportsServiceSuggestions, focus == .name else { return }
            suggest.typed(name, in: model.mailImport.services)
        }
        .task(id: rateLookupKey) {
            await fetchRateIfNeeded()
        }
        .onChange(of: focus) { left, now in focusMoved(from: left, to: now) }
        .onChange(of: cycle) { _, next in
            if let repeats = next.cycle { draft.cycle = repeats }
        }
        .onChange(of: originalWasDeleted && !isSaving, initial: true) { _, wasDeleted in
            // An open picker or save alert must finish before the form can present an alert.
            if wasDeleted { closeIfDeleted() }
        }
        // Closed without saving: nothing is waiting for the logo any more.
        .onDisappear { if !isSaved { logo.cancel() } }
        .formPanels($panel, draft: $draft, cycle: $cycle, logo: logo, storedIcon: initialDraft.icon, model: model, onDismiss: panelDismissed) {
            if !originalWasDeleted { wantsCustomCountFocus = true }
        }
        .alert("Include past payments?", isPresented: Binding {
            restoringPayments > 0
        } set: { if !$0 { restoringPayments = 0 } }) {
            Button("Include payments", action: save)
            Button("Keep editing", role: .cancel) {}
        } message: {
            let payments = restoringPayments == 1 ? "1 past payment" : "\(restoringPayments) past payments"
            Text("This schedule adds \(payments) to your history. If billing paused, keep this subscription cancelled and add a new one for the restart.")
        }
        .alert("Discard changes?", isPresented: $confirmsDiscard) {
            Button("Discard", role: .destructive) { dismiss() }
            Button("Keep editing", role: .cancel) {}
        } message: {
            if originalWasDeleted { Text("This subscription was deleted. Your changes can’t be saved.") }
        }
        .alert("Couldn’t save", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }

    private func fields(_ reader: ScrollViewProxy) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                identity
                if suggest.isOpen { serviceSuggestions }
                price
                mainCard
                if !draft.priceChanges.isEmpty { pricesCard }
                moreOptions
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 32)
            // A tap between the rows puts the keyboard away.
            .contentShape(Rectangle())
            .onTapGesture { focus = nil }
        }
        .scrollDismissesKeyboard(.interactively)
        .overlay(alignment: .top) {
            LinearGradient(colors: [DesignSystem.Palette.bg100, DesignSystem.Palette.bg100.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 12)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("form-scroll")
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in hasKeyboard = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in hasKeyboard = false }
        .onChange(of: hasKeyboard ? nil : dayToReveal) { _, day in
            guard let day else { return }
            dayToReveal = nil
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { reader.scrollTo(day) }
        }
        .onChange(of: hasPresented) { _, isPresented in
            guard isPresented, marksMissing else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { reader.scrollTo(asksRate ? Mark.rate : Mark.firstPayment) }
        }
    }

    // MARK: Top

    private var topRow: some View {
        ZStack {
            Text(original == nil ? "New subscription" : "Edit")
                .font(DesignSystem.font(.sansMedium, 17))
                .foregroundStyle(DesignSystem.Palette.ink)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("form-title")
            HStack {
                CircleButton(symbol: "xmark", label: "Close", action: askToClose)
                    .accessibilityIdentifier("form-close")
                Spacer()
                Button(original == nil ? "Add" : "Save", action: requestSave)
                    .buttonStyle(FormSaveStyle())
                    .disabled(prepared == nil)
                    .accessibilityIdentifier("form-save")
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }

    private func askToClose() {
        guard !isSaving else { return }
        focus = nil
        if isDirty { confirmsDiscard = true } else { dismiss() }
    }

    private func closeIfDeleted() {
        guard originalWasDeleted, !isSaving, !isSaved, !isPanelActive, problem == nil else { return }
        askToClose()
    }

    private func requestSave() {
        guard !isSaving, let prepared else { return }
        if let original {
            let count = model.paymentsToRestore(prepared, replacing: original)
            if count > 0 {
                focus = nil
                restoringPayments = count
                return
            }
        }
        save()
    }

    private func save() {
        guard !isSaving, let prepared else { return }
        focus = nil
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                if model.canFetchLogos { logo.websiteSettled(prepared) }
                let base = model.document.rates.base
                let typedRate = asksRate ? rate.value(currency, base: base).map { (currency: currency, base: base, value: $0) } : nil
                let autoRate = asksRate && typedRate == nil
                    ? rate.fetched(currency, base: base).map { (currency: currency, base: base, value: $0.value, asOf: $0.asOf) }
                    : nil
                // What goes in with the save, and the lookup still under way as it starts: one
                // that ends while the library writes is no longer fetching after it.
                let withSave = logo.logo(for: prepared)
                let pending = logo.lookupUnderWay(for: prepared)
                let saved = try await model.save(
                    prepared, replacing: original, copying: copying, logo: withSave, rate: typedRate, automaticRate: autoRate
                )
                isSaved = true
                onSaved?(saved)
                // One still being looked up arrives after the form has closed.
                if let pending {
                    Task { [logo, model, original] in
                        await pending.value
                        if let found = logo.foundLater(for: prepared, saved: withSave) {
                            await model.applyFormLogo(found, to: saved, from: prepared, replacing: original)
                        }
                    }
                }
                dismiss()
            } catch {
                if !originalWasDeleted { problem = error.localizedDescription }
            }
        }
    }

    /// A price stays as typed while its field is on, and is written out once it is left.
    private func focusMoved(from left: Field?, to now: Field?) {
        switch left {
        case .name:
            suggest.close()
        case .amount:
            draft.tidyPrice(at: target)
            typedTarget = nil
        case .price(let target): draft.tidyPrice(at: target)
        case .website: if model.canFetchLogos { logo.websiteSettled(draft) }
        default: break
        }
        if now != nil { fold() }
        if now == .amount { typedTarget = draft.priceTarget(today: today) }
    }

    // MARK: Dates

    /// The row was tapped: its wheels open, or fold.
    private func toggle(_ day: FormDay) {
        guard openDay != day else { return fold() }
        focus = nil
        if draft[day: day] == nil { draft[day: day] = today }
        let opening = UUID()
        dayOpening = opening
        dayToReveal = nil
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2), completionCriteria: .removed) {
            openDay = day
        } completion: {
            guard dayOpening == opening else { return }
            dayOpening = nil
            dayToReveal = day
        }
    }

    private func fold() {
        guard openDay != nil else { return }
        dayOpening = nil
        dayToReveal = nil
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { openDay = nil }
    }

    @ViewBuilder
    private func wheels(_ day: FormDay) -> some View {
        if openDay == day {
            FormDayWheels(
                day: $draft[day: day], isOptional: day.isOptional, today: today, calendar: model.calendar, onFold: fold
            )
            .id(day)
            .transition(.opacity)
        }
    }

    // MARK: Panels

    private func show(_ kind: FormPanel.Kind, at anchor: FormPanel.Anchor) {
        guard !isPanelActive else { return }
        focus = nil
        fold()
        isPanelActive = true
        Panels.withoutAnimation { panel = FormPanel(kind: kind, anchor: frames[anchor] ?? .zero) }
    }

    private func panelDismissed() {
        isPanelActive = false
        closeIfDeleted()
    }

    private func track(_ anchor: FormPanel.Anchor) -> (CGRect) -> Void {
        { frames[anchor] = $0 }
    }

    // MARK: Identity

    private var shown: Subscription {
        var subscription = original ?? copying ?? Subscription(
            name: "", categoryID: draft.categoryID, price: 0, currency: draft.currency, cycle: .monthly
        )
        subscription.name = draft.name
        subscription.icon = draft.icon
        subscription.status = .active
        return subscription
    }

    private var identity: some View {
        HStack(spacing: 16) {
            Button { show(.icon(shown), at: .icon) } label: {
                SubscriptionIcon(subscription: shown, size: 56, unsaved: logo.logo(for: draft))
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { track(.icon)($0) }
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "pencil")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(DesignSystem.Palette.ink)
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(DesignSystem.Palette.bg300))
                            .padding(2)
                            .background(Circle().fill(DesignSystem.Palette.bg100))
                            .offset(x: 5, y: 5)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Change icon")
            .accessibilityIdentifier("form-icon")
            TextField("", text: $draft.name, prompt: Text("Name").foregroundStyle(DesignSystem.Palette.inkDisabled))
                .font(DesignSystem.font(.sansMedium, 24))
                .tracking(-0.24)
                .foregroundStyle(DesignSystem.Palette.ink)
                .tint(DesignSystem.Palette.accent)
                .textContentType(.organizationName)
                .textInputAutocapitalization(.words)
                .submitLabel(.done)
                .focused($focus, equals: .name)
                .frame(minHeight: 44)
                .accessibilityLabel("Name")
                .accessibilityIdentifier("form-name")
        }
        .padding(.horizontal, 4)
    }

    private var serviceSuggestions: some View {
        FormCard {
            ForEach(Array(suggest.rows.enumerated()), id: \.offset) { index, row in
                let categoryID = ServiceCatalog.categoryID(for: row.service.category, in: model.document.categories)
                let category = model.document.category(id: categoryID)
                let domain = Subscription.normalizedDomain(row.service.website)
                let cached = model.mailImport.serviceLogos.logo(for: domain).map { ($0.image, $0.dark) }
                Button {
                    pickService(at: index)
                } label: {
                    HStack(spacing: 12) {
                        ImportMerchantTile(name: row.service.name, logo: cached, size: 30)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: row.service.name)
                                .font(DesignSystem.font(.sansMedium, 15))
                                .foregroundStyle(DesignSystem.Palette.ink)
                                .lineLimit(1)
                            if let category {
                                HStack(spacing: 5) {
                                    ImportCategoryMarker(hue: category.tint)
                                    Text(verbatim: category.name)
                                        .font(DesignSystem.font(.mono, 11.5))
                                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(minHeight: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ServiceSuggest.accessibilityLabel(row, category: category?.name ?? ""))
                .accessibilityIdentifier("form-service-\(index)")
            }
        }
    }

    private func pickService(at index: Int) {
        guard let service = suggest.click(index) else { return }
        let categoryID = ServiceCatalog.categoryID(for: service.category, in: model.document.categories)
        let applied = serviceFill.applying(service, categoryID: categoryID, to: draft, setsName: true)
        draft = applied.draft
        serviceFill = applied.fill
        if let domain = Subscription.normalizedDomain(draft.websiteText) {
            if let cached = model.mailImport.serviceLogos.logo(for: domain) {
                logo.seed(cached.data.logo, dark: cached.data.dark, for: domain, draft: draft)
            } else if model.canFetchLogos {
                logo.websiteSettled(draft)
            }
        }
        focus = .amount
    }

    // MARK: Price

    private var price: some View {
        let target = target, currency = draft.currency(at: target)
        let line = draft.priceLine(
            target: target, base: model.document.settings.baseCurrency,
            rates: rate.applied(to: model.document.rates, currency: currency),
            calendar: model.calendar, locale: locale
        )
        return VStack(alignment: .leading, spacing: 2) {
            FormAmount(
                text: Binding { draft[priceAt: target] } set: { draft[priceAt: target] = $0 },
                symbol: SubscriptionDraft.symbol(of: currency, locale: locale),
                placeholder: SubscriptionDraft.format(0, currency: currency, locale: locale),
                period: draft.cycle.shortPerUnitSuffix,
                label: draft.priceChanges.isEmpty ? "Price" : "Today’s price",
                currency: currency,
                focus: $focus,
                onCurrency: { show(.currency, at: .currency) },
                onFrame: track(.currency)
            )
            Text(line.text)
                .font(DesignSystem.font(.mono, 13))
                .tracking(0.26)
                .monospacedDigit()
                .foregroundStyle(
                    line.tone == .plain ? DesignSystem.Palette.inkMuted
                        : line.tone == .missing ? DesignSystem.Palette.inkDisabled : DesignSystem.Palette.warning
                )
                .phoneLineLimit()
                .minimumScaleFactor(0.7)
                .frame(minHeight: 20)
                .accessibilityIdentifier("form-price-line")
        }
        .padding(.horizontal, 4)
        .padding(.top, 4)
        .padding(.bottom, 2)
    }

    // MARK: Main card

    private var category: OboloCore.Category { model.document.category(id: draft.categoryID) ?? .unknown }

    private enum Mark: Hashable { case rate, firstPayment }

    /// "1 $ in €", typed in place.
    private var rateRow: some View {
        // Until it is a rate: a zero, or a comma alone, fills nothing in.
        let base = model.document.rates.base
        let isMarked = marksMissing && rate.value(currency, base: base) == nil
        let label = "1 \(SubscriptionDraft.symbol(of: currency, locale: locale)) in "
            + SubscriptionDraft.symbol(of: base, locale: locale)
        return FormRow(LocalizedStringKey(label)) {
            FormTextField(
                text: $rate[currency, base], prompt: isFetchingRate ? "Checking…" : "No rate", face: .mono,
                promptColor: isMarked ? DesignSystem.Palette.warning : DesignSystem.Palette.inkDisabled
            )
            .keyboardType(.decimalPad)
            .focused($focus, equals: .rate)
            .accessibilityLabel(Text(verbatim: "Exchange rate, \(label)"))
            .accessibilityIdentifier("form-rate")
        }
        .formMark(isMarked)
        .id(Mark.rate)
    }

    private func fetchRateIfNeeded() async {
        let base = model.document.rates.base
        let code = currency
        guard asksRate, model.document.settings.autoUpdateRates, rate.fetched(code, base: base) == nil else {
            isFetchingRate = false
            return
        }
        isFetchingRate = true
        defer { isFetchingRate = false }
        if let fetched = await model.fetchAutomaticRate(for: code) {
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                rate.recordFetched(fetched.value, asOf: fetched.asOf, for: code, base: base)
            }
        }
    }

    private var mainCard: some View {
        FormCard {
            if showsRateRow { rateRow }
            FormRow("Website") {
                FormTextField(text: $draft.websiteText, prompt: "netflix.com", face: .mono)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($focus, equals: .website)
                    .accessibilityLabel("Website")
                    .accessibilityIdentifier("form-website")
            }
            FormButtonRow("Category", value: category.name, onFrame: track(.category)) {
                show(.category, at: .category)
            } trailing: {
                CategorySquare(category: category)
            }
            FormButtonRow("Repeats", value: cycle.choice.rawValue, onFrame: track(.repeats)) {
                show(.repeats, at: .repeats)
            }
            if cycle.choice == .other {
                FormRow("Every") {
                    HStack(spacing: 10) {
                        FormTextField(text: $cycle.countText, prompt: "2", face: .mono)
                            .keyboardType(.numberPad)
                            .focused($focus, equals: .count)
                            .onChange(of: wantsCustomCountFocus, initial: true) { _, wantsFocus in
                                guard wantsFocus else { return }
                                wantsCustomCountFocus = false
                                focus = .count
                            }
                            .accessibilityLabel("Every")
                            .accessibilityIdentifier("form-count")
                        FormSegments(
                            options: FormCycle.Unit.allCases.map { ($0, $0.rawValue) }, selection: cycle.unit, label: "Unit"
                        ) { cycle.unit = $0 }
                            .frame(width: 160)
                    }
                }
            }
            dayRow("First payment", .firstPayment).id(Mark.firstPayment)
            if draft.showsStandalonePriceDate { dayRow("Price since", .priceSince) }
            if draft.priceChanges.isEmpty { addChangeRow }
        }
    }

    /// A date's row, with its wheels under it while they are open.
    private func dayRow(_ label: String, _ day: FormDay) -> some View {
        let value = draft[day: day]
        let isMarked = marksMissing && day == .firstPayment && draft.lacksDate
        return VStack(spacing: 0) {
            FormButtonRow(
                label, value: value.map(dayText) ?? (isMarked ? "No date" : "Optional"), isMono: value != nil, isEmpty: value == nil,
                isMarked: isMarked, isOpen: openDay == day
            ) { toggle(day) }
            .formMark(isMarked)
            wheels(day)
        }
    }

    private func dayText(_ day: BillingDay) -> String {
        DateFormatting.full(day.startOfDay(in: model.calendar), calendar: model.calendar, locale: locale)
    }

    private var addChangeRow: some View {
        FormRow("Price changes") {
            HStack {
                Spacer(minLength: 0)
                Button {
                    let id = draft.addPriceChange(calendar: model.calendar)
                    Task { focus = .price(.change(id)) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus").phoneSymbol(11, weight: .medium)
                        Text("Add")
                    }
                }
                .buttonStyle(FormPillStyle(height: 30))
                .accessibilityLabel("Add price change")
                .accessibilityIdentifier("form-add-change")
            }
        }
    }

    private var pricesCard: some View {
        FormCard {
            FormRow("Starting price") {
                priceField(.starting, label: "Starting price", identifier: "form-starting")
                    .padding(.trailing, 26)
            }
            ForEach(Array(draft.priceChanges.enumerated()), id: \.element.id) { index, change in
                VStack(spacing: 0) {
                    changeRow(index, change)
                    wheels(.change(change.id))
                }
            }
            addChangeRow
        }
    }

    private func changeRow(_ index: Int, _ change: SubscriptionDraft.PriceChangeRow) -> some View {
        let isOpen = openDay == .change(change.id)
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            HStack(spacing: 10) {
                Text("From")
                    .font(DesignSystem.font(.sans, 15))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .accessibilityHidden(true)
                changeDateButton(index, change, isOpen: isOpen)
            }
            HStack(spacing: 10) {
                priceField(.change(change.id), label: "New price", identifier: "form-change-\(index)")
                Button {
                    if isOpen { fold() }
                    draft.priceChanges.removeAll { $0.id == change.id }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .frame(width: 44, height: 50)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, -14)
                .accessibilityLabel("Remove price change")
                .accessibilityIdentifier("form-remove-change-\(index)")
            }
        }
        .formRow()
    }

    private func changeDateButton(_ index: Int, _ change: SubscriptionDraft.PriceChangeRow, isOpen: Bool) -> some View {
        Button { toggle(.change(change.id)) } label: {
            HStack(spacing: 5) {
                Text(dayText(change.date))
                Image(systemName: "chevron.down")
                    .phoneSymbol(9)
                    .foregroundStyle(isOpen ? DesignSystem.Palette.accent : DesignSystem.Palette.inkMuted)
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
            }
            .font(DesignSystem.font(.mono, 13))
            .foregroundStyle(isOpen ? DesignSystem.Palette.accent : DesignSystem.Palette.ink)
            .phoneLineLimit()
            .phoneFixedSize()
            .padding(.horizontal, 10)
            .largerTextPadding()
            .frame(minHeight: 30)
            .background(Capsule().fill(DesignSystem.Palette.bg300))
            .overlay(Capsule().strokeBorder(DesignSystem.Palette.line, lineWidth: 1))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "From \(dayText(change.date))"))
        .accessibilityHint(Text(verbatim: isOpen ? "Collapses" : "Expands"))
        .accessibilityIdentifier("form-change-date-\(index)")
    }

    private func priceField(_ target: SubscriptionDraft.PriceTarget, label: String, identifier: String) -> some View {
        let currency = draft.currency(at: target)
        return HStack(spacing: 6) {
            FormTextField(
                text: Binding { draft[priceAt: target] } set: { draft[priceAt: target] = $0 },
                prompt: SubscriptionDraft.format(0, currency: currency, locale: locale), face: .mono
            )
            .keyboardType(.decimalPad)
            .focused($focus, equals: .price(target))
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityIdentifier(identifier)
            Text(SubscriptionDraft.symbol(of: currency, locale: locale))
                .font(DesignSystem.font(.mono, 15))
                .foregroundStyle(DesignSystem.Palette.ink)
                .accessibilityHidden(true)
        }
    }

    // MARK: More options

    @ViewBuilder
    private var moreOptions: some View {
        Button {
            if openDay == .trialEnds { fold() }
            withAnimation(.easeOut(duration: 0.2)) { isMoreOpen.toggle() }
        } label: {
            HStack {
                Text("More options").phoneLabel()
                Spacer()
                Image(systemName: "chevron.down")
                    .phoneSymbol(11)
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .rotationEffect(.degrees(isMoreOpen ? 180 : 0))
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .frame(minHeight: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More options")
        .accessibilityValue(isMoreOpen ? "Expanded" : "Collapsed")
        .accessibilityIdentifier("form-more")

        if isMoreOpen {
            FormCard {
                FormRow("Status") {
                    if draft.status.isBilling {
                        HStack {
                            Spacer(minLength: 0)
                            FormSegments(options: [(Status.active, "Active"), (.trial, "Trial")], selection: draft.status, label: "Status") {
                                if openDay == .trialEnds { fold() }
                                draft.select($0, today: model.ledger.today, calendar: model.calendar)
                            }
                            .frame(width: 160)
                        }
                    } else {
                        Text(draft.endsText(calendar: model.calendar, locale: locale))
                            .font(DesignSystem.font(.sans, 15))
                            .foregroundStyle(DesignSystem.Palette.inkDisabled)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                if draft.status == .trial {
                    dayRow("Trial ends", .trialEnds)
                }
                FormRow("Remind me") {
                    let reminders = SubscriptionReminderSwitch(
                        stored: draft.reminderLeadDays, defaultLead: model.document.settings.defaultReminderLeadDays
                    )
                    HStack {
                        Spacer(minLength: 0)
                        FormSegments(
                            options: reminders.segments.map { ($0.days, $0.title) }, selection: reminders.selected, label: "Remind me"
                        ) { draft.reminderLeadDays = $0 }
                            .frame(maxWidth: reminders.segments.count > 4 ? .infinity : 232)
                    }
                }
                FormRow("Account page") {
                    FormTextField(text: $draft.manageURLText, prompt: "Optional", face: .mono)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($focus, equals: .account)
                        .accessibilityLabel("Account page")
                        .accessibilityIdentifier("form-account")
                }
                FormRow("Notes") {
                    FormTextField(text: $draft.notes, prompt: "Optional", face: .sans, axis: .vertical)
                        .lineLimit(1...4)
                        .focused($focus, equals: .notes)
                        .padding(.vertical, 14)
                        .accessibilityLabel("Notes")
                        .accessibilityIdentifier("form-notes")
                }
                FormRow("Price may vary") {
                    Toggle("Price may vary", isOn: $draft.isEstimate)
                        .labelsHidden()
                        .tint(DesignSystem.Palette.accent)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityIdentifier("form-estimate")
                }
            }
        }
    }
}

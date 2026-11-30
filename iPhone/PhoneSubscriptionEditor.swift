import OboloCore
import SwiftUI

struct PhoneSubscriptionEditor: View {
    let model: PhoneLibrary
    let original: Subscription?
    /// What a new one is a copy of.
    let copying: Subscription?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var draft: SubscriptionDraft
    @State private var cycleSelection: CycleSelection
    @State private var customMonths: String
    @State private var saveError: String?
    @State private var isSaving = false
    @State private var confirmsDiscard = false

    private let initialDraft: SubscriptionDraft
    private let initialCycleSelection: CycleSelection
    private let initialCustomMonths: String

    init(model: PhoneLibrary, original: Subscription?, draft: SubscriptionDraft, copying: Subscription? = nil) {
        self.model = model
        self.original = original
        self.copying = copying
        let selection: CycleSelection = BillingCycle.fixedCases.contains(draft.cycle) ? .fixed(draft.cycle) : .custom
        let months = selection == .custom ? (draft.cycle.months ?? 2).formatted(.number.grouping(.never)) : ""
        initialDraft = draft
        initialCycleSelection = selection
        initialCustomMonths = months
        _draft = State(initialValue: draft)
        _cycleSelection = State(initialValue: selection)
        _customMonths = State(initialValue: months)
    }

    var body: some View {
        NavigationStack {
            Form {
                identitySection
                billingSection
                statusSection
                detailsSection
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .background(PhonePalette.background)
            .environment(\.calendar, model.calendar)
            .environment(\.timeZone, model.calendar.timeZone)
            .navigationTitle(original == nil ? "New Subscription" : "Edit Subscription")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                            .accessibilityLabel("Saving subscription")
                    } else {
                        Button(original == nil ? "Add" : "Save", action: save)
                            .fontWeight(.semibold)
                            .accessibilityIdentifier("save-subscription")
                    }
                }
            }
            .alert("Couldn’t save subscription", isPresented: errorPresented) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
            .confirmationDialog("Discard changes?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
        }
        .tint(PhonePalette.accent)
        .disabled(isSaving)
        .interactiveDismissDisabled(isDirty || isSaving)
    }

    private var identitySection: some View {
        Section("Subscription") {
            TextField("Name", text: $draft.name)
                .textContentType(.organizationName)
                .textInputAutocapitalization(.words)
                .accessibilityIdentifier("subscription-name")
            Picker("Category", selection: $draft.categoryID) {
                if model.document.category(id: draft.categoryID) == nil {
                    Text(Category.fallbackName).tag(draft.categoryID)
                }
                ForEach(model.document.categories) { category in
                    Text(category.name).tag(category.id)
                }
            }
        }
        .listRowBackground(PhonePalette.surface)
    }

    private var billingSection: some View {
        Section("Billing") {
            LabeledContent(draft.priceChanges.isEmpty ? "Price" : "Starting Price") {
                TextField(
                    "Price",
                    text: $draft.priceText,
                    prompt: Text(SubscriptionDraft.format(0, currency: draft.currency))
                )
                .multilineTextAlignment(.trailing)
                .keyboardType(.decimalPad)
                .monospacedDigit()
                .accessibilityIdentifier("subscription-price")
            }
            Picker("Currency", selection: currency) {
                ForEach(currencyChoices, id: \.self) { code in
                    Text(code).tag(code)
                }
            }
            .pickerStyle(.navigationLink)
            if !draft.priceChanges.isEmpty, case .currentPrice(let amount, let currency) = draft.priceSummary {
                LabeledContent("Current Price", value: MoneyFormatting.amount(amount, currency: currency, locale: locale))
            }
            Picker("Repeats", selection: $cycleSelection) {
                ForEach(BillingCycle.fixedCases, id: \.self) { cycle in
                    Text(cycle.displayName).tag(CycleSelection.fixed(cycle))
                }
                Text("Custom").tag(CycleSelection.custom)
            }
            if cycleSelection == .custom {
                LabeledContent("Number of Months") {
                    TextField("Number of Months", text: $customMonths, prompt: Text("2"))
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numberPad)
                }
            }
            Toggle("First Payment Date", isOn: $draft.hasAnchor)
            if draft.hasAnchor {
                dayPicker("First Payment", selection: $draft.anchorDate)
            }
        }
        .listRowBackground(PhonePalette.surface)
    }

    private var statusSection: some View {
        Section("Status") {
            Picker("Status", selection: $draft.status) {
                ForEach([Status.active, .trial, .cancelled], id: \.self) { status in
                    Text(status.displayName).tag(status)
                }
            }
            if !draft.status.isBilling {
                Toggle("Stopped Billing Date", isOn: $draft.hasBillingStop)
                if draft.hasBillingStop {
                    dayPicker("Stopped Billing", selection: $draft.billingStopDate)
                }
            }
            if draft.status == .trial || !draft.status.isBilling {
                Toggle("End Date", isOn: $draft.hasEndDate)
                if draft.hasEndDate {
                    dayPicker("Access Ends", selection: $draft.endDate)
                }
            }
        }
        .listRowBackground(PhonePalette.surface)
    }

    private var detailsSection: some View {
        Section("Details") {
            TextField("Website", text: $draft.websiteText)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .autocorrectionDisabled()
            TextField("Notes", text: $draft.notes, axis: .vertical)
                .lineLimit(2...5)
            Toggle("Price May Vary", isOn: $draft.isEstimate)
        }
        .listRowBackground(PhonePalette.surface)
    }

    private var currencyChoices: [String] {
        let choices = model.currencyChoices
        return choices.contains(draft.currency) ? choices : choices + [draft.currency]
    }

    private var currency: Binding<String> {
        Binding(
            get: { draft.currency },
            set: { draft.setCurrency($0) }
        )
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )
    }

    private var isDirty: Bool {
        draft != initialDraft || cycleSelection != initialCycleSelection
            || (cycleSelection == .custom && customMonths != initialCustomMonths)
    }

    private func dayPicker(_ title: String, selection: Binding<BillingDay>) -> some View {
        DatePicker(
            title,
            selection: Binding(
                get: { selection.wrappedValue.startOfDay(in: model.calendar) },
                set: { selection.wrappedValue = BillingDay($0, calendar: model.calendar) }
            ),
            displayedComponents: .date
        )
    }

    private func cancel() {
        if isDirty {
            confirmsDiscard = true
        } else {
            dismiss()
        }
    }

    private func save() {
        guard !isSaving else { return }
        guard !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            saveError = "Enter a subscription name."
            return
        }
        guard let price = draft.startingPrice, price > 0 else {
            saveError = "Enter a price greater than zero."
            return
        }
        var prepared = draft
        switch cycleSelection {
        case .fixed(let cycle):
            prepared.cycle = cycle
        case .custom:
            let digits = customMonths.trimmingCharacters(in: .whitespacesAndNewlines)
            let values = digits.compactMap(\.wholeNumberValue)
            guard digits.count == values.count,
                  let months = Int(values.map(String.init).joined()),
                  months > 0 else {
                saveError = "Enter the number of months between payments."
                return
            }
            guard original?.cycle.months == months || canProjectCadence(months: months) else {
                saveError = "Enter a shorter billing interval."
                return
            }
            prepared.cycle = BillingCycle.canonical(months: months)
        }
        saveError = nil
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                _ = try await model.save(prepared, replacing: original, copying: copying)
                dismiss()
            } catch {
                saveError = error.localizedDescription
            }
        }
    }

    private func canProjectCadence(months: Int) -> Bool {
        let calendar = model.calendar
        let referenceDate = draft.anchorDate.startOfDay(in: calendar)
        guard let start = calendar.dateInterval(of: .month, for: referenceDate)?.start,
              let end = calendar.date(byAdding: .month, value: months, to: start),
              end > start else { return false }
        return calendar.dateComponents([.month], from: start, to: end).month == months
    }

    private enum CycleSelection: Hashable {
        case fixed(BillingCycle)
        case custom
    }
}

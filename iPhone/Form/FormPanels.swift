import OboloCore
import SwiftUI

/// A panel the form opened.
struct FormPanel: Identifiable {
    enum Anchor: Hashable {
        case icon, currency, category, repeats, firstPayment, trialEnds
        case change(UUID)
    }

    enum Day: Equatable {
        case firstPayment, trialEnds
        case change(UUID)
    }

    enum Kind {
        case icon(Subscription)
        case currency, category, repeats
        case day(Day)
    }

    let id = UUID()
    let kind: Kind
    /// Its button or its row, in the screen's coordinates.
    let anchor: CGRect
}

extension View {
    func formPanels(
        _ panel: Binding<FormPanel?>, draft: Binding<SubscriptionDraft>, cycle: Binding<FormCycle>,
        logo: FormLogo, storedIcon: Icon, model: PhoneLibrary, onOther: @escaping () -> Void
    ) -> some View {
        fullScreenCover(item: panel) { shown in
            FormPanelLayer(
                panel: shown, draft: draft, cycle: cycle, logo: logo, storedIcon: storedIcon, model: model, onOther: onOther
            ) {
                PhonePanels.withoutAnimation { panel.wrappedValue = nil }
            }
            .presentationBackground(.clear)
            .preferredColorScheme(.dark)
        }
    }
}

private struct FormPanelLayer: View {
    let panel: FormPanel
    @Binding var draft: SubscriptionDraft
    @Binding var cycle: FormCycle
    let logo: FormLogo
    let storedIcon: Icon
    let model: PhoneLibrary
    let onOther: () -> Void
    let onClosed: () -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        switch panel.kind {
        case .icon(let subscription):
            PhonePanelLayer(
                anchor: panel.anchor.insetBy(dx: -4, dy: 0), gap: 9, onClosed: onClosed,
                spotlight: { PhoneIcon(subscription: drawn(subscription), size: 56, unsaved: logo.logo(for: draft)) }
            ) { close in
                FormIconPanel(draft: $draft, logo: logo, storedIcon: storedIcon, onClose: close)
            }
        case .currency:
            PhonePanelLayer(anchor: panel.anchor, onClosed: onClosed) { close in
                FormCurrencyPanel(choices: choices, current: draft.currency) { code in
                    draft.setCurrency(code)
                    close()
                } onClose: { close() }
            }
        case .category:
            PhonePanelLayer(anchor: panel.anchor, gap: 6, onClosed: onClosed) { close in
                FormCategoryPanel(categories: model.document.categories.sorted { $0.sortOrder < $1.sortOrder }, current: draft.categoryID, width: panel.anchor.width) { id in
                    draft.categoryID = id
                    close()
                } onClose: { close() }
            }
        case .repeats:
            PhonePanelLayer(anchor: panel.anchor, edge: .trailing, gap: 6, onClosed: onClosed) { close in
                FormListPanel(title: "Repeats", identifier: "repeats-panel", onClose: close) {
                    ForEach(FormCycle.Choice.allCases, id: \.self) { choice in
                        PanelRow(
                            title: choice == .other ? "Other…" : choice.rawValue,
                            isCurrent: choice == cycle.choice, hasLine: choice != .weekly, picks: true
                        ) {
                            cycle.pick(choice)
                            close()
                            if choice == .other { onOther() }
                        }
                    }
                }
            }
        case .day(let day):
            PhonePanelLayer(anchor: CGRect(x: 16, y: panel.anchor.minY, width: UIScreen.main.bounds.width - 32, height: panel.anchor.height), edge: .trailing, gap: 6, onClosed: onClosed) { close in
                FormDayPanel(
                    day: binding(day), isSet: day == .firstPayment ? $draft.hasAnchor : nil,
                    today: BillingDay(model.ledger.today, calendar: model.calendar), calendar: model.calendar, onClose: close
                )
            }
        }
    }

    private var choices: [String] {
        let choices = model.currencyChoices
        return choices.contains(draft.currency) ? choices : choices + [draft.currency]
    }

    private func drawn(_ subscription: Subscription) -> Subscription {
        var result = subscription
        result.icon = draft.icon
        return result
    }

    private func binding(_ day: FormPanel.Day) -> Binding<BillingDay> {
        switch day {
        case .firstPayment: $draft.anchorDate
        case .trialEnds: $draft.endDate
        case .change(let id):
            Binding {
                draft.priceChanges.first { $0.id == id }?.date ?? draft.anchorDate
            } set: { date in
                if let index = draft.priceChanges.firstIndex(where: { $0.id == id }) { draft.priceChanges[index].date = date }
            }
        }
    }
}

// MARK: - Panels

/// What every panel of the form is drawn on.
private struct FormPanelBox<Content: View>: View {
    let title: String
    let identifier: String
    let onClose: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        content
            .background(shape.fill(PhoneDS.Palette.bg200))
            .clipShape(shape)
            .overlay(shape.strokeBorder(PhoneDS.Palette.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.6), radius: 25, y: 18)
            .contentShape(shape)
            .onTapGesture {}
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape, onClose)
            .accessibilityIdentifier(identifier)
    }
}

private struct FormListPanel<Rows: View>: View {
    let title: String
    let identifier: String
    let onClose: () -> Void
    @ViewBuilder let rows: Rows

    var body: some View {
        FormPanelBox(title: title, identifier: identifier, onClose: onClose) {
            VStack(spacing: 0) { rows }.frame(width: 240)
        }
    }
}

private struct FormCurrencyPanel: View {
    let choices: [String]
    let current: String
    let onPick: (String) -> Void
    let onClose: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        FormPanelBox(title: "Currency", identifier: "currency-panel", onClose: onClose) {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(choices, id: \.self) { code in
                            PanelRow(
                                title: code, detail: SubscriptionDraft.symbol(of: code, locale: locale),
                                isCurrent: code == current, hasLine: code != choices.first, picks: true
                            ) { onPick(code) }
                                .accessibilityLabel(Text(verbatim: locale.localizedString(forCurrencyCode: code) ?? code))
                                .id(code)
                        }
                    }
                }
                .onAppear { reader.scrollTo(current, anchor: .center) }
            }
            .frame(width: 240, height: min(48 * 8, 48 * CGFloat(choices.count)))
        }
    }
}

private struct FormCategoryPanel: View {
    let categories: [OboloCore.Category]
    let current: OboloCore.Category.ID
    let width: CGFloat
    let onPick: (OboloCore.Category.ID) -> Void
    let onClose: () -> Void

    var body: some View {
        FormPanelBox(title: "Category", identifier: "category-panel", onClose: onClose) {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible())], spacing: 4) {
                        ForEach(categories) { category in
                            let isCurrent = category.id == current
                            Button { UISelectionFeedbackGenerator().selectionChanged(); onPick(category.id) } label: {
                                HStack(spacing: 10) {
                                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                                        .fill(PhoneDS.category(category.tint))
                                        .frame(width: 10, height: 10)
                                    Text(verbatim: category.name)
                                        .font(PhoneDS.font(.sans, 15))
                                        .foregroundStyle(PhoneDS.Palette.ink)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 10)
                                .frame(height: 44)
                                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isCurrent ? PhoneDS.Palette.bg400 : .clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isCurrent ? .isSelected : [])
                            .accessibilityIdentifier("category-\(category.name)")
                            .id(category.id)
                        }
                    }
                    .padding(8)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onAppear { reader.scrollTo(current) }
            }
            .frame(width: width, height: min(400, CGFloat((categories.count + 1) / 2) * 48 + 12))
        }
    }
}

/// The system's calendar in the app's panel. A day applies at once; a tap outside closes.
private struct FormDayPanel: View {
    @Binding var day: BillingDay
    /// Set while the day may also be none.
    let isSet: Binding<Bool>?
    let today: BillingDay
    let calendar: Calendar
    let onClose: () -> Void

    var body: some View {
        FormPanelBox(title: "Choose a day", identifier: "day-panel", onClose: onClose) {
            VStack(spacing: 0) {
                PhoneCalendar(day: Binding {
                    isSet?.wrappedValue == false ? today : day
                } set: {
                    day = $0
                    isSet?.wrappedValue = true
                }, calendar: calendar)
                HStack {
                    if let isSet {
                        Button("No date") {
                            isSet.wrappedValue = false
                            onClose()
                        }
                        .buttonStyle(FormPillStyle())
                        // Verbatim: a localized key would take the label's capitals.
                        .accessibilityLabel(Text(verbatim: "No date"))
                        .accessibilityIdentifier("day-none")
                    }
                    Spacer()
                    Button("Today") {
                        day = today
                        isSet?.wrappedValue = true
                    }
                    .buttonStyle(FormPillStyle())
                    .accessibilityLabel(Text(verbatim: "Today"))
                    .accessibilityIdentifier("day-today")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(width: 352)
        }
    }
}

struct PhoneCalendar: View {
    @Binding var day: BillingDay
    let calendar: Calendar

    var body: some View {
        DatePicker(
            "Day",
            selection: Binding { day.startOfDay(in: calendar) } set: { day = BillingDay($0, calendar: calendar) },
            displayedComponents: .date
        )
        .datePickerStyle(.graphical)
        .labelsHidden()
        .tint(PhoneDS.Palette.accent)
        .environment(\.calendar, calendar)
        .environment(\.timeZone, calendar.timeZone)
        .accessibilityIdentifier("phone-calendar")
    }
}

/// Logo or letter, and the letter's colour. Choosing applies at once.
private struct FormIconPanel: View {
    @Binding var draft: SubscriptionDraft
    let logo: FormLogo
    /// What it opened with: going back to Logo gives a stored one back.
    let storedIcon: Icon
    let onClose: () -> Void

    private var isLetter: Bool { if case .letter = draft.icon { true } else { false } }

    var body: some View {
        FormPanelBox(title: "Icon", identifier: "icon-panel", onClose: onClose) {
            VStack(alignment: .leading, spacing: 4) {
                FormSegments(options: [(false, "Logo"), (true, "Letter")], selection: isLetter, label: "Icon", height: 32) { letter in
                    draft.icon = letter ? .letter(.blue) : storedIcon.imageFilename == nil ? .initial : storedIcon
                }
                if isLetter { letters } else { source }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 14)
            .frame(width: 300)
        }
    }

    private var letters: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
            ForEach(LetterColor.allCases, id: \.self) { color in
                let isCurrent = draft.icon == .letter(color)
                let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    draft.icon = .letter(color)
                } label: {
                    Text(verbatim: PhoneIcon.letter(of: draft.name))
                        .font(PhoneDS.font(.mono, 16))
                        .foregroundStyle(PhoneDS.Palette.accentInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(shape.fill(PhoneDS.letter(color)))
                        .overlay { if isCurrent { shape.inset(by: -4).strokeBorder(PhoneDS.Palette.ink, lineWidth: 1) } }
                        .contentShape(shape)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: color.rawValue.capitalized))
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .accessibilityIdentifier("letter-\(color.rawValue)")
            }
        }
        .padding(3)
    }

    private var source: some View {
        let domain = FormLogo.domain(draft), note = logo.note(domain)
        return VStack(alignment: .leading, spacing: 10) {
            if let domain {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("From").phoneLabel(size: 11)
                        Text(verbatim: domain)
                            .font(PhoneDS.font(.mono, 14))
                            .tracking(0.28)
                            .foregroundStyle(PhoneDS.Palette.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    let title = logo.title(domain)
                    Button { logo.fetch(domain) } label: { Text(verbatim: title) }
                        .buttonStyle(FormPillStyle(height: 30))
                        .disabled(logo.state == .fetching(domain))
                        .accessibilityLabel(Text(verbatim: title))
                        .accessibilityIdentifier("icon-fetch")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(PhoneDS.Palette.bg300))
            }
            Text(verbatim: note.text)
                .font(PhoneDS.font(.mono, 12))
                .tracking(0.24)
                .foregroundStyle(note.isProblem ? PhoneDS.Palette.warning : PhoneDS.Palette.inkMuted)
                .accessibilityIdentifier("icon-note")
        }
        .padding(.top, 2)
    }
}

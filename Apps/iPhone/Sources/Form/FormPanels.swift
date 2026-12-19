import OboloCore
import SwiftUI

/// A panel the form opened.
struct FormPanel: Identifiable {
    enum Anchor: Hashable {
        case icon, currency, category, repeats, reminder
    }

    enum Kind {
        case icon(Subscription)
        case currency, category, repeats
        case reminder(SubscriptionReminderSwitch)
    }

    let id = UUID()
    let kind: Kind
    /// Its button or its row, in the screen's coordinates.
    let anchor: CGRect

    fileprivate var panelAnchor: CGRect {
        if case .icon = kind { return anchor.insetBy(dx: -4, dy: 0) }
        return anchor
    }

    fileprivate var edge: HorizontalAlignment {
        switch kind {
        case .repeats, .reminder: .trailing
        case .icon, .currency, .category: .leading
        }
    }

    fileprivate var gap: CGFloat {
        switch kind {
        case .icon: 9
        case .currency: 8
        case .category, .repeats, .reminder: 6
        }
    }
}

extension View {
    func formPanels(
        _ panel: Binding<FormPanel?>, draft: Binding<SubscriptionDraft>, cycle: Binding<FormCycle>,
        logo: FormLogo, storedIcon: Icon, model: Library, onDismiss: @escaping () -> Void, onOther: @escaping () -> Void
    ) -> some View {
        modifier(PanelPresenter(
            item: panel, anchor: \.panelAnchor, edge: \.edge, gap: \.gap, onDismiss: onDismiss,
            spotlight: { FormPanelSpotlight(panel: $0, draft: draft, logo: logo) }
        ) { shown, close in
            FormPanelContent(
                panel: shown, draft: draft, cycle: cycle, logo: logo, storedIcon: storedIcon, model: model, onOther: onOther, close: close
            )
        })
    }
}

private struct FormPanelSpotlight: View {
    let panel: FormPanel
    @Binding var draft: SubscriptionDraft
    let logo: FormLogo

    var body: some View {
        if case .icon(let subscription) = panel.kind {
            SubscriptionIcon(subscription: drawn(subscription), size: 56, unsaved: logo.logo(for: draft))
        }
    }

    private func drawn(_ subscription: Subscription) -> Subscription {
        var result = subscription
        result.icon = draft.icon
        return result
    }
}

private struct FormPanelContent: View {
    let panel: FormPanel
    @Binding var draft: SubscriptionDraft
    @Binding var cycle: FormCycle
    let logo: FormLogo
    let storedIcon: Icon
    let model: Library
    let onOther: () -> Void
    let close: PanelClose

    var body: some View {
        switch panel.kind {
        case .icon(let subscription):
            FormIconPanel(draft: $draft, logo: logo, model: model, editedID: subscription.id, storedIcon: storedIcon, onClose: { close() })
        case .currency:
            FormCurrencyPanel(choices: choices, current: draft.currency) { code in
                close { draft.setCurrency(code) }
            } onClose: { close() }
        case .category:
            FormCategoryPanel(categories: model.document.categories.sorted { $0.sortOrder < $1.sortOrder }, current: draft.categoryID, width: panel.anchor.width) { id in
                close(onAccept: { UISelectionFeedbackGenerator().selectionChanged() }) {
                    draft.categoryID = id
                }
            } onClose: { close() }
        case .reminder(let reminders):
            FormListPanel(title: "Remind me", identifier: "reminder-panel", onClose: { close() }) {
                ForEach(reminders.segments, id: \.days) { option in
                    let isCurrent = option.days == reminders.selected
                    PanelRow(title: option.title, isCurrent: isCurrent, hasLine: option.days != Subscription.noReminder, picks: true) {
                        close {
                            if !isCurrent { draft.reminderLeadDays = option.days }
                        }
                    }
                }
            }
        case .repeats:
            FormListPanel(title: "Repeats", identifier: "repeats-panel", onClose: { close() }) {
                ForEach(FormCycle.Choice.allCases, id: \.self) { choice in
                    PanelRow(
                        title: choice == .other ? "Other…" : choice.rawValue,
                        isCurrent: choice == cycle.choice, hasLine: choice != .weekly, picks: true
                    ) {
                        close {
                            cycle.pick(choice)
                            if choice == .other { onOther() }
                        }
                    }
                }
            }
        }
    }

    private var choices: [String] {
        let choices = model.currencyChoices
        return choices.contains(draft.currency) ? choices : choices + [draft.currency]
    }
}

// MARK: - Panels

/// What every panel of the form is drawn on.
struct FormPanelBox<Content: View>: View {
    let title: String
    let identifier: String
    let onClose: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        content
            .background(shape.fill(DesignSystem.Palette.bg200))
            .clipShape(shape)
            .overlay(shape.strokeBorder(DesignSystem.Palette.line, lineWidth: 1))
            .shadow(color: DesignSystem.Palette.panelShadow, radius: 25, y: 18)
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

struct FormCurrencyPanel: View {
    let choices: [String]
    let current: String
    /// A line over the list.
    var note: String?
    let onPick: (String) -> Void
    let onClose: () -> Void

    private static let width: CGFloat = 280

    var body: some View {
        FormPanelBox(title: "Currency", identifier: "currency-panel", onClose: onClose) {
            VStack(spacing: 0) {
                if let note {
                    Text(verbatim: note)
                        .font(DesignSystem.font(.sans, 13))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .largerTextPadding()
                        .frame(width: Self.width)
                        .frame(minHeight: 40)
                        .overlay(alignment: .bottom) { DesignSystem.Palette.line.frame(height: 1) }
                }
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(choices, id: \.self) { code in
                                CurrencyRow(code: code, isCurrent: code == current, hasLine: code != choices.first) { onPick(code) }
                                    .id(code)
                            }
                        }
                    }
                    .onAppear { reader.scrollTo(current, anchor: .center) }
                }
                .frame(width: Self.width, height: min(48 * 8, 48 * CGFloat(choices.count)))
            }
        }
    }
}

/// A currency: its code and its name.
private struct CurrencyRow: View {
    let code: String
    let isCurrent: Bool
    let hasLine: Bool
    let action: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        let name = locale.localizedString(forCurrencyCode: code)
        Button(action: action) {
            HStack(spacing: 10) {
                Text(verbatim: code)
                    .font(DesignSystem.font(.mono, 16))
                    .foregroundStyle(DesignSystem.Palette.ink)
                    .fixedSize()
                Text(verbatim: name ?? "")
                    .font(DesignSystem.font(.sans, 15))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .phoneLineLimit()
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "checkmark")
                    .phoneSymbol(14, weight: .medium)
                    .foregroundStyle(DesignSystem.Palette.accent)
                    .opacity(isCurrent ? 1 : 0)
                    .frame(minWidth: 18)
            }
            .padding(.horizontal, 16)
            .largerTextPadding()
            .frame(minHeight: 48)
            .overlay(alignment: .top) {
                if hasLine { Rectangle().fill(DesignSystem.Palette.line).frame(height: 1) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PanelRowStyle())
        .accessibilityLabel(Text(verbatim: name.map { "\($0), \(code)" } ?? code))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier("panel-\(code)")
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
                            Button { onPick(category.id) } label: {
                                HStack(spacing: 10) {
                                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                                        .fill(DesignSystem.category(category.tint))
                                        .frame(width: 10, height: 10)
                                    Text(verbatim: category.name)
                                        .font(DesignSystem.font(.sans, 15))
                                        .foregroundStyle(DesignSystem.Palette.ink)
                                        .phoneLineLimit()
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 10)
                                .largerTextPadding()
                                .frame(minHeight: 44)
                                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isCurrent ? DesignSystem.Palette.bg400 : .clear))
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

/// Logo or letter, and the letter's colour. Choosing applies at once.
private struct FormIconPanel: View {
    @Binding var draft: SubscriptionDraft
    let logo: FormLogo
    let model: Library
    let editedID: Subscription.ID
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
                    Text(verbatim: SubscriptionIcon.letter(of: draft.name))
                        .font(DesignSystem.fixedFont(.mono, 16))
                        .foregroundStyle(DesignSystem.letterInk(color))
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(shape.fill(DesignSystem.letter(color)))
                        .overlay { if isCurrent { shape.inset(by: -4).strokeBorder(DesignSystem.Palette.ink, lineWidth: 1) } }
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
                            .font(DesignSystem.font(.mono, 14))
                            .tracking(0.28)
                            .foregroundStyle(DesignSystem.Palette.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    let title = model.canFetchLogos ? logo.title(domain) : "Allow"
                    Button {
                        model.setFetchLogos(true, excluding: editedID)
                        logo.fetch(domain)
                    } label: { Text(verbatim: title) }
                        .buttonStyle(FormPillStyle(height: 30))
                        .disabled(logo.state == .fetching(domain))
                        .accessibilityLabel(Text(verbatim: title))
                        .accessibilityIdentifier("icon-fetch")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DesignSystem.Palette.bg300))
            }
            Text(verbatim: model.canFetchLogos || domain == nil ? note.text : "Allow website logos on this iPhone.")
                .font(DesignSystem.font(.mono, 12))
                .tracking(0.24)
                .foregroundStyle(note.isProblem ? DesignSystem.Palette.warning : DesignSystem.Palette.inkMuted)
                .accessibilityIdentifier("icon-note")
        }
        .padding(.top, 2)
    }
}

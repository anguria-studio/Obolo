import OboloCore
import SwiftUI
import UIKit

/// Settings › Exchange rates.
struct RatesPage: View {
    let model: PhoneLibrary
    let write: SettingsWrite

    /// The switch as tapped, until the write has landed.
    @State private var isOn: Bool
    /// The row open for typing.
    @State private var openCode: String?
    /// A currency picked from the list, with nothing typed yet.
    @State private var adding: String?
    @State private var typed = ""
    @State private var editing: RateEdit?
    @State private var addFrame: CGRect = .zero
    @State private var currencies: CurrencyRoute?
    @FocusState private var focused: String?
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: PhoneLibrary, write: @escaping SettingsWrite) {
        self.model = model
        self.write = write
        _isOn = State(initialValue: model.document.settings.autoUpdateRates)
    }

    private var rows: [RateRow] { RateRow.rows(document: model.document, adding: adding, locale: locale) }

    var body: some View {
        SettingsPage("Exchange rates") {
            SettingsSection(
                note: "Once a day, Obolo gets the European Central Bank’s rates from frankfurter.dev. It sends only currency codes."
            ) {
                Toggle(isOn: $isOn) {
                    Text("Update automatically")
                        .font(PhoneDS.font(.sans, 15))
                        .foregroundStyle(PhoneDS.Palette.ink)
                }
                .tint(PhoneDS.Palette.accent)
                .formRow()
                .accessibilityIdentifier("rates-automatic")
                if isOn { status }
            }
            SettingsSection(
                title: "1 unit in \(RateRow.plural(of: model.document.settings.baseCurrency, locale: locale))",
                note: "Rates you enter here are pinned. Automatic updates can replace provisional rates entered in a subscription. A currency without a rate stays out of your totals."
            ) {
                ForEach(rows) { row($0) }
                add
            }
        }
        .onChange(of: isOn) { _, next in write { try await model.setAutoUpdateRates(next) } }
        .onChange(of: model.document.settings.autoUpdateRates) { _, next in isOn = next }
        .onChange(of: focused) { left, now in
            // The keyboard went, or another row took it.
            if let left, now != left, openCode == left { close() }
        }
        .onDisappear(perform: close)
        .phonePanel($currencies, anchor: \.anchor, edge: .trailing) { _, closePanel in
            FormCurrencyPanel(choices: choices, current: "") { code in
                closePanel()
                adding = code
                // Once the panel has gone, the keyboard can come.
                Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    open(code)
                }
            } onClose: { closePanel() }
        }
    }

    // MARK: Status

    private var status: some View {
        let isRefreshing = model.rateRefreshState == .refreshing
        let text = RateStatus(
            state: model.rateRefreshState, checkedAt: model.ratesCheckedAt, asOf: model.document.rates.automaticAsOf,
            today: model.ledger.today, calendar: model.calendar, locale: locale
        )
        return HStack(spacing: 12) {
            SettingsLines(
                title: text.title, detail: text.detail, detailColor: text.isFailure ? PhoneDS.Palette.warning : PhoneDS.Palette.inkMuted
            )
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("rates-status")
            Button(isRefreshing ? "Checking" : "Refresh") { Task { await model.refreshRates(force: true) } }
                .buttonStyle(FormPillStyle(height: 30))
                .disabled(isRefreshing)
                .accessibilityLabel(Text(verbatim: isRefreshing ? "Checking" : "Refresh"))
                .accessibilityIdentifier("rates-refresh")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 60)
    }

    // MARK: Rates

    private func row(_ row: RateRow) -> some View {
        let isOpen = openCode == row.code
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                SettingsLines(title: row.name, detail: row.detail)
                if isOpen {
                    TextField("", text: $typed, prompt: Text("0").foregroundStyle(PhoneDS.Palette.inkDisabled))
                        .font(PhoneDS.font(.mono, 15))
                        .foregroundStyle(PhoneDS.Palette.accent)
                        .tint(PhoneDS.Palette.accent)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.decimalPad)
                        .focused($focused, equals: row.code)
                        .frame(width: 120)
                        .frame(minHeight: 44)
                        .accessibilityLabel(Text(verbatim: "Rate, \(row.name)"))
                        .accessibilityIdentifier("rate-field")
                } else {
                    Text(verbatim: row.value ?? "No rate")
                        .font(PhoneDS.font(.mono, 15))
                        .monospacedDigit()
                        .foregroundStyle(row.value == nil ? PhoneDS.Palette.warning : PhoneDS.Palette.ink)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 60)
            .contentShape(Rectangle())
            .onTapGesture { if !isOpen { open(row.code) } }
            .accessibilityElement(children: isOpen ? .contain : .ignore)
            .accessibilityLabel(Text(verbatim: "\(row.name), \(row.detail)"))
            .accessibilityValue(isOpen ? "" : row.value ?? "No rate")
            .accessibilityAddTraits(isOpen ? [] : .isButton)
            .accessibilityAction { if !isOpen { open(row.code) } }
            .accessibilityIdentifier("rate-\(row.code)")

            if isOpen { pills(row).transition(.opacity) }
        }
    }

    private func pills(_ row: RateRow) -> some View {
        HStack(spacing: 8) {
            if row.value != nil {
                pill("Remove", "rate-remove") {
                    openCode = nil
                    focused = nil
                    write { try await model.removeRate(for: row.code) }
                }
            }
            Spacer(minLength: 0)
            if row.isTyped, isOn {
                pill("Use ECB", "rate-automatic") {
                    openCode = nil
                    focused = nil
                    write { try await model.useAutomaticRate(for: row.code) }
                }
            }
            pill(row.isProvisional ? "Keep rate" : "Done", "rate-done", isPrimary: true) {
                close(keepingAdded: nil, pinningProvisional: row.isProvisional)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, -6)
        .padding(.bottom, 6)
    }

    private func pill(_ title: String, _ identifier: String, isPrimary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(verbatim: title) }
            .buttonStyle(FormPillStyle(isPrimary: isPrimary))
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityIdentifier(identifier)
    }

    private var add: some View {
        HStack(spacing: 12) {
            Text("Add a currency")
                .font(PhoneDS.font(.sans, 15))
                .foregroundStyle(PhoneDS.Palette.ink)
                .accessibilityHidden(true)
            Spacer(minLength: 8)
            Button {
                close()
                PhonePanels.withoutAnimation { currencies = CurrencyRoute(anchor: addFrame) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus").phoneSymbol(11, weight: .medium)
                    Text("Add")
                }
            }
            .buttonStyle(FormPillStyle(height: 30))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { addFrame = $0 }
            .accessibilityLabel(Text(verbatim: "Add a currency"))
            .accessibilityIdentifier("rates-add")
        }
        .formRow()
    }

    /// Those not on the page already.
    private var choices: [String] {
        let listed = Set(rows.map(\.code) + [model.document.rates.base])
        return model.currencyChoices.filter { !listed.contains($0) }
    }

    // MARK: Typing

    private func open(_ code: String) {
        close(keepingAdded: code)
        let rates = model.document.rates
        let value = rates.rate(for: code)
        let text = value.map { RateRow.text($0, locale: locale) } ?? ""
        editing = RateEdit(base: rates.base, initialValue: value, initialText: text)
        typed = text
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { openCode = code }
        // The field has to be there before it can take the focus.
        Task { focused = code }
    }

    /// Folds the open row and keeps what was typed, if it is a rate and another one.
    private func close() { close(keepingAdded: nil) }

    private func close(keepingAdded kept: String?, pinningProvisional: Bool = false) {
        if let code = openCode {
            if let editing, editing.base == model.document.rates.base {
                let value = typed == editing.initialText
                    ? (pinningProvisional ? editing.initialValue : nil)
                    : FormRate.parse(typed)
                if let value { write { try await model.setRate(value, for: code) } }
            }
            editing = nil
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { openCode = nil }
            focused = nil
        }
        if adding != kept { adding = nil }
    }

    private struct RateEdit {
        let base: String
        let initialValue: Decimal?
        let initialText: String
    }

    private struct CurrencyRoute: Identifiable {
        let id = UUID()
        let anchor: CGRect
    }
}

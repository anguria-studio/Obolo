import OboloCore
import SwiftUI
import UIKit

/// Both versions of one thing, and which to keep.
struct CloudConflictPage: View {
    let model: Library
    let sync: LibrarySync
    let id: SyncRecordID
    @Binding var path: [SettingsSheet.Page]

    @State private var choice = SyncConflictChoice.local
    @State private var isDeciding = false
    /// The currency iCloud's rate was typed in, when it came without one.
    @State private var quotedIn: String?
    @State private var currencies: CurrencyRoute?
    @State private var pickFrame: CGRect = .zero
    /// The rates here changed what keeping iCloud's rate does, between looking and choosing.
    @State private var askedAgain = false
    @Environment(\.locale) private var locale

    private var conflict: SyncConflict? { sync.status.conflicts.first { $0.recordID == id } }

    var body: some View {
        // One preview, for both what the page says and what the button sends.
        let kept = kept
        return SettingsPage(title: "\(conflict.map { SyncWords.title($0.local ?? $0.remote ?? $0.base) } ?? "Conflict")", onClose: nil, trailing: { EmptyView() }) {
            if let conflict {
                version("This iPhone", .local, conflict.local, in: conflict)
                version("iCloud", .remote, conflict.remote, in: conflict)
                if conflict.needsQuoteCurrency { quotePicker(kept) }
                Text("Tap the one to keep. What differs is in yellow.")
                    .font(DesignSystem.font(.sans, 13))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .padding(.horizontal, 16)
            }
        }
        .safeAreaInset(edge: .bottom) { buttons(kept) }
        .phonePanel($currencies, anchor: \.anchor, edge: .trailing) { _, close in
            FormCurrencyPanel(
                choices: conflict?.quoteChoices(from: model.currencyChoices) ?? [], current: quotedIn ?? "", note: "The currency it was typed in."
            ) { code in
                close {
                    quotedIn = code
                    askedAgain = false
                    choice = .remote
                }
            } onClose: { close() }
        }
        // Decided here or elsewhere.
        .onChange(of: conflict == nil) { _, isGone in if isGone { leave() } }
        // A newer edit came: what was picked was for the one before.
        .onChange(of: conflict) { old, new in
            guard old != nil, new != nil else { return }
            quotedIn = nil
            choice = .local
        }
    }

    private func buttons(_ kept: SyncRateChoice?) -> some View {
        HStack(spacing: 10) {
            Button("Later", action: leave)
                .buttonStyle(AppButtonStyle(isPrimary: false))
                .accessibilityIdentifier("conflict-later")
            Button(choice == .local ? "Keep this iPhone" : "Use iCloud") {
                // What is on screen now, not what the library says by the time it runs.
                guard let conflict else { return }
                let choice = choice
                let shown = choice == .remote ? kept : nil
                isDeciding = true
                Task {
                    let applied = await sync.resolve(conflict, choice, keeping: shown)
                    isDeciding = false
                    // Otherwise the page shows what it does now, to choose again.
                    if applied { leave() } else { askedAgain = true }
                }
            }
            .buttonStyle(AppButtonStyle(isPrimary: true))
            .disabled(isDeciding || conflict == nil || (choice == .remote && conflict?.needsQuoteCurrency == true && kept == nil))
            .accessibilityIdentifier("conflict-keep")
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(DesignSystem.Palette.bg100)
    }

    private func quotePicker(_ kept: SyncRateChoice?) -> some View {
        SettingsSection(note: quoteNote(kept)) {
            SettingsLinkRow(label: "Typed in", value: quotedIn ?? "Pick", isPanel: true, isOpen: currencies != nil, onFrame: { pickFrame = $0 }) {
                Panels.withoutAnimation { currencies = CurrencyRoute(anchor: pickFrame) }
            }
            .accessibilityIdentifier("conflict-typed-in")
        }
    }

    /// What keeping iCloud's rate does besides, once its currency is picked.
    private func quoteNote(_ kept: SyncRateChoice?) -> LocalizedStringKey {
        let intro = "The iCloud rate came from an older Obolo without its currency. To use it, pick the currency it was typed in."
        let again = askedAgain ? ["The rates here changed meanwhile. Check what it does now."] : []
        let effects = kept?.effects.map { $0.text(locale: locale) } ?? []
        return LocalizedStringKey(([intro] + again + effects).joined(separator: " "))
    }

    /// What keeping iCloud's rate does, in the currency picked.
    private var kept: SyncRateChoice? {
        guard let conflict, let quotedIn else { return nil }
        return conflict.keepingRemoteRate(quotedIn: quotedIn, in: SyncedDocument(document: model.document))
    }

    private struct CurrencyRoute: Identifiable {
        let id = UUID()
        let anchor: CGRect
    }

    private func leave() {
        if path.last == .conflict(id) { path.removeLast() }
    }

    private func version(_ title: String, _ side: SyncConflictChoice, _ record: SyncRecord?, in conflict: SyncConflict) -> some View {
        let isPicked = choice == side
        return Button {
            guard !isPicked else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            choice = side
        } label: {
            SettingsSection(title: title, isPicked: isPicked) {
                if let record {
                    ForEach(rows(record, side, in: conflict), id: \.label) { row in value(row) }
                } else {
                    Text("Deleted")
                        .font(DesignSystem.font(.sans, 15))
                        .foregroundStyle(DesignSystem.Palette.warning)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .formRow()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .accessibilityIdentifier("conflict-\(title)")
    }

    private struct Value {
        let label: String
        let text: String
        let differs: Bool
    }

    private func rows(_ record: SyncRecord, _ side: SyncConflictChoice, in conflict: SyncConflict) -> [Value] {
        let both = SyncWords.rows(conflict, document: model.document, calendar: model.calendar, locale: locale)
        // With the other side deleted, there is nothing to compare.
        let rows = both.isEmpty ? SyncWords.rows(record, document: model.document, calendar: model.calendar, locale: locale) : both
        return rows.map { Value(label: $0.label, text: side == .local ? $0.local : $0.remote, differs: $0.differs) }
    }

    private func value(_ row: Value) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: row.label)
                .font(DesignSystem.font(.sans, 15))
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .phoneFixedSize()
            Text(verbatim: row.text)
                .font(DesignSystem.font(.mono, 15))
                .monospacedDigit()
                .foregroundStyle(row.differs ? DesignSystem.Palette.warning : DesignSystem.Palette.ink)
                .multilineTextAlignment(.trailing)
                .phoneLineLimit(4)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .formRow()
    }
}

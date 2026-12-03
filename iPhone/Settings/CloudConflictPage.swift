import OboloCore
import SwiftUI
import UIKit

/// Both versions of one thing, and which to keep.
struct CloudConflictPage: View {
    let model: PhoneLibrary
    let sync: PhoneSync
    let id: SyncRecordID
    @Binding var path: [SettingsSheet.Page]

    @State private var choice = SyncConflictChoice.local
    @State private var isDeciding = false
    /// The currency iCloud's rate was typed in, when it came without one.
    @State private var quotedIn: String?
    @State private var currencies: CurrencyRoute?
    @State private var pickFrame: CGRect = .zero
    @Environment(\.locale) private var locale

    private var conflict: SyncConflict? { sync.status.conflicts.first { $0.recordID == id } }

    var body: some View {
        SettingsPage(title: "\(conflict.map { SyncWords.title($0.local ?? $0.remote ?? $0.base) } ?? "Conflict")", onClose: nil, trailing: { EmptyView() }) {
            if let conflict {
                version("This iPhone", .local, conflict.local, in: conflict)
                version("iCloud", .remote, conflict.remote, in: conflict)
                if conflict.needsQuoteCurrency { quotePicker }
                Text("Tap the one to keep. What differs is in yellow.")
                    .font(PhoneDS.font(.sans, 13))
                    .foregroundStyle(PhoneDS.Palette.inkMuted)
                    .padding(.horizontal, 16)
            }
        }
        .safeAreaInset(edge: .bottom) { buttons }
        .phonePanel($currencies, anchor: \.anchor, edge: .trailing) { _, close in
            FormCurrencyPanel(
                choices: conflict?.quoteChoices(from: model.currencyChoices) ?? [], current: quotedIn ?? "", note: "The currency it was typed in."
            ) { code in
                close()
                quotedIn = code
                choice = .remote
            } onClose: { close() }
        }
        // Decided here or elsewhere.
        .onChange(of: conflict == nil) { _, isGone in if isGone { leave() } }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button("Later", action: leave)
                .buttonStyle(PhoneButtonStyle(isPrimary: false))
                .accessibilityIdentifier("conflict-later")
            Button(choice == .local ? "Keep this iPhone" : "Use iCloud") {
                isDeciding = true
                Task {
                    await sync.resolve(id, choice, quotedIn: quotedIn)
                    isDeciding = false
                    leave()
                }
            }
            .buttonStyle(PhoneButtonStyle(isPrimary: true))
            .disabled(isDeciding || conflict == nil || needsQuote)
            .accessibilityIdentifier("conflict-keep")
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(PhoneDS.Palette.bg100)
    }

    /// iCloud's rate is picked, and has no currency yet.
    private var needsQuote: Bool {
        choice == .remote && conflict?.needsQuoteCurrency == true && quotedIn == nil
    }

    private var quotePicker: some View {
        SettingsSection(note: "The iCloud rate came from an older Obolo without its currency. To use it, pick the currency it was typed in.") {
            SettingsLinkRow(label: "Typed in", value: quotedIn ?? "Pick", isPanel: true, isOpen: currencies != nil, onFrame: { pickFrame = $0 }) {
                PhonePanels.withoutAnimation { currencies = CurrencyRoute(anchor: pickFrame) }
            }
            .accessibilityIdentifier("conflict-typed-in")
        }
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
                        .font(PhoneDS.font(.sans, 15))
                        .foregroundStyle(PhoneDS.Palette.warning)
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
                .font(PhoneDS.font(.sans, 15))
                .foregroundStyle(PhoneDS.Palette.inkMuted)
                .fixedSize()
            Text(verbatim: row.text)
                .font(PhoneDS.font(.mono, 15))
                .monospacedDigit()
                .foregroundStyle(row.differs ? PhoneDS.Palette.warning : PhoneDS.Palette.ink)
                .multilineTextAlignment(.trailing)
                .lineLimit(4)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .formRow()
    }
}

import OboloCore
import SwiftUI

/// Settings, over Home. Every change applies at once.
struct SettingsSheet: View {
    enum Page: Hashable {
        case rates, categories, data, restore, cloud, licenses
        case conflict(SyncRecordID)
        case importing(ImportFile)
    }

    let model: PhoneLibrary
    let reminders: PhoneReminders
    let onImport: () -> Void

    @State private var path: [Page]
    @State private var problem: String?
    @State private var notes = DataNotes()
    @Environment(\.dismiss) private var dismiss

    init(model: PhoneLibrary, reminders: PhoneReminders, path: [Page] = [], onImport: @escaping () -> Void = {}) {
        self.model = model
        self.reminders = reminders
        self.onImport = onImport
        _path = State(initialValue: path)
    }

    var body: some View {
        NavigationStack(path: $path) {
            SettingsRootPage(model: model, reminders: reminders, path: $path, write: write, onClose: { dismiss() })
                .navigationDestination(for: Page.self) { page in
                    switch page {
                    case .rates: RatesPage(model: model, write: write)
                    case .categories: CategoriesPage(model: model, write: write)
                    case .data:
                        DataPage(model: model, path: $path, notes: $notes) {
                            dismiss()
                            onImport()
                        }
                    case .licenses: LicensesPage()
                    case .cloud: if let sync = model.sync { CloudPage(model: model, sync: sync, path: $path) }
                    case .conflict(let id): if let sync = model.sync { CloudConflictPage(model: model, sync: sync, id: id, path: $path) }
                    case .restore: RestorePage(model: model, path: $path, notes: $notes)
                    case .importing(let file):
                        ImportPage(model: model, file: file) { result in
                            if let result { notes.spreadsheet = result.summary }
                            if case .importing = path.last { path.removeLast() }
                        }
                    }
                }
        }
        .phoneSheet()
        .alert("Couldn’t save", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }

    private func write(_ change: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await change() } catch { problem = error.localizedDescription }
        }
    }
}

/// How a page changes the library.
typealias SettingsWrite = (@escaping @MainActor () async throws -> Void) -> Void

private struct SettingsRootPage: View {
    let model: PhoneLibrary
    let reminders: PhoneReminders
    @Binding var path: [SettingsSheet.Page]
    let write: SettingsWrite
    let onClose: () -> Void

    @State private var currencyFrame: CGRect = .zero
    @State private var currencies: CurrencyRoute?
    /// The base picked, until it is confirmed. It stays while the alert goes, which names it.
    @State private var base: String?
    @State private var asksBase = false
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL

    private static let privacy = URL(string: "https://anguria.studio/obolo/privacy/")

    var body: some View {
        SettingsPage("Settings", onClose: onClose) {
            SettingsSection(title: "Money") {
                SettingsLinkRow(
                    label: "Base currency", value: model.document.settings.baseCurrency, isMono: true, isPanel: true,
                    onFrame: { currencyFrame = $0 }
                ) {
                    PhonePanels.withoutAnimation { currencies = CurrencyRoute(anchor: currencyFrame) }
                }
                SettingsLinkRow(label: "Exchange rates", value: model.document.settings.autoUpdateRates ? "Automatic" : "Off") {
                    path.append(.rates)
                }
                SettingsLinkRow(label: "Categories", value: "\(model.document.categories.count)", isMono: true) {
                    path.append(.categories)
                }
            }
            RemindersSection(model: model, reminders: reminders, write: write)
            SettingsSection(title: "App") {
                HStack(spacing: 12) {
                    Text("Theme")
                        .font(PhoneDS.font(.sans, 15))
                        .foregroundStyle(PhoneDS.Palette.ink)
                        .accessibilityHidden(true)
                    Spacer(minLength: 8)
                    FormSegments(
                        options: [(AppearanceSetting.dark, "Dark"), (.light, "Light"), (.auto, "Auto")],
                        selection: model.document.settings.appearance, label: "Theme"
                    ) { theme in
                        write { try await model.setAppearance(theme) }
                    }
                    .frame(width: 200)
                }
                .formRow()
            }
            SettingsSection(title: "Your data") {
                // Only a build that may sync has it.
                if let sync = model.sync, sync.environment != nil {
                    SettingsLinkRow(
                        label: "Sync with iCloud",
                        value: SyncWords.status(sync.status, hasReview: sync.review != nil, remoteError: sync.remoteError)
                    ) {
                        path.append(.cloud)
                    }
                }
                SettingsLinkRow(label: "Import & export", value: "") { path.append(.data) }
            }
            footer
        }
        .phonePanel($currencies, anchor: \.anchor, edge: .trailing) { _, close in
            FormCurrencyPanel(
                choices: model.currencyChoices, current: model.document.settings.baseCurrency, note: "Totals are in this currency."
            ) { code in
                guard code != model.document.settings.baseCurrency else { return close() }
                // Once the panel has gone, the alert can come.
                close {
                    base = code
                    asksBase = true
                }
            } onClose: { close() }
        }
        .alert(
            "Use \(base.map(currencyName) ?? "") for your totals?",
            isPresented: $asksBase, presenting: base
        ) { code in
            Button("Cancel", role: .cancel) {}
            Button("Change") { write { try await model.setBaseCurrency(code) } }
        } message: { code in
            Text(model.document.baseCurrencyChangeMessage(to: code))
        }
    }

    private func currencyName(_ code: String) -> String { locale.localizedString(forCurrencyCode: code) ?? code }

    private var footer: some View {
        VStack(spacing: 10) {
            HStack(spacing: 18) {
                if let privacy = Self.privacy {
                    Button("Privacy") { openURL(privacy) }
                        .font(PhoneDS.font(.sans, 15))
                        .foregroundStyle(PhoneDS.Palette.ink)
                        .frame(minHeight: 44)
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens in the browser")
                }
                Button("Licenses") { path.append(.licenses) }
                    .font(PhoneDS.font(.sans, 15))
                    .foregroundStyle(PhoneDS.Palette.ink)
                    .frame(minHeight: 44)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings-licenses")
            }
            Text(verbatim: Self.version)
                .font(PhoneDS.font(.mono, 12))
                .foregroundStyle(PhoneDS.Palette.inkDisabled)
        }
        .frame(maxWidth: .infinity)
    }

    private static let version: String = {
        let info = Bundle.main.infoDictionary
        return "Obolo \(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))"
    }()

    private struct CurrencyRoute: Identifiable {
        let id = UUID()
        let anchor: CGRect
    }
}

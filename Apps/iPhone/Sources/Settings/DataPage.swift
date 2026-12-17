import OboloCore
import SwiftUI
import UniformTypeIdentifiers

/// What the last import or restore came to, on the page they return to.
struct DataNotes: Equatable {
    var spreadsheet: String?
    var backup: String?
}

/// Settings › Import & export.
struct DataPage: View {
    let model: Library
    @Binding var path: [SettingsSheet.Page]
    @Binding var notes: DataNotes
    let onImport: () -> Void

    @State private var picksCSV = false
    @State private var problem: Problem?
    @Environment(\.locale) private var locale

    /// The Mac's types: a CSV renamed by a mail client often arrives as plain text.
    private static let csvTypes: [UTType] = [.commaSeparatedText, .plainText, .text]

    private struct Problem {
        let title: String
        let text: String
    }

    var body: some View {
        SettingsPage("Import & export") {
            SettingsSection(
                title: "Email & files",
                result: model.importSummaryLine(locale: locale)
            ) {
                SettingsActionRow(
                    title: "Import from email or files",
                    detail: "Obolo suggests subscriptions, you add each one",
                    action: onImport
                )
            }
            SettingsSection(title: "Spreadsheet", result: notes.spreadsheet) {
                SettingsActionRow(title: "Import CSV", detail: "You see every row before it’s added") { picksCSV = true }
                SettingsActionRow(title: "Export CSV", detail: "One row per subscription", action: export)
            }
            SettingsSection(title: "Backup", result: [notes.backup, lastBackup].compactMap { $0 }.joined(separator: " ").nilIfEmpty) {
                SettingsActionRow(title: "Back up", detail: "Everything in one file, except logos", action: backUp)
                SettingsActionRow(title: "Restore", detail: "Replaces everything on this iPhone") {
                    notes.backup = nil
                    path.append(.restore)
                }
            }
            SettingsSection(title: "Logos", note: "\(model.canFetchLogos ? model.logosNote : "Downloaded logos stay on this iPhone.")") {
                Toggle(isOn: Binding(get: { model.canFetchLogos }, set: { model.setFetchLogos($0) })) {
                    Text("Fetch logos from websites")
                        .font(DesignSystem.font(.sans, 15))
                        .foregroundStyle(DesignSystem.Palette.ink)
                }
                .tint(DesignSystem.Palette.accent)
                .formRow()
                .accessibilityIdentifier("logos-switch")
                if model.canFetchLogos { logos }
            }
        }
        .fileImporter(isPresented: $picksCSV, allowedContentTypes: Self.csvTypes) { read($0) }
        .alert(problem?.title ?? "", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: problem?.text ?? "")
        }
    }

    private var logos: some View {
        let missing = model.missingLogoCount, progress = model.logoFetchProgress
        let detail = progress.map { "Fetching \($0.done) of \($0.total)" }
            ?? model.missingLogosText
        return HStack(spacing: 12) {
            SettingsLines(title: "Fetch missing logos", detail: detail)
                .accessibilityElement(children: .combine)
            if progress == nil, missing > 0 {
                Button { Task { await model.fetchMissingLogos() } } label: { Text(verbatim: "Fetch") }
                    .buttonStyle(FormPillStyle(height: 30))
                    .accessibilityLabel(Text(verbatim: "Fetch missing logos"))
                    .accessibilityIdentifier("logos-fetch")
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 68)
    }

    private var lastBackup: String? {
        model.lastBackup.map { "Last backup \(DateFormatting.full($0, calendar: model.calendar))." }
    }

    private func read(_ picked: Result<URL, any Error>) {
        guard case .success(let url) = picked else { return }
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let file = try model.subscriptionFile(at: url)
            notes.spreadsheet = nil
            path.append(.importing(file))
        } catch {
            problem = Problem(title: "Obolo cannot import “\(url.lastPathComponent)”", text: Self.words(error))
        }
    }

    private func export() {
        do {
            ShareFile.present(try model.exportCSV())
        } catch {
            problem = Problem(title: "Obolo cannot export the file.", text: Self.words(error))
        }
    }

    private func backUp() {
        Task {
            do {
                ShareFile.present(try await model.backUp()) { model.backupWasShared() }
            } catch {
                problem = Problem(title: "Obolo cannot write the backup.", text: Self.words(error))
            }
        }
    }

    static func words(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

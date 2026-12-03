import OboloCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Import & export › Restore.
struct RestorePage: View {
    let model: PhoneLibrary
    @Binding var path: [SettingsSheet.Page]
    @Binding var notes: DataNotes

    @State private var kept: [BackupEntry] = []
    @State private var picksFile = false
    /// The backup being confirmed, with what it holds.
    @State private var picked: Picked?
    @State private var isRestoring = false
    @State private var problem: String?

    private struct Picked {
        let entry: BackupEntry
        let data: Data
    }

    var body: some View {
        SettingsPage("Restore") {
            if !kept.isEmpty {
                SettingsSection(title: "On this iPhone") {
                    ForEach(kept) { entry in
                        SettingsActionRow(title: entry.when(now: model.ledger.today, calendar: model.calendar), detail: entry.countText) {
                            pick(entry)
                        }
                    }
                }
            }
            SettingsSection(
                note: "Restoring replaces your subscriptions, categories, exchange rates and settings. Obolo asks before it does. Logos aren’t in a backup: fetch them again after."
            ) {
                SettingsActionRow(title: "Choose a file", detail: nil) { picksFile = true }
            }
        }
        .disabled(isRestoring)
        .onAppear { kept = model.keptBackups }
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            pick(BackupLibrary.entry(for: url, isChosenFile: true))
        }
        .confirmationDialog(
            picked?.entry.question(now: model.ledger.today, calendar: model.calendar) ?? "",
            isPresented: Binding { picked != nil } set: { if !$0 { picked = nil } }, titleVisibility: .visible, presenting: picked
        ) { picked in
            Button("Restore", role: .destructive) { restore(picked) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This replaces your subscriptions, categories, exchange rates and settings. Obolo saves a copy of the current library before restoring.")
        }
        .alert("Restore", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: problem ?? "")
        }
    }

    /// Its file is read now, while the system still lets it be, and checked before it is asked
    /// about.
    private func pick(_ entry: BackupEntry) {
        do {
            let data = try Data(contentsOf: entry.url)
            _ = try DocumentStore.decodeBackup(data)
            // Once the picker has gone, the question can come.
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                picked = Picked(entry: entry, data: data)
            }
        } catch {
            problem = "Obolo cannot restore that backup. \(DataPage.words(error))"
        }
    }

    private func restore(_ picked: Picked) {
        isRestoring = true
        Task {
            defer { isRestoring = false }
            do {
                try await model.restore(picked.data)
                let count = model.document.subscriptions.count
                notes.backup = "Obolo restored \(count == 1 ? "1 subscription" : "\(count) subscriptions") from "
                    + "\(picked.entry.isChosenFile ? picked.entry.url.lastPathComponent : "the backup")."
                if path.last == .restore { path.removeLast() }
            } catch {
                problem = "Obolo cannot restore that backup. \(DataPage.words(error))"
            }
        }
    }
}

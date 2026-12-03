import OboloCore
import SwiftUI
import UniformTypeIdentifiers

struct PhoneValidationView: View {
    let model: PhoneSyncModel

    @EnvironmentObject private var appDelegate: PhoneValidationAppDelegate
    @State private var editor: SubscriptionEdit?
    @State private var review: FirstSyncReview?
    @State private var export: JSONExport?
    @State private var exportName = "obolo-phone"
    @State private var isExporting = false
    @State private var errorMessage: String?
    @State private var isChangingSync = false
    @State private var isResolvingConflict = false
    /// For an iCloud rate that came without its currency: the one it was typed in.
    @State private var quotes: [SyncRecordID: String] = [:]

    var body: some View {
        NavigationStack {
            List {
                syncSection
                if !model.status.conflicts.isEmpty {
                    conflictSection
                }
                subscriptionsSection
                exportSection
            }
            .navigationTitle("Obolo Sync Validation")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $editor) { draft in
                SubscriptionEditor(draft: draft, model: model)
            }
            .sheet(item: $review) { proposed in
                PhoneFirstSyncReview(model: model, proposed: proposed)
            }
            .fileExporter(
                isPresented: $isExporting,
                document: export,
                contentType: .json,
                defaultFilename: exportName
            ) { result in
                if case .failure(let error) = result { errorMessage = error.localizedDescription }
                export = nil
            }
            .alert("Couldn’t complete action", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private var syncSection: some View {
        Section("iCloud Sync") {
            LabeledContent("Status", value: statusTitle)
            LabeledContent("Pending changes", value: model.status.pendingChangeCount.formatted())
            LabeledContent("Conflicts", value: model.status.conflicts.count.formatted())
            if let lastSync = model.status.lastSuccessfulSyncAt {
                LabeledContent("Last successful sync", value: lastSync.formatted(date: .abbreviated, time: .standard))
            }
            LabeledContent("Silent push registration", value: appDelegate.pushStatus)
            if let message = model.status.message {
                Text(message).foregroundStyle(.secondary)
            }
            if let message = model.errorMessage {
                Text(message).foregroundStyle(.red)
                if !model.isReady {
                    Button("Retry Loading Local Library") { changeSync { await model.load() } }
                        .disabled(isChangingSync)
                }
            }
            if let proposed = model.firstSyncReview {
                Button("Review First Sync") { review = proposed }
            }
            if model.isReady {
                Group {
                    if model.isSyncEnabled {
                        if model.status.requiresAccountApproval {
                            Button("Approve iCloud Account and Back Up") { changeSync { await model.approveAccount() } }
                        } else {
                            Button("Retry Sync") { changeSync { await model.retrySync() } }
                        }
                        Button("Turn Off Sync") { changeSync { await model.disableSync() } }
                    } else {
                        Button("Turn On Sync") { changeSync { await model.enableSync() } }
                    }
                }
                .disabled(isChangingSync)
            }
        }
    }

    private var statusTitle: String {
        if !model.isReady {
            return model.errorMessage == nil ? "Loading local data" : "Local data unavailable"
        }
        if model.errorMessage != nil { return "Needs attention" }
        if model.firstSyncReview != nil { return "Waiting for review" }
        switch model.status.phase {
        case .disabled: return "Off"
        case .preparing: return "Preparing"
        case .syncing: return "Syncing"
        case .current: return "Up to date"
        case .paused: return "Paused"
        case .failed: return "Failed"
        }
    }

    private var conflictSection: some View {
        Section("Conflicts") {
            ForEach(model.status.conflicts) { conflict in
                VStack(alignment: .leading, spacing: 8) {
                    ConflictValues(conflict: conflict)
                    Button("Keep iPhone Version") { resolve(conflict, choice: .local) }
                    if conflict.needsQuoteCurrency {
                        Picker("iCloud rate typed in", selection: Binding(
                            get: { quotes[conflict.recordID] ?? "" },
                            set: { quotes[conflict.recordID] = $0.isEmpty ? nil : $0 }
                        )) {
                            Text("Pick a currency").tag("")
                            ForEach(conflict.quoteChoices(from: model.document.currencyChoices), id: \.self) { Text($0).tag($0) }
                        }
                    }
                    if let quote = quotes[conflict.recordID],
                       let kept = conflict.keepingRemoteRate(quotedIn: quote, in: SyncedDocument(document: model.document)) {
                        ForEach(kept.effects, id: \.self) { Text($0.text(locale: .current)).font(.footnote).foregroundStyle(.secondary) }
                    }
                    Button("Keep iCloud Version") { resolve(conflict, choice: .remote) }
                        .disabled(conflict.needsQuoteCurrency && quotes[conflict.recordID] == nil)
                }
                .buttonStyle(.borderless)
                .disabled(isResolvingConflict || !model.isSyncEnabled)
            }
        }
    }

    private var subscriptionsSection: some View {
        Section("Subscriptions (\(model.document.subscriptions.count))") {
            if model.document.subscriptions.isEmpty && model.isReady {
                Text("No subscriptions").foregroundStyle(.secondary)
            }
            ForEach(model.document.subscriptions.sorted(by: subscriptionOrder)) { subscription in
                Button {
                    editor = SubscriptionEdit(subscription: subscription)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(subscription.name).foregroundStyle(.primary)
                        Text(priceDescription(subscription.price, subscription.currency, subscription.cycle))
                            .font(.subheadline).foregroundStyle(.secondary)
                        if !subscription.notes.isEmpty {
                            Text(subscription.notes).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
            }
            Button("Add Subscription", systemImage: "plus") {
                editor = SubscriptionEdit()
            }
            .disabled(!model.isReady)
        }
    }

    private var exportSection: some View {
        Section("JSON Files") {
            if let trace = CloudSyncTrace.shared.url {
                ShareLink("Export trace", item: trace)
            }
            Button("Export Local Library to Files") {
                prepareExport(name: "obolo-phone") { try await model.exportLocalJSON() }
            }
            .disabled(!model.isReady)
            if let backupURL = model.backupURL {
                Button("Export Pre-sync Backup to Files") {
                    prepareExport(name: backupURL.deletingPathExtension().lastPathComponent) {
                        try Data(contentsOf: backupURL)
                    }
                }
            }
        }
    }

    private func subscriptionOrder(_ lhs: Subscription, _ rhs: Subscription) -> Bool {
        let order = lhs.name.localizedStandardCompare(rhs.name)
        if order == .orderedSame { return lhs.id.uuidString < rhs.id.uuidString }
        return order == .orderedAscending
    }

    private func prepareExport(name: String, load: @escaping () async throws -> Data) {
        Task {
            do {
                export = JSONExport(bytes: try await load())
                exportName = name
                isExporting = true
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func changeSync(_ action: @escaping () async -> Void) {
        guard !isChangingSync else { return }
        isChangingSync = true
        Task {
            await action()
            isChangingSync = false
        }
    }

    private func resolve(_ conflict: SyncConflict, choice: SyncConflictChoice) {
        guard !isResolvingConflict, model.status.conflicts.contains(conflict) else { return }
        isResolvingConflict = true
        Task {
            let keeping = quotes[conflict.recordID].flatMap {
                conflict.keepingRemoteRate(quotedIn: $0, in: SyncedDocument(document: model.document))
            }
            await model.resolveConflict(conflict, choice: choice, keeping: choice == .remote ? keeping : nil)
            isResolvingConflict = false
        }
    }
}

private struct SubscriptionEdit: Identifiable {
    let id = UUID()
    let subscription: Subscription?
    var name: String
    var price: String
    var notes: String

    init(subscription: Subscription? = nil) {
        self.subscription = subscription
        name = subscription?.name ?? ""
        price = subscription.map { NSDecimalNumber(decimal: $0.price).stringValue } ?? ""
        notes = subscription?.notes ?? ""
    }

    var parsedPrice: Decimal? {
        let input = price.trimmingCharacters(in: .whitespacesAndNewlines)
        let separator = Locale.current.decimalSeparator ?? "."
        let normalized = input.replacingOccurrences(of: separator, with: ".")
        guard normalized.wholeMatch(of: /(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)/) != nil else { return nil }
        return Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX"))
    }
}

private struct SubscriptionEditor: View {
    @State var draft: SubscriptionEdit
    let model: PhoneSyncModel

    @Environment(\.dismiss) private var dismiss
    @State private var isSaving = false
    @State private var confirmDelete = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $draft.name)
                TextField("Price (\(draft.subscription?.currency ?? "EUR"))", text: $draft.price)
                    .keyboardType(.decimalPad)
                TextField("Notes", text: $draft.notes, axis: .vertical)
                    .lineLimit(3...8)
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                }
                if draft.subscription != nil {
                    Button("Delete Subscription", role: .destructive) { confirmDelete = true }
                }
            }
            .navigationTitle(draft.subscription == nil ? "Add Subscription" : "Edit Subscription")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(isSaving || draft.parsedPrice == nil || draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .confirmationDialog("Delete \(draft.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Subscription", role: .destructive, action: delete)
            }
            .interactiveDismissDisabled(isSaving)
        }
    }

    private func save() {
        guard let price = draft.parsedPrice else { return }
        performEdit {
            try await model.saveRow(id: draft.subscription?.id, name: draft.name, price: price, notes: draft.notes)
        }
    }

    private func delete() {
        guard let id = draft.subscription?.id else { return }
        performEdit { try await model.deleteRow(id) }
    }

    private func performEdit(_ action: @escaping () async throws -> Void) {
        guard !isSaving else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await action()
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct JSONExport: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let bytes: Data

    init(bytes: Data) { self.bytes = bytes }

    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.bytes = bytes
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

private func priceDescription(_ price: Decimal, _ currency: String, _ cycle: BillingCycle) -> String {
    "\(currency) \(NSDecimalNumber(decimal: price).stringValue) \(cycle.perUnitSuffix)"
}

private struct PhoneFirstSyncReview: View {
    let model: PhoneSyncModel
    @State var proposed: FirstSyncReview

    @Environment(\.dismiss) private var dismiss
    @State private var isWorking = false

    private var isCurrent: Bool { model.firstSyncReview?.id == proposed.id }

    private var downloadableLogos: [SyncedSubscription] {
        let conflictedIDs = Set(proposed.result.conflicts.map(\.recordID))
        let remoteRecords = proposed.remote.recordMap
        return proposed.result.document.subscriptions.filter { row in
            let id = SyncRecordID.subscription(row.id)
            guard proposed.logoIDs.contains(id), !conflictedIDs.contains(id),
                  case .subscription(let source) = remoteRecords[id] else { return false }
            return source.icon == row.icon && source.icon.imageFilename != nil
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Confirm to apply these changes. Cancel turns off sync on this iPhone.")
                        .foregroundStyle(.secondary)
                    if isWorking {
                        ProgressView("Checking iCloud")
                    } else if let updated = model.firstSyncReview, !isCurrent {
                        Text("The library changed. Review the updated changes before continuing.")
                        Button("Review Updated Changes") { proposed = updated }
                    }
                    if let message = model.errorMessage ?? model.status.message {
                        Text(message).foregroundStyle(.secondary)
                    }
                }
                changes("On This iPhone", proposed.result.changesForLocalStore, existing: proposed.local.recordMap)
                changes("In iCloud", proposed.result.changesForRemoteStore, existing: proposed.remote.recordMap)
                if !proposed.result.conflicts.isEmpty {
                    Section("Conflicts (\(proposed.result.conflicts.count))") {
                        Text("Choose which version to keep after continuing.").foregroundStyle(.secondary)
                        ForEach(proposed.result.conflicts) { conflict in
                            ConflictValues(conflict: conflict)
                        }
                    }
                }
                if !downloadableLogos.isEmpty {
                    Section("Download Logos") {
                        ForEach(downloadableLogos) { Text($0.name) }
                    }
                }
            }
            .navigationTitle("Review First Sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel).disabled(isWorking)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Confirm", action: confirm).disabled(!isCurrent || isWorking)
                }
            }
            .interactiveDismissDisabled()
            .onChange(of: model.firstSyncReview?.id) { _, id in
                if id == nil { dismiss() }
            }
        }
    }

    private func confirm() {
        guard isCurrent, !isWorking else { return }
        isWorking = true
        let reviewID = proposed.id
        Task {
            await model.approveFirstSync(reviewID)
            isWorking = false
        }
    }

    private func cancel() {
        guard !isWorking else { return }
        isWorking = true
        Task {
            await model.cancelFirstSync()
            isWorking = false
            if !model.isSyncEnabled || model.firstSyncReview == nil {
                dismiss()
            }
        }
    }

    private func changes(
        _ title: String, _ changes: SyncChangeSet, existing: [SyncRecordID: SyncRecord]
    ) -> some View {
        Section("\(title) (\(changes.changes.count))") {
            if changes.changes.isEmpty {
                Text("No changes").foregroundStyle(.secondary)
            }
            ForEach(changes.changes, id: \.recordID) { change in
                let previous = existing[change.recordID]
                switch change {
                case .save(let record):
                    let action = previous == nil ? "Add" : "Update"
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(action) \(recordTitle(record))").font(.headline)
                        if let previous {
                            RecordValue(title: "Before", record: previous)
                        }
                        RecordValue(title: "After", record: record)
                    }
                case .delete:
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Remove \(recordTitle(previous))").font(.headline)
                        RecordValue(title: "Before", record: previous)
                    }
                }
            }
        }
    }
}

private struct ConflictValues: View {
    let conflict: SyncConflict

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(recordTitle(conflict.local ?? conflict.remote ?? conflict.base)).font(.headline)
            RecordValue(title: "This iPhone", record: conflict.local)
            RecordValue(title: "iCloud", record: conflict.remote)
        }
    }
}

private struct RecordValue: View {
    let title: String
    let record: SyncRecord?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline.weight(.semibold))
            switch record {
            case .subscription(let row):
                Text(row.name)
                Text(priceDescription(row.price, row.currency, row.cycle))
                Text(row.notes.isEmpty ? "No notes" : row.notes)
            case .category(let category):
                Text(category.name)
            case .preferences(let data):
                Text("Base currency \(data.preferences.baseCurrency)")
                Text("Default reminder \(data.preferences.defaultReminderLeadDays) days before")
            case .manualRate(let currency, let rate):
                Text("\(currency) \(rate.value.formatted())")
            case nil:
                Text("Deleted")
            }
            if let record {
                DisclosureGroup("Record JSON") {
                    Text(encodedRecord(record))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    private func encodedRecord(_ record: SyncRecord) -> String {
        do {
            return String(decoding: try DocumentStore.makeEncoder().encode(record), as: UTF8.self)
        } catch {
            return error.localizedDescription
        }
    }
}

private func recordTitle(_ record: SyncRecord?) -> String {
    switch record {
    case .subscription(let row): return row.name
    case .category(let category): return "category \(category.name)"
    case .preferences: return "data settings"
    case .manualRate(let currency, _): return "\(currency) exchange rate"
    case nil: return "record"
    }
}

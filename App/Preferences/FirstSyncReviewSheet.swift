import SwiftUI
import OboloCore

struct FirstSyncReviewSheet: View {
    let review: FirstSyncReview
    let pairedResult: SyncMergeResult?
    let isCurrent: Bool
    let errorMessage: String?
    let isChecking: Bool
    let cancel: () -> Void
    let confirm: (Bool) -> Void
    let refresh: () -> Void
    @FocusState private var reviewHasFocus: Bool
    @State private var hasLeftReview = false
    @State private var useICloudMatches = true

    private var result: SyncMergeResult {
        useICloudMatches ? pairedResult ?? review.result : review.result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Review first sync").font(.title2.bold())
            Text("Continue to apply these changes. Cancel turns off sync on this Mac.")
            if pairedResult != nil {
                Toggle("Use iCloud versions of matching subscriptions", isOn: $useICloudMatches)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    changes("On this Mac", result.changesForLocalStore, existing: review.local.recordMap)
                    changes("In iCloud", result.changesForRemoteStore, existing: review.remote.recordMap)
                    if !logos.isEmpty {
                        VStack(alignment: .leading) {
                            Text("Download logos").font(.headline)
                            ForEach(logos) { Text($0.name) }
                        }
                    }
                    if !result.conflicts.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Conflicts (\(result.conflicts.count))").font(.headline)
                            Text("Both versions stay available. Choose which to keep in Settings after syncing.")
                            ForEach(result.conflicts) { conflict in
                                VStack(alignment: .leading) {
                                    Text(syncRecordTitle(conflict.local ?? conflict.remote ?? conflict.base))
                                    Text("This Mac · \(syncRecordSummary(conflict.local))")
                                    Text("iCloud · \(syncRecordSummary(conflict.remote))")
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Start on the changes. Tab moves to Cancel, and returning to the changes
            // by keyboard shows their focus ring too.
            .focusable()
            .focused($reviewHasFocus)
            .focusEffectDisabled(!hasLeftReview)
            .onChange(of: reviewHasFocus) { hadFocus, hasFocus in
                if hadFocus && !hasFocus { hasLeftReview = true }
            }
            Divider()
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.secondary)
            }
            if !isCurrent {
                Text("The library changed. Review the updated changes before continuing.")
            }
            HStack {
                if isChecking {
                    ProgressView().controlSize(.small)
                    Text("Checking iCloud").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                if isCurrent {
                    Button("Continue") { confirm(useICloudMatches && pairedResult != nil) }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Review Updated Changes", action: refresh).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 440, height: 400)
    }

    private var logos: [SyncedSubscription] {
        let conflicts = Set(result.conflicts.map(\.recordID))
        let remote = review.remote.recordMap
        return result.document.subscriptions.filter { subscription in
            let id = SyncRecordID.subscription(subscription.id)
            guard review.logoIDs.contains(id), !conflicts.contains(id),
                  case .subscription(let source) = remote[id] else { return false }
            return source.icon == subscription.icon && source.icon.imageFilename != nil
        }
    }

    private func changes(
        _ title: String, _ changes: SyncChangeSet, existing: [SyncRecordID: SyncRecord]
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(title) (\(changes.changes.count))").font(.headline)
            ForEach(changes.changes, id: \.recordID) { change in
                switch change {
                case .save(let record):
                    let action = existing[record.id] == nil ? "Add" : "Update"
                    VStack(alignment: .leading) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(syncRecordTitle(record))
                            Spacer()
                            Text(action).foregroundStyle(.secondary)
                        }
                        if case .subscription(let value) = record {
                            Text("\(value.currency) \(value.price, format: .number) \(value.cycle.perUnitSuffix)")
                                .foregroundStyle(.secondary)
                        } else if case .category = record {
                            EmptyView()
                        } else {
                            Text(syncRecordSummary(record)).foregroundStyle(.secondary)
                        }
                    }
                case .delete(let id):
                    Text("Remove · \(syncRecordTitle(existing[id]))")
                }
            }
        }
    }
}

func syncRecordTitle(_ record: SyncRecord?) -> String {
    switch record {
    case .subscription(let subscription):
        return "Subscription: \(subscription.name)"
    case .category(let category):
        return "Category: \(category.name)"
    case .preferences:
        return "Data settings"
    case .manualRate(let currency, _):
        return "Exchange rate: \(currency)"
    case nil:
        return "Deleted item"
    }
}

func syncRecordSummary(_ record: SyncRecord?) -> String {
    switch record {
    case .subscription(let subscription):
        return "\(subscription.name), \(subscription.currency) \(subscription.price) \(subscription.cycle.perUnitSuffix)"
    case .category(let category):
        return category.name
    case .preferences(let value):
        return "\(value.preferences.baseCurrency), reminder \(value.preferences.defaultReminderLeadDays) days before"
    case .manualRate(let currency, let rate):
        return rate.text(for: currency, locale: .current)
    case nil:
        return "Deleted"
    }
}

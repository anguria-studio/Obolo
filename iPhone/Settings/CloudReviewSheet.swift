import OboloCore
import SwiftUI

/// The first sync, before anything changes: what goes to each side, and what is on both.
struct CloudReviewSheet: View {
    let sync: PhoneSync
    let review: FirstSyncReview
    /// Shows another, or none.
    let onShow: (FirstSyncReview?) -> Void

    @Environment(\.locale) private var locale

    private var isCurrent: Bool { sync.review?.id == review.id }

    var body: some View {
        SettingsPage("First sync", onClose: { onShow(nil) }) {
            changes("On this iPhone", review.result.changesForLocalStore, existing: review.local.recordMap)
            changes("In iCloud", review.result.changesForRemoteStore, existing: review.remote.recordMap)
            logos
            both
            Text(note)
                .font(PhoneDS.font(.sans, 13))
                .foregroundStyle(isCurrent && sync.remoteError == nil ? PhoneDS.Palette.inkMuted : PhoneDS.Palette.warning)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.top, -14)
        }
        .safeAreaInset(edge: .bottom) { buttons }
        .phoneSheet()
        .interactiveDismissDisabled(sync.isActing)
    }

    private var note: String {
        if let error = sync.remoteError { return error }
        if sync.isActing { return "Checking iCloud" }
        return isCurrent
            ? "Nothing changes until you continue. Obolo made a backup first."
            : "The library changed. Review the updated changes before continuing."
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button("Cancel") {
                let review = sync.review ?? review
                onShow(nil)
                // Cancel turns it off, and changes nothing.
                Task { await sync.cancel(review) }
            }
            .buttonStyle(PhoneButtonStyle(isPrimary: false))
            .accessibilityIdentifier("review-cancel")
            if isCurrent {
                Button("Continue") { Task { await sync.confirm(review) } }
                    .buttonStyle(PhoneButtonStyle(isPrimary: true))
                    .accessibilityIdentifier("review-continue")
            } else {
                Button("Review again") { onShow(sync.review) }
                    .buttonStyle(PhoneButtonStyle(isPrimary: true))
                    .accessibilityIdentifier("review-again")
            }
        }
        .disabled(sync.isActing)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(PhoneDS.Palette.bg100)
    }

    @ViewBuilder
    private func changes(_ title: String, _ changes: SyncChangeSet, existing: [SyncRecordID: SyncRecord]) -> some View {
        if !changes.changes.isEmpty {
            SettingsSection(title: "\(title) · \(changes.changes.count)") {
                ForEach(changes.changes, id: \.recordID) { change in
                    switch change {
                    case .save(let record): row(record, existing[record.id] == nil ? "Add" : "Update")
                    case .delete(let id): row(existing[id], "Remove")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var logos: some View {
        let logos = SyncWords.logos(review)
        if !logos.isEmpty {
            SettingsSection(title: "Download logos · \(logos.count)") {
                ForEach(logos) { row(.subscription($0), nil) }
            }
        }
    }

    @ViewBuilder
    private var both: some View {
        let conflicts = review.result.conflicts
        if !conflicts.isEmpty {
            SettingsSection(title: "In both · \(conflicts.count)") {
                ForEach(conflicts) { conflict in
                    SettingsLines(title: SyncWords.title(conflict.local ?? conflict.remote ?? conflict.base), detail: "You choose after syncing")
                        .padding(.horizontal, 16)
                        .frame(minHeight: 60)
                        .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func row(_ record: SyncRecord?, _ action: String?) -> some View {
        HStack(spacing: 12) {
            if case .subscription(let value) = record { PhoneIcon(subscription: value.subscription, size: 34) }
            SettingsLines(title: SyncWords.title(record), detail: SyncWords.detail(record, locale: locale))
            if let action {
                Text(verbatim: action)
                    .phoneLabel(size: 11)
                    .fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: action))
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 56)
        .accessibilityElement(children: .combine)
    }
}

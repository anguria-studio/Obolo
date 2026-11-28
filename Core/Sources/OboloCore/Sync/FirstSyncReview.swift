import Foundation

/// A complete fetch from the first sync. A new record or logo revision gets a new batch ID.
public struct FirstSyncBatch: Sendable {
    public let id: UUID
    public let logoIDs: Set<SyncRecordID>
    private let approvedReviewID: UUID?

    public init(id: UUID, logoIDs: Set<SyncRecordID>, approvedReviewID: UUID? = nil) {
        self.id = id
        self.logoIDs = logoIDs
        self.approvedReviewID = approvedReviewID
    }

    /// Returns the review to show, or nil when the caller can apply this merge.
    /// Once a review is open, a change on either side requires a fresh decision.
    public func requiredReview(
        for result: SyncMergeResult, local: SyncedDocument, remote: SyncedDocument,
        previous: FirstSyncReview?
    ) -> FirstSyncReview? {
        if let previous, previous.batchID == id, previous.local == local,
           previous.remote == remote, previous.result == result {
            return approvedReviewID == previous.id ? nil : previous
        }
        guard previous != nil || approvedReviewID != nil || (!local.subscriptions.isEmpty && !remote.subscriptions.isEmpty) else {
            return nil
        }
        return FirstSyncReview(batchID: id, local: local, remote: remote, result: result, logoIDs: logoIDs)
    }
}

/// The two inputs and exact merge presented to the user. Approval lasts for one session.
public struct FirstSyncReview: Identifiable, Equatable, Sendable {
    public let id = UUID()
    fileprivate let batchID: UUID
    public let local: SyncedDocument
    public let remote: SyncedDocument
    public let result: SyncMergeResult
    public let logoIDs: Set<SyncRecordID>
}

import Foundation
import OboloCore

/// A first review by what it is about: the pairs, and what only one side has.
struct CloudReviewContents {
    let pairs: [FirstSyncPair]
    /// Subscriptions for the other side, without those in a pair.
    let here: [SyncChange]
    let there: [SyncChange]
    /// Everything else that goes over: categories, settings, rates.
    let otherHere: [SyncChange]
    let otherThere: [SyncChange]
    let logos: [SyncedSubscription]
    let conflicts: [SyncConflict]

    /// `result` is what the review comes to with what is picked.
    init(review: FirstSyncReview, result: SyncMergeResult) {
        let pairs = FirstSyncMatch.pairs(local: review.local, remote: review.remote)
        self.pairs = pairs
        let local = Set(pairs.map { SyncRecordID.subscription($0.local.id) })
        let remote = Set(pairs.map { SyncRecordID.subscription($0.remote.id) })
        // A copy that is replaced, or a category that joins, isn't something that is only there.
        func split(_ changes: SyncChangeSet, without ids: Set<SyncRecordID>) -> (subscriptions: [SyncChange], others: [SyncChange]) {
            let saves = changes.changes.filter { if case .save = $0 { !ids.contains($0.recordID) } else { false } }
            return (
                saves.filter { if case .subscription = $0.recordID { true } else { false } },
                saves.filter { if case .subscription = $0.recordID { false } else { true } }
            )
        }
        let toRemote = split(result.changesForRemoteStore, without: local), toLocal = split(result.changesForLocalStore, without: remote)
        here = toRemote.subscriptions
        otherHere = toRemote.others
        // What is here already and only moves to iCloud's category is not from iCloud.
        let known = Set(review.local.subscriptions.map { SyncRecordID.subscription($0.id) })
        let theirs = Set(review.remote.recordMap.keys)
        there = toLocal.subscriptions.filter { !known.contains($0.recordID) || theirs.contains($0.recordID) }
        otherThere = toLocal.others
        logos = SyncWords.logos(review).filter { !remote.contains(.subscription($0.id)) }
        conflicts = result.conflicts
    }

    /// "iCloud’s 12 replace the ones here."
    func useText(kept: Set<FirstSyncPair.ID>) -> String {
        let count = pairs.count { !kept.contains($0.id) }
        guard count > 0 else { return "None is ticked: both stay." }
        guard count == pairs.count else { 
            let rest = pairs.count - count
            return "iCloud’s \(count) \(count == 1 ? "replaces the one" : "replace the ones") here, and \(rest) \(rest == 1 ? "stays" : "stay") as two."
        }
        return count == 1 ? "iCloud’s replaces the one here." : "iCloud’s \(count) replace the ones here."
    }
}

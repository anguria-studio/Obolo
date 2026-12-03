import Foundation

/// The same subscription, added separately on the two sides of a first sync: one name, two ids.
public struct FirstSyncPair: Hashable, Sendable, Identifiable {
    public struct ID: Hashable, Sendable {
        public let local: Subscription.ID
        public let remote: Subscription.ID

        public init(local: Subscription.ID, remote: Subscription.ID) {
            self.local = local
            self.remote = remote
        }
    }

    public let local: SyncedSubscription
    public let remote: SyncedSubscription

    public var id: ID { ID(local: local.id, remote: remote.id) }
}

/// What two libraries that never met have in common.
public enum FirstSyncMatch {
    /// The pairs, by name. A name that is on a side more than once pairs only with the same
    /// price, currency and cycle. A record that is already on both sides is in no pair.
    public static func pairs(local: SyncedDocument, remote: SyncedDocument) -> [FirstSyncPair] {
        let localIDs = Set(local.subscriptions.map(\.id)), remoteIDs = Set(remote.subscriptions.map(\.id))
        let localNames = Dictionary(grouping: local.subscriptions) { key($0.name) }
        let remoteNames = Dictionary(grouping: remote.subscriptions) { key($0.name) }
        var pairs: [FirstSyncPair] = []
        for (name, localAll) in localNames where !name.isEmpty {
            guard let remoteAll = remoteNames[name] else { continue }
            let here = localAll.filter { !remoteIDs.contains($0.id) }.sorted(by: inOrder)
            var there = remoteAll.filter { !localIDs.contains($0.id) }.sorted(by: inOrder)
            let isPlain = localAll.count == 1 && remoteAll.count == 1
            for one in here {
                guard let index = there.firstIndex(where: {
                    isPlain || ($0.price == one.price && $0.currency == one.currency && $0.cycle == one.cycle)
                }) else { continue }
                pairs.append(FirstSyncPair(local: one, remote: there.remove(at: index)))
            }
        }
        return pairs.sorted { left, right in
            switch left.local.name.localizedStandardCompare(right.local.name) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: inOrder(left.local, right.local)
            }
        }
    }

    /// Where each local category that has a namesake on the other side goes. One whose id is
    /// there already stays.
    public static func categories(local: SyncedDocument, remote: SyncedDocument) -> [Category.ID: Category.ID] {
        let remoteIDs = Set(remote.categories.map(\.id))
        var byName: [String: Category.ID] = [:]
        for category in remote.categories.sorted(by: { ($0.sortOrder, $0.id.uuidString) < ($1.sortOrder, $1.id.uuidString) }) {
            let name = key(category.name)
            if !name.isEmpty, byName[name] == nil { byName[name] = category.id }
        }
        var result: [Category.ID: Category.ID] = [:]
        for category in local.categories where !remoteIDs.contains(category.id) {
            if let target = byName[key(category.name)] { result[category.id] = target }
        }
        return result
    }

    /// Trimmed, and without case or accents.
    static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func inOrder(_ left: SyncedSubscription, _ right: SyncedSubscription) -> Bool {
        (left.createdAt, left.id.uuidString) < (right.createdAt, right.id.uuidString)
    }
}

extension SyncMerge {
    /// The first merge, with the other side's version in place of some of this one's.
    ///
    /// The replaced copies, and this side's categories that have a namesake there, leave this
    /// side before the merge. Neither they nor their absence is ever a change for the other
    /// side, which never had them. Only a local id that is in a pair of these two documents is
    /// replaced.
    public static func merge(
        base: SyncedDocument, local: SyncedDocument, remote: SyncedDocument, replacing chosen: Set<Subscription.ID>,
        today: Date, calendar: Calendar
    ) throws -> SyncMergeResult {
        try merge(base: base, local: local, remote: remote, today: today, calendar: calendar) { local, remote in
            local.joined(to: remote, replacing: chosen)
        }
    }
}

extension SyncedDocument {
    /// This side without what the other side's version stands in for.
    func joined(to remote: SyncedDocument, replacing chosen: Set<Subscription.ID>) -> SyncedDocument {
        let dropped = Set(FirstSyncMatch.pairs(local: self, remote: remote).map(\.local.id)).intersection(chosen)
        let moved = FirstSyncMatch.categories(local: self, remote: remote)
        var result = self
        result.subscriptions = subscriptions.filter { !dropped.contains($0.id) }.map { subscription in
            var subscription = subscription
            subscription.categoryID = moved[subscription.categoryID] ?? subscription.categoryID
            return subscription
        }
        // With the other side's own in their place, so that what moved to them is at home here.
        // One that is here already, under its own id, stays as it is here: an edit made here
        // to it is still this side's to merge.
        let targets = Set(moved.values)
        let kept = categories.filter { moved[$0.id] == nil }
        let keptIDs = Set(kept.map(\.id))
        result.categories = kept + remote.categories.filter { targets.contains($0.id) && !keptIDs.contains($0.id) }
        return result
    }
}

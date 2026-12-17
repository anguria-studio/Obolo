import Foundation
import OboloCore

/// When Home shows onboarding, and what ends it. It is of this launch only.
struct Onboarding: Equatable {
    enum Stage: Equatable {
        /// Home's own content: charts, or the wait, or why the library can't be read.
        case home
        case empty
        /// The first subscription is in.
        case first(Subscription.ID)

        var first: Subscription.ID? {
            if case .first(let id) = self { id } else { nil }
        }
    }

    /// The first subscription, saved from Add here.
    private(set) var first: Subscription.ID?
    /// Add is open over it: what is saved there shows once it has closed.
    private(set) var isAdding = false

    /// `ids` is the library's subscriptions, cancelled ones too; `nil` while it is not read.
    /// While iCloud is first looked in, what comes in waits for the look to end.
    func stage(_ ids: [Subscription.ID]?, isLookingInCloud: Bool = false) -> Stage {
        guard let ids else { return .home }
        if ids.isEmpty { return .empty }
        if let first, ids.contains(first), isAdding || ids.count == 1 { return .first(first) }
        if isLookingInCloud { return .empty }
        return isAdding && first == nil && ids.count == 1 ? .empty : .home
    }

    /// Add opened over Home.
    mutating func addOpened(_ ids: [Subscription.ID]?, isLookingInCloud: Bool = false) {
        isAdding = stage(ids, isLookingInCloud: isLookingInCloud) != .home
    }

    /// Add closed, saved or not.
    mutating func addClosed(_ ids: [Subscription.ID]?) {
        guard isAdding else { return }
        isAdding = false
        // One saved is the first; one more ends it.
        first = ids?.count == 1 ? ids?.first : nil
    }

    /// Go to Home, or another tab.
    mutating func end() {
        first = nil
        isAdding = false
    }
}

/// iCloud turned on from the empty Home: it looks until the first fetch from iCloud has
/// come in or failed, and for at least 0.8 s, so a quick answer doesn't flash.
struct CloudLook: Equatable {
    enum Phase: Equatable {
        case idle
        case looking
        /// Until Retry, or a sync that works after all.
        case failed
    }

    static let least: TimeInterval = 0.8

    private(set) var phase = Phase.idle
    private(set) var since: Date?
    /// Turn on, or Retry, hasn't returned: what sync says is from before.
    private(set) var isStarting = false

    /// Turn on, or Retry.
    mutating func start(at now: Date) {
        phase = .looking
        since = now
        isStarting = true
    }

    /// Turn on, or Retry, has returned.
    mutating func started() { isStarting = false }

    /// What sync says now. Returns how long until it can tell again, while the least time
    /// holds back an answer.
    @discardableResult
    mutating func update(isOn: Bool, status: CloudSyncSnapshot, hasReview: Bool, remoteError: String? = nil, now: Date) -> TimeInterval? {
        guard phase != .idle, let since, !isStarting else { return nil }
        let fetched = hasReview || status.lastSuccessfulSyncAt.map { $0 >= since } == true
        let next: Phase
        if fetched || (!isOn && status.phase == .disabled) {
            // In, or turned off meanwhile.
            next = .idle
        } else if !isOn || remoteError != nil || [.failed, .paused].contains(status.phase) {
            next = .failed
        } else {
            next = .looking
        }
        guard next != phase else { return nil }
        if phase == .looking {
            let left = Self.least - now.timeIntervalSince(since)
            if left > 0 { return left }
        }
        phase = next
        return nil
    }
}

enum OnboardingText {
    /// "/ mo", "/ 3 mo": the Mac's spaced form of the cycle.
    static func period(_ cycle: BillingCycle) -> String {
        let (count, unit) = cycle.compactPeriod
        return count == 1 ? "/ \(unit.abbreviation)" : "/ \(count) \(unit.abbreviation)"
    }
}

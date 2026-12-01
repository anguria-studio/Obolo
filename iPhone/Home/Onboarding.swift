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
    func stage(_ ids: [Subscription.ID]?) -> Stage {
        guard let ids else { return .home }
        if ids.isEmpty { return .empty }
        if let first, ids.contains(first), isAdding || ids.count == 1 { return .first(first) }
        return isAdding && first == nil && ids.count == 1 ? .empty : .home
    }

    /// Add opened over Home.
    mutating func addOpened(_ ids: [Subscription.ID]?) {
        isAdding = stage(ids) != .home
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

enum OnboardingText {
    /// "/ mo", "/ 3 mo": the Mac's spaced form of the cycle.
    static func period(_ cycle: BillingCycle) -> String {
        let (count, unit) = cycle.compactPeriod
        return count == 1 ? "/ \(unit.abbreviation)" : "/ \(count) \(unit.abbreviation)"
    }
}

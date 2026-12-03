import Foundation
import OboloCore

/// Something about a subscription to fix: Home's ⚠ list.
///
/// An active or trial subscription needs attention if its renewal date or exchange rate is missing.
/// A price marked as an estimate is valid.
enum AttentionIssue: Equatable {
    case noDate
    case missingRate(currency: String)

    var reason: String {
        switch self {
        case .noDate: "No renewal date"
        case .missingRate(let currency): "No \(currency) exchange rate"
        }
    }

    var fix: String {
        switch self {
        case .noDate: "Set date"
        case .missingRate: "Settings"
        }
    }
}

extension SubscriptionSummary {
    /// What needs fixing, if anything.
    var issue: AttentionIssue? {
        guard status.isBilling else { return nil }
        switch attention {
        case .noDate: return .noDate
        case .missingRate: return .missingRate(currency: subscription.currency)
        default: return nil
        }
    }
}

extension Ledger {
    /// Every subscription with something to fix, by name.
    var issueRows: [SubscriptionSummary] {
        summaries
            .filter { $0.issue != nil }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// How many subscriptions need fixing.
    var fixableCount: Int { summaries.count { $0.issue != nil } }
}

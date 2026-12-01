import Foundation
import OboloCore

struct PayPalHistoryDetails {
    enum Status: Equatable {
        case authorizationOnly, recentPattern, checkRenewal, cancelled, paymentsAfterCancellation

        var title: String {
            switch self {
            case .authorizationOnly: "PayPal authorization"
            case .recentPattern: "Recent PayPal payment pattern"
            case .checkRenewal: "PayPal renewal uncertain"
            case .cancelled: "PayPal authorization cancelled"
            case .paymentsAfterCancellation: "PayPal payments after cancellation"
            }
        }
    }

    let status: Status
    let basis: String
    let recurrence: BillingCycle?
    let amount: Decimal?
    let currency: String?
    let paymentCount: Int
    let expectedNext: Date?
    let hasStrongPattern: Bool

    var canPrefillTerms: Bool { status == .recentPattern && hasStrongPattern }
}

enum PayPalHistory {
    private struct Observation {
        let finding: MailFinding
        let receipt: PayPalReceipt
    }

    private struct Scope: Hashable {
        let account: String?
        let merchantAccount: String?
        let agreement: String?

        init(_ item: Observation) {
            account = Self.identity(item.finding.accountIdentifier)
            merchantAccount = Self.identity(item.receipt.merchantIdentifier)
            agreement = Self.identity(item.receipt.agreementID)
        }

        func isMoreSpecific(than other: Scope) -> Bool {
            self != other && (other.account == nil || other.account == account) &&
                (other.merchantAccount == nil || other.merchantAccount == merchantAccount) &&
                (other.agreement == nil || other.agreement == agreement)
        }

        var key: [String] { [account ?? "", merchantAccount ?? "", agreement ?? ""] }

        private static func identity(_ value: String?) -> String? {
            guard let value else { return nil }
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return normalized.isEmpty ? nil : normalized
        }
    }

    private struct Charge: Hashable {
        let amount: Decimal
        let currency: String

        init?(_ receipt: PayPalReceipt) {
            guard let amount = receipt.amount, amount > 0, let currency = receipt.currency,
                  currency.range(of: #"\A[A-Z]{3}\z"#, options: .regularExpression) != nil else { return nil }
            self.amount = amount
            self.currency = currency
        }

        var key: String { currency + ":" + NSDecimalNumber(decimal: amount).stringValue }
    }

    private struct Pattern {
        let cycle: BillingCycle
        let observations: [Observation]
        let missed: Bool
        let expectedNext: Date

        var strong: Bool { cycle == .yearly || observations.count >= 4 }
    }

    static func suggestions(from findings: [MailFinding], asOf: Date) -> [MailProductHistory] {
        let observations = findings.compactMap { finding in
            finding.payPalReceipt.map { Observation(finding: finding, receipt: $0) }
        }.filter { !$0.receipt.merchant.isEmpty && $0.receipt.date <= asOf }
        let merchants = Dictionary(grouping: observations, by: { normalizedMerchant($0.receipt.merchant) })
        let histories = merchants.flatMap { merchant, observations -> [MailProductHistory] in
            let groups = Dictionary(grouping: observations, by: Scope.init)
            let scopes = groups.keys.filter { scope in !groups.keys.contains { $0.isMoreSpecific(than: scope) } }
            var scoped = [Scope: [Observation]]()
            for (scope, items) in groups {
                let matching = scopes.filter { $0.isMoreSpecific(than: scope) }
                let destination = matching.count == 1 ? matching.first ?? scope : scope
                let attributable = matching.count > 1 ? items.filter { $0.receipt.kind != .payment } : items
                scoped[destination, default: []].append(contentsOf: attributable)
            }
            return scoped.flatMap { scope, items in
                Self.histories(for: distinct(items), merchant: merchant, scope: scope, asOf: asOf)
            }
        }
        return histories.sorted { lhs, rhs in
            let left = lhs.findings.first?.payPalReceipt?.date ?? .distantPast
            let right = rhs.findings.first?.payPalReceipt?.date ?? .distantPast
            return left == right ? lhs.id < rhs.id : left > right
        }
    }

    private static func histories(for items: [Observation], merchant: String, scope: Scope, asOf: Date) -> [MailProductHistory] {
        let payments = items.filter { $0.receipt.kind == .payment }
        let events = items.filter { $0.receipt.kind != .payment }
        let chargeGroups = Dictionary(grouping: payments, by: { Charge($0.receipt) })
        let patterns = chargeGroups.compactMap { charge, items -> (Charge, Pattern)? in
            guard let charge, let pattern = findPattern(in: items) else { return nil }
            return (charge, pattern)
        }
        var usedEvents = Set<String>()
        var histories = patterns.map { charge, pattern in
            let related = events.filter { item in
                if let terms = Charge(item.receipt) { return terms == charge }
                return patterns.count == 1
            }
            usedEvents.formUnion(related.map(\.finding.id))
            let first = pattern.observations.first?.receipt.date ?? .distantFuture
            let matching = (chargeGroups[charge] ?? []).filter { $0.receipt.date >= first }
            return makeHistory(merchant: merchant, scope: scope, charge: charge, pattern: pattern,
                               payments: matching, events: related, asOf: asOf)
        }
        let remainingEvents = events.filter { !usedEvents.contains($0.finding.id) }
        if !remainingEvents.isEmpty {
            // Without a qualifying pattern, only an explicitly linked payment can
            // change what the authorization history says.
            let linked = payments.filter { payment in
                remainingEvents.contains { event in
                    guard let agreement = event.receipt.agreementID else { return false }
                    return payment.receipt.agreementID?.caseInsensitiveCompare(agreement) == .orderedSame
                }
            }
            histories.append(makeHistory(merchant: merchant, scope: scope, charge: nil, pattern: nil,
                                         payments: linked, events: remainingEvents, asOf: asOf))
        }
        return histories
    }

    private static func makeHistory(
        merchant: String, scope: Scope, charge: Charge?, pattern: Pattern?,
        payments: [Observation], events: [Observation], asOf: Date
    ) -> MailProductHistory {
        let observations = (events + payments).sorted(by: newestFirst)
        let latestEvent = events.first
        let latestPayment = payments.map(\.receipt.date).max()
        let breaksPattern = pattern.map { pattern in
            let included = Set(pattern.observations.map(\.finding.id))
            return payments.contains { !included.contains($0.finding.id) }
        } ?? false
        let status: PayPalHistoryDetails.Status
        if let latestEvent, latestEvent.receipt.kind == .cancelled {
            status = latestPayment.map { $0 > latestEvent.receipt.date } == true ? .paymentsAfterCancellation : .cancelled
        } else if let pattern {
            let grace = pattern.cycle == .yearly ? 21 : 8
            let cutoff = calendar.date(byAdding: .day, value: grace, to: pattern.expectedNext) ?? pattern.expectedNext
            status = breaksPattern || pattern.missed || asOf > cutoff ? .checkRenewal : .recentPattern
        } else {
            status = .authorizationOnly
        }
        let count = pattern?.observations.count ?? payments.count
        let basis: String
        switch status {
        case .authorizationOnly:
            basis = "PayPal shows an authorization. Check the amount and billing interval before adding."
        case .recentPattern:
            let interval = pattern?.cycle == .yearly ? "yearly" : "monthly"
            basis = "\(count) matching \(interval) payments. Check whether the merchant still renews."
        case .checkRenewal:
            if breaksPattern {
                basis = "\(count) payments fit an earlier pattern. Other payments at the same price fall outside it."
            } else if pattern?.missed == true {
                basis = "\(count) matching payments with an expected cycle missing. Check whether payments still recur."
            } else {
                basis = "\(count) matching payments. An expected payment is overdue in the scan."
            }
        case .cancelled:
            basis = "PayPal reported the authorization was cancelled."
        case .paymentsAfterCancellation:
            basis = "PayPal shows a later payment after a cancellation. Check the merchant agreement."
        }
        let details = PayPalHistoryDetails(status: status, basis: basis, recurrence: pattern?.cycle,
                                          amount: charge?.amount, currency: charge?.currency, paymentCount: count,
                                          expectedNext: status == .recentPattern ? pattern?.expectedNext : nil,
                                          hasStrongPattern: pattern?.strong == true)
        let name = observations.first?.receipt.merchant ?? merchant
        return MailProductHistory(id: (["paypal", merchant] + scope.key + [charge?.key ?? "authorization"])
            .joined(separator: "\u{1F}"), name: name, website: nil, accountLabel: scope.merchantAccount,
            findings: observations.map(\.finding), paypal: details)
    }

    private static func findPattern(in payments: [Observation]) -> Pattern? {
        let ordered = payments.sorted { newestFirst($1, $0) }
        guard ordered.count >= 2 else { return nil }
        let patterns = ordered.indices.flatMap { anchor in
            [pattern(in: ordered, from: anchor, cycle: .monthly),
             pattern(in: ordered, from: anchor, cycle: .yearly)].compactMap { $0 }
        }
        return patterns.max { lhs, rhs in
            let left = lhs.observations.last?.receipt.date ?? .distantPast
            let right = rhs.observations.last?.receipt.date ?? .distantPast
            if left != right { return left < right }
            if lhs.missed != rhs.missed { return lhs.missed }
            return lhs.observations.count < rhs.observations.count
        }
    }

    private static func pattern(in payments: [Observation], from anchor: Int, cycle: BillingCycle) -> Pattern? {
        let first = calendar.startOfDay(for: payments[anchor].receipt.date)
        let spacing = cycle == .yearly ? 12 : 1
        let tolerance: TimeInterval = (cycle == .yearly ? 14 : 5) * 86_400
        var hits = [payments[anchor]]
        var missed = false
        var pendingGap = false
        var previousIndex = anchor
        var lastSlot = 0
        for slot in 1...payments.count {
            guard let expected = calendar.date(byAdding: .month, value: slot * spacing, to: first) else { break }
            let index = previousIndex + 1
            guard payments.indices.contains(index) else { break }
            let offset = calendar.startOfDay(for: payments[index].receipt.date).timeIntervalSince(expected)
            // A proposed run ends at the first off-schedule charge. A late next
            // charge may still fit one skipped monthly slot, but no charge is skipped.
            if offset < -tolerance { break }
            if offset <= tolerance {
                missed = missed || pendingGap
                pendingGap = false
                hits.append(payments[index])
                previousIndex = index
                lastSlot = slot
            } else {
                if cycle == .yearly || pendingGap || missed { break }
                pendingGap = true
            }
        }
        guard hits.count >= (cycle == .yearly ? 2 : 3),
              let next = calendar.date(byAdding: .month, value: (lastSlot + 1) * spacing, to: first)
        else { return nil }
        return Pattern(cycle: cycle, observations: hits, missed: missed, expectedNext: next)
    }

    private static func distinct(_ items: [Observation]) -> [Observation] {
        var seen = Set<String>()
        let originalsFirst = items.sorted {
            $0.receipt.date == $1.receipt.date ? newestFirst($0, $1) : $0.receipt.date < $1.receipt.date
        }
        return originalsFirst.filter { item in
            if let transaction = item.receipt.transactionID, !transaction.isEmpty {
                return seen.insert("transaction:" + transaction.lowercased()).inserted
            }
            return item.finding.messageID.isEmpty || seen.insert("message:" + item.finding.messageID).inserted
        }.sorted(by: newestFirst)
    }

    private static func newestFirst(_ lhs: Observation, _ rhs: Observation) -> Bool {
        if lhs.receipt.date != rhs.receipt.date { return lhs.receipt.date > rhs.receipt.date }
        let leftCancellation = lhs.receipt.kind == .cancelled
        let rightCancellation = rhs.receipt.kind == .cancelled
        if leftCancellation != rightCancellation { return leftCancellation }
        return lhs.finding.id < rhs.finding.id
    }

    private static func normalizedMerchant(_ merchant: String) -> String {
        merchant.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = .gmt
        return value
    }
}

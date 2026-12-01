import Foundation
import OboloCore

struct MailFinding: Identifiable {
    let messageID: String
    let suggestion: MailSuggestion
    let facts: MailReceiptFacts?
    var sender = ""
    var accountIdentifier: String? = nil
    var workspaceIdentifier: String? = nil
    var subscriptionIdentifier: String? = nil

    var id: String {
        [messageID, MailProductHistory.normalized(plan), suggestion.event.rawValue].joined(separator: "\u{1F}")
    }

    var plan: String { facts?.name ?? suggestion.name }
    var isPayment: Bool { facts?.isSubscriptionReceipt == true }
}

struct MailProductHistory: Identifiable {
    let id: String
    let name: String
    let website: URL?
    let accountLabel: String?
    let findings: [MailFinding]

    var latestEvent: MailFinding? { findings.first }

    var latestPayment: MailFinding? {
        findings.filter(\.isPayment).max(by: Self.paymentPrecedes)
    }

    var latestRegularPayment: MailFinding? {
        findings.filter { $0.isPayment && $0.facts?.isAdjusted == false }.max(by: Self.paymentPrecedes)
    }

    var currentPlan: String? {
        // A product-only notice does not displace a named plan from a receipt.
        let named = [latestEvent?.plan, latestPayment?.plan].compactMap { $0 }
        return named.first { Self.normalized($0) != Self.normalized(name) } ?? named.first
    }

    var prefill: SubscriptionFormPrefill {
        var prefill = SubscriptionFormPrefill(name: currentPlan ?? name, website: website?.host)
        let planKey = currentPlan.map(Self.planIdentity)
        let matchingPayments = findings.filter {
            $0.isPayment && (planKey == nil || Self.planIdentity($0.plan) == planKey)
        }
        let latest = matchingPayments.max(by: Self.paymentPrecedes)
        let regular = matchingPayments.filter { $0.facts?.isAdjusted == false }.max(by: Self.paymentPrecedes)
        prefill.cycle = latest?.facts?.cycle ?? regular?.facts?.cycle
        let modelOnly = latestEvent.flatMap { finding -> SubscriptionFormPrefill? in
            guard !finding.isPayment, Self.planIdentity(finding.plan) == planKey,
                  finding.suggestion.event == .ongoing || finding.suggestion.event == .trial else { return nil }
            return finding.suggestion.prefill
        }
        prefill.cycle = prefill.cycle ?? modelOnly?.cycle
        // Explicit future recurring terms can accompany a proration. The amount
        // actually paid on that adjustment must never seed the recurring price.
        let priceSource = latest?.facts?.recurringPrice != nil ? latest?.facts : regular?.facts
        if let priceSource, let price = priceSource.recurringPrice {
            prefill.price = price
            prefill.currency = priceSource.currency
        } else if latest == nil, latestEvent?.facts?.currency != "$" {
            prefill.price = modelOnly?.price
            prefill.currency = modelOnly?.currency
        }
        return prefill
    }

    static func group(_ findings: [MailFinding]) -> [MailProductHistory] {
        let products = Dictionary(grouping: findings) { finding in
            Product(name: finding.plan, sender: finding.sender)
        }
        return products.flatMap { product, observations -> [MailProductHistory] in
            let identities = Dictionary(grouping: observations, by: Identity.init)
            let scopes = Set(identities.keys).filter { identity in
                !identity.isUnknown && !identities.keys.contains { $0.isMoreSpecific(than: identity) }
            }
            var scoped = [Identity: [MailFinding]]()
            for (identity, items) in identities {
                let compatible = scopes.filter { $0.isMoreSpecific(than: identity) }
                let destination = compatible.count == 1 ? compatible.first ?? identity : identity
                scoped[destination, default: []].append(contentsOf: items)
            }
            return scoped.flatMap { identity, items -> [MailProductHistory] in
                let distinct = deduplicate(items)
                let histories = identity.subscription == nil ?
                    splitConcurrentPlans(distinct) : ["": distinct]
                return histories.compactMap { planKey, history -> MailProductHistory? in
                    guard let latest = history.first else { return nil }
                    return MailProductHistory(
                        id: [product.key, product.origin, identity.account ?? "", identity.workspace ?? "",
                             identity.subscription ?? "", planKey]
                            .joined(separator: "\u{1F}"),
                        name: product.displayName(in: history) ?? latest.plan,
                        website: product.website,
                        accountLabel: identity.label,
                        findings: history
                    )
                }
            }
        }.sorted { lhs, rhs in
            let left = lhs.latestEvent?.suggestion.date ?? .distantPast
            let right = rhs.latestEvent?.suggestion.date ?? .distantPast
            return left == right ? lhs.id < rhs.id : left > right
        }
    }

    static func canonicalProductName(_ name: String) -> String {
        Product(name: name, sender: "").canonicalName ?? name
    }

    fileprivate static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func planIdentity(_ name: String) -> String {
        normalized(name).replacingOccurrences(
            of: #"\s*(?:\((?:monthly|annual|yearly)\)|[-–]\s*(?:monthly|annual|yearly)|(?: plan| subscription))$"#,
            with: "", options: .regularExpression
        )
    }

    private static func splitConcurrentPlans(_ findings: [MailFinding]) -> [String: [MailFinding]] {
        let payments = findings.filter(\.isPayment)
        var linkedPlans = [Set<String>]()
        for payment in payments {
            guard let previousPlan = payment.facts?.previousPlan else { continue }
            var linked = Set([planIdentity(payment.plan), planIdentity(previousPlan)])
            for existing in linkedPlans where !existing.isDisjoint(with: linked) {
                linked.formUnion(existing)
            }
            linkedPlans.removeAll { !$0.isDisjoint(with: linked) }
            linkedPlans.append(linked)
        }
        func key(_ finding: MailFinding) -> String {
            let plan = planIdentity(finding.plan)
            return linkedPlans.first { $0.contains(plan) }?.min() ?? plan
        }
        let hasOverlap = payments.enumerated().contains { index, payment in
            payments.dropFirst(index + 1).contains { other in
                key(payment) != key(other) && billingPeriodsOverlap(payment, other)
            }
        }
        return hasOverlap ? Dictionary(grouping: findings, by: key) : ["": findings]
    }

    private static func billingPeriodsOverlap(_ lhs: MailFinding, _ rhs: MailFinding) -> Bool {
        if let leftStart = lhs.facts?.periodStart, let leftEnd = lhs.facts?.periodEnd,
           let rightStart = rhs.facts?.periodStart, let rightEnd = rhs.facts?.periodEnd {
            return leftStart < rightEnd && rightStart < leftEnd
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.isDate(lhs.suggestion.date, inSameDayAs: rhs.suggestion.date)
    }

    private static func deduplicate(_ observations: [MailFinding]) -> [MailFinding] {
        var messageIDs = Set<String>()
        var invoiceReferences = Set<String>()
        let ranked = observations.sorted { lhs, rhs in
            let left = evidenceRank(lhs)
            let right = evidenceRank(rhs)
            if left != right { return left > right }
            if lhs.suggestion.date != rhs.suggestion.date { return lhs.suggestion.date < rhs.suggestion.date }
            if lhs.id != rhs.id { return lhs.id < rhs.id }
            return lhs.suggestion.excerpt < rhs.suggestion.excerpt
        }
        return ranked.filter { finding in
            let messageKey = [finding.messageID, planIdentity(finding.plan), finding.suggestion.event.rawValue]
                .joined(separator: "\u{1F}")
            if !finding.messageID.isEmpty, !messageIDs.insert(messageKey).inserted { return false }
            guard finding.isPayment, let reference = finding.facts?.invoiceReference else { return true }
            return invoiceReferences.insert(normalized(reference)).inserted
        }.sorted { lhs, rhs in
            if lhs.suggestion.date != rhs.suggestion.date { return lhs.suggestion.date > rhs.suggestion.date }
            if lhs.isPayment != rhs.isPayment { return !lhs.isPayment }
            return lhs.id < rhs.id
        }
    }

    private static func evidenceRank(_ finding: MailFinding) -> Int {
        guard finding.isPayment, let facts = finding.facts else { return 0 }
        return 1 + [facts.invoiceReference != nil, facts.periodStart != nil, facts.cycle != nil,
                    facts.recurringPrice != nil, facts.previousPlan != nil, facts.isAdjusted].filter { $0 }.count
    }

    private static func paymentPrecedes(_ lhs: MailFinding, _ rhs: MailFinding) -> Bool {
        let left = lhs.facts?.periodStart ?? lhs.suggestion.date
        let right = rhs.facts?.periodStart ?? rhs.suggestion.date
        if left != right { return left < right }
        if lhs.suggestion.date != rhs.suggestion.date { return lhs.suggestion.date < rhs.suggestion.date }
        return lhs.id > rhs.id
    }

    private struct Identity: Hashable {
        let account: String?
        let workspace: String?
        let subscription: String?

        init(_ finding: MailFinding) {
            account = Self.identifier(finding.accountIdentifier)
            workspace = Self.identifier(finding.workspaceIdentifier ?? finding.facts?.workspaceIdentifier)
            subscription = Self.identifier(finding.subscriptionIdentifier)
        }

        var isUnknown: Bool { account == nil && workspace == nil && subscription == nil }
        var label: String? {
            let identifiers = [account, workspace, subscription].compactMap { $0 }
            return identifiers.isEmpty ? nil : identifiers.joined(separator: " · ")
        }

        func isMoreSpecific(than other: Self) -> Bool {
            self != other && (other.account == nil || account == other.account) &&
                (other.workspace == nil || workspace == other.workspace) &&
                (other.subscription == nil || subscription == other.subscription)
        }

        private static func identifier(_ value: String?) -> String? {
            guard let value else { return nil }
            let key = MailProductHistory.normalized(value)
            return key.isEmpty ? nil : key
        }
    }

    private struct Product: Hashable {
        let key: String
        let origin: String

        init(name: String, sender: String) {
            let normalized = MailProductHistory.normalized(name)
            if normalized.range(of: #"^claude(?:$|\s+(?:pro|max|team|enterprise)\b)"#, options: .regularExpression) != nil {
                key = "claude"
                origin = ""
            } else if normalized.range(of: #"^chatgpt(?:$|\s+(?:plus|pro|business|team|enterprise|edu|go)\b)"#, options: .regularExpression) != nil {
                key = "chatgpt"
                origin = ""
            } else {
                origin = Self.senderHost(sender) ?? ""
                // Generic tier folding requires a common sender and the same full
                // product stem, which keeps separate products from that sender apart.
                key = origin.isEmpty ? normalized :
                    MailProductHistory.normalized(Self.productStem(name))
            }
        }

        var canonicalName: String? {
            guard origin.isEmpty else { return nil }
            switch key {
            case "claude": return "Claude"
            case "chatgpt": return "ChatGPT"
            default: return nil
            }
        }

        var website: URL? {
            switch canonicalName {
            case "Claude": return URL(string: "https://claude.ai")
            case "ChatGPT": return URL(string: "https://chatgpt.com")
            default: return nil
            }
        }

        func displayName(in findings: [MailFinding]) -> String? {
            if let canonicalName { return canonicalName }
            guard !origin.isEmpty,
                  Set(findings.map { MailProductHistory.planIdentity($0.plan) }).count > 1,
                  let latest = findings.first else { return nil }
            return Self.productStem(latest.plan)
        }

        private static func productStem(_ name: String) -> String {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = #"\s+(?:plus|pro|premium|basic|standard|business|enterprise|team)(?:\s+(?:plan|subscription))?$"#
            guard let range = trimmed.range(of: suffix, options: [.regularExpression, .caseInsensitive]) else { return trimmed }
            return String(trimmed[..<range.lowerBound])
        }

        private static func senderHost(_ value: String) -> String? {
            let address = value.split(separator: "<").last?.split(separator: ">").first ?? ""
            guard let range = address.range(
                of: #"@[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?\.[A-Za-z]{2,}$"#,
                options: .regularExpression
            ) else { return nil }
            return address[range].dropFirst().lowercased()
        }
    }
}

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
    var sourceURL: URL? = nil
    var payPalReceipt: PayPalReceipt? = nil
    var playReceipt: PlayReceipt? = nil

    var id: String {
        [messageID, MailProductHistory.normalized(plan), suggestion.event.rawValue].joined(separator: "\u{1F}")
    }

    var plan: String { playReceipt?.plan ?? facts?.name ?? suggestion.name }
    var isPayment: Bool { facts?.isSubscriptionReceipt == true }
}

struct MailProductHistory: Identifiable {
    let id: String
    let name: String
    let website: URL?
    let accountLabel: String?
    let findings: [MailFinding]
    var paypal: PayPalHistoryDetails? = nil
    var currentTermsSince: Date? = nil
    var isHistoricalMembership: Bool {
        guard let currentTermsSince, let latestEvent else { return false }
        return latestEvent.suggestion.date < currentTermsSince
    }
    var play: PlayHistoryDetails? = nil

    var latestEvent: MailFinding? { findings.first }

    var latestPayment: MailFinding? {
        findings.filter(\.isPayment).max(by: Self.paymentPrecedes)
    }

    var latestRegularPayment: MailFinding? {
        findings.filter { $0.isPayment && $0.facts?.isAdjusted == false }.max(by: Self.paymentPrecedes)
    }

    var currentPlan: String? {
        if play != nil { return name }
        // A product-only notice does not displace a named plan from a receipt.
        let named = [latestEvent?.plan, latestPayment?.plan].compactMap { $0 }
        return named.first { Self.normalized($0) != Self.normalized(name) } ?? named.first
    }

    var prefill: SubscriptionFormPrefill {
        if let play { return play.prefill(name: name) }
        if let paypal {
            var prefill = SubscriptionFormPrefill(name: name,
                                           price: paypal.canPrefillTerms ? paypal.amount : nil,
                                           currency: paypal.canPrefillTerms ? paypal.currency : nil,
                                           cycle: paypal.canPrefillTerms ? paypal.recurrence : nil,
                                           reviewLastPayment: paypal.canPrefillTerms)
            prefill.requiresCycleSelection = prefill.cycle == nil
            return prefill
        }
        var prefill = SubscriptionFormPrefill(name: currentPlan ?? name, website: website?.host)
        // A later upgrade can also generate a purchase confirmation. Use the date
        // only if the earliest payment we found includes a purchase confirmation.
        if latestEvent?.suggestion.event == .ongoing {
            let payments = findings.filter { $0.suggestion.event == .ongoing && ($0.isPayment || $0.suggestion.paidQuote != nil) }
            if let firstDay = payments.map({ BillingDay($0.suggestion.date, calendar: .current) }).min(),
               payments.contains(where: {
                   $0.suggestion.paidQuote != nil && BillingDay($0.suggestion.date, calendar: .current) == firstDay
               }) {
                prefill.anchorDate = firstDay
                prefill.usesPurchaseEmailDate = true
            }
        }
        let planKey = currentPlan.map(Self.planIdentity)
        let evidence = findings.compactMap(BillingEvidence.init).sorted { $0.date < $1.date }
        let matching = evidence.filter { $0.plan == planKey }
        let newestCadence = matching.last { $0.cycle != nil }
        prefill.cycle = newestCadence?.cycle
        let priorCadence = matching.last { $0.cycle != nil && $0.cycle != prefill.cycle }?.date
        let prices = matching.filter { item in
            (currentTermsSince.map { item.messageDate >= $0 } ?? true) &&
                (item.cycle == nil || item.cycle == prefill.cycle) &&
                (priorCadence.map { $0 < item.date } ?? true)
        }.compactMap(\.price)
        if let latestDay = prices.map(\.effectiveFrom).max(),
           let current = Self.unambiguousPrice(prices.filter { $0.effectiveFrom == latestDay }) {
            prefill.price = current.price
            prefill.currency = current.currency
            if let cycle = prefill.cycle {
                prefill.priceTimeline = priceTimeline(cycle: cycle, current: current, evidence: evidence)
            }
        }
        if prefill.price == nil, prices.isEmpty, latestEvent?.suggestion.event == .ongoing {
            let recentPayments = findings.filter { finding in
                guard currentTermsSince.map({ finding.suggestion.date >= $0 }) ?? true,
                      finding.facts == nil, finding.suggestion.event == .ongoing,
                      Self.planIdentity(finding.plan) == planKey, let paid = finding.suggestion.paidQuote,
                      paid.cycle == nil || prefill.cycle == nil || paid.cycle == prefill.cycle else { return false }
                return priorCadence.map { $0 < finding.suggestion.date } ?? true
            }
            if let newest = recentPayments.first {
                let day = Self.billingDay(newest.suggestion.date)
                let amounts = recentPayments.filter { Self.billingDay($0.suggestion.date) == day }.compactMap { finding in
                    finding.suggestion.paidQuote.map { PriceChange(effectiveFrom: day, price: $0.price, currency: $0.currency) }
                }
                if let paid = Self.unambiguousPrice(amounts) {
                    prefill.price = paid.price
                    prefill.currency = paid.currency
                    prefill.reviewLastPayment = true
                }
            }
        }
        if isHistoricalMembership {
            var historical = SubscriptionFormPrefill(name: prefill.name, cycle: prefill.cycle, website: prefill.website)
            historical.requiresCycleSelection = historical.cycle == nil
            return historical
        }
        return prefill
    }

    private struct BillingEvidence {
        let messageDate: Date
        let plan: String
        let date: Date
        let cycle: BillingCycle?
        let price: PriceChange?
        let isAdjusted: Bool

        init?(_ finding: MailFinding) {
            messageDate = finding.suggestion.date
            plan = MailProductHistory.planIdentity(finding.plan)
            date = finding.facts?.periodStart ?? finding.suggestion.date
            isAdjusted = finding.facts?.isAdjusted ?? false
            if let facts = finding.facts {
                guard finding.isPayment else { return nil }
                let terms = finding.suggestion.priceQuote
                cycle = terms?.cycle ?? facts.cycle
                if let regular = RegularRate(finding) {
                    price = regular.price
                } else if let terms {
                    price = PriceChange(effectiveFrom: MailProductHistory.billingDay(finding.suggestion.date),
                                        price: terms.price, currency: terms.currency)
                } else {
                    price = nil
                }
            } else {
                guard finding.suggestion.event == .ongoing || finding.suggestion.event == .trial else { return nil }
                let prefill = finding.suggestion.prefill
                cycle = prefill.cycle
                price = if !prefill.reviewLastPayment, let amount = prefill.price, amount > 0, let currency = prefill.currency {
                    PriceChange(effectiveFrom: MailProductHistory.billingDay(date), price: amount, currency: currency)
                } else {
                    nil
                }
            }
        }
    }

    private struct RegularRate {
        let plan: String
        let facts: MailReceiptFacts
        let price: PriceChange
        let merchant: String?

        init?(_ finding: MailFinding) {
            self.init(finding, gross: finding.facts?.recurringPrice)
        }

        init?(_ finding: MailFinding, gross: Decimal?) {
            guard finding.isPayment, let facts = finding.facts, !facts.isAdjusted,
                  let amount = gross, amount > 0, facts.currency != "$" else { return nil }
            plan = MailProductHistory.planIdentity(finding.plan)
            self.facts = facts
            merchant = Product.senderHost(finding.sender)
            price = PriceChange(effectiveFrom: MailProductHistory.billingDay(facts.periodStart ?? finding.suggestion.date),
                                price: amount, currency: facts.currency)
        }
    }

    private func priceTimeline(cycle: BillingCycle, current: PriceChange, evidence: [BillingEvidence]) -> [PriceChange] {
        let confirmed = findings.compactMap(RegularRate.init)
        let corroborated = findings.compactMap { finding -> RegularRate? in
            guard let facts = finding.facts, facts.recurringPrice == nil, !facts.isAdjusted,
                  let start = facts.periodStart, let end = facts.periodEnd, start < end,
                  facts.cycle == cycle, let item = facts.observedPeriodicLineAmount, item > 0,
                  let merchant = Product.senderHost(finding.sender), facts.amountPaid >= item,
                  Self.billingDay(start) < current.effectiveFrom else { return nil }
            // Only independent full-period receipts can establish the ratio.
            guard confirmed.contains(where: {
                guard $0.merchant == merchant, $0.facts.cycle == cycle, $0.facts.currency == facts.currency,
                      let confirmedStart = $0.facts.periodStart, let confirmedEnd = $0.facts.periodEnd,
                      confirmedStart < confirmedEnd, let unit = $0.facts.planLineAmount, unit > 0,
                      $0.price.price == $0.facts.amountPaid, $0.price.price >= unit else { return false }
                return facts.amountPaid * unit == $0.price.price * item
            }) else { return nil }
            return RegularRate(finding, gross: facts.amountPaid)
        }
        let supported = confirmed + corroborated
        let regular = supported.filter {
            $0.facts.cycle == cycle && $0.facts.periodStart != nil
        }
        var candidates = regular.map { (price: $0.price, plan: $0.plan) }
        for finding in findings {
            guard finding.isPayment, let facts = finding.facts, facts.isAdjusted,
                  facts.cycle == cycle, let previousPlan = facts.previousPlan,
                  let start = facts.periodStart, let end = facts.periodEnd, start < end,
                  let unitAmount = facts.planLineAmount, facts.currency != "$" else { continue }
            let plan = Self.planIdentity(finding.plan)
            let previous = Self.planIdentity(previousPlan)
            let startDay = Self.billingDay(start)
            let prior = supported.filter { $0.price.effectiveFrom < startDay }
            guard previous != plan, let priorDay = prior.map(\.price.effectiveFrom).max(),
                  prior.filter({ $0.price.effectiveFrom == priorDay }).allSatisfy({
                      $0.plan == previous && $0.facts.cycle == cycle
                  }) else { continue }
            let adjacent = confirmed.filter { $0.plan == plan && $0.facts.periodStart == end && $0.facts.cycle == cycle }
            guard !adjacent.isEmpty, adjacent.allSatisfy({
                $0.facts.planLineAmount == unitAmount && $0.facts.currency == facts.currency
            }), var confirmed = Self.unambiguousPrice(adjacent.map(\.price)) else { continue }
            confirmed.effectiveFrom = startDay
            candidates.append((confirmed, plan))
        }
        let byDay = Dictionary(grouping: candidates, by: { $0.price.effectiveFrom })
        let days = byDay.keys.sorted()
        let family = Self.planIdentity(name)
        let evidenceConflicts = evidence.compactMap { item -> BillingDay? in
            let day = Self.billingDay(item.date)
            guard !item.isAdjusted, let latest = days.last(where: { $0 <= day }),
                  let period = byDay[latest] else { return nil }
            let periodPlans = Set(period.map { $0.plan })
            let conflict = (item.cycle != nil && item.cycle != cycle) ||
                (item.plan != family && !periodPlans.contains(item.plan))
            return conflict ? day : nil
        }
        let ambiguousDays = days.filter { Self.unambiguousPrice(byDay[$0]?.map { $0.price } ?? []) == nil }
        let cutoff = (evidenceConflicts + ambiguousDays).max()
        var timeline = [PriceChange]()
        for day in days where cutoff.map({ day > $0 }) ?? true {
            guard let price = Self.unambiguousPrice(byDay[day]?.map { $0.price } ?? []),
                  timeline.last.map({ Self.sameRate($0, price) }) != true else { continue }
            timeline.append(price)
        }
        guard timeline.count > 1, let last = timeline.last, last.effectiveFrom <= current.effectiveFrom,
              Self.sameRate(last, current) else { return [] }
        return timeline
    }

    private static func unambiguousPrice(_ prices: [PriceChange]) -> PriceChange? {
        let distinct = Set(prices)
        return distinct.count == 1 ? distinct.first : nil
    }

    private static func sameRate(_ lhs: PriceChange, _ rhs: PriceChange) -> Bool {
        lhs.price == rhs.price && lhs.currency == rhs.currency
    }

    private static func billingDay(_ date: Date) -> BillingDay {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return BillingDay(date, calendar: calendar)
    }

    static func group(_ findings: [MailFinding]) -> [MailProductHistory] {
        let products = Dictionary(grouping: findings.filter { $0.payPalReceipt == nil && $0.playReceipt == nil }) { finding in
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

        static func senderHost(_ value: String) -> String? {
            let address = value.split(separator: "<").last?.split(separator: ">").first ?? ""
            guard let range = address.range(
                of: #"@[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?\.[A-Za-z]{2,}$"#,
                options: .regularExpression
            ) else { return nil }
            return address[range].dropFirst().lowercased()
        }
    }
}

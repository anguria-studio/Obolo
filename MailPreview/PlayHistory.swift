import Foundation
import OboloCore

struct PlayHistoryDetails {
    enum Status: Equatable {
        case active, cancelledWithAccess, billingProblem, suspended

        var title: String {
            switch self {
            case .active: "Current Google Play subscription"
            case .cancelledWithAccess: "Cancelled · access remains"
            case .billingProblem: "Google Play payment needs attention"
            case .suspended: "Suspended by Google Play"
            }
        }
    }

    let status: Status
    let basis: String
    let renewalDate: Date?
    let accessEndDate: Date?
    let lastPaidDate: Date?
    let amount: Decimal?
    let currency: String?
    let paidCycle: BillingCycle?
    let nextAmount: Decimal?
    let nextCurrency: String?
    let nextCycle: BillingCycle?
    let cycle: BillingCycle?
    let paymentMethod: String?
    let billingStoppedOn: BillingDay?

    var canAdd: Bool { status == .active || status == .cancelledWithAccess }

    func prefill(name: String) -> SubscriptionFormPrefill {
        var prefill = SubscriptionFormPrefill(name: name)
        prefill.requiresCycleSelection = true
        guard canAdd else { return prefill }
        let useUpcomingTerms = status == .active && nextAmount != nil && nextCurrency != nil && nextCycle != nil
        let usePaidTerms = paidCycle == nil || cycle == nil || paidCycle == cycle
        prefill.price = useUpcomingTerms ? nextAmount : (usePaidTerms ? amount : nil)
        prefill.currency = useUpcomingTerms ? nextCurrency : (usePaidTerms ? currency : nil)
        prefill.cycle = cycle
        prefill.requiresCycleSelection = cycle == nil
        prefill.reviewLastPayment = prefill.price != nil && status == .active && !useUpcomingTerms
        prefill.paymentMethod = paymentMethod
        if status == .cancelledWithAccess {
            prefill.status = .cancelled
            prefill.endsOn = accessEndDate.map(PlayHistory.billingDay)
            prefill.billingStoppedOn = billingStoppedOn
        } else {
            prefill.status = .active
            prefill.nextRenewalDate = renewalDate.map(PlayHistory.billingDay)
        }
        return prefill
    }
}

enum PlayHistory {
    private struct Observation {
        let finding: MailFinding
        let receipt: PlayReceipt
    }

    private struct Scope: Hashable {
        let account: String?
        let order: String?
        let sku: String?

        init(_ item: Observation) {
            account = (PlayHistory.nonEmpty(item.receipt.accountIdentifier) ??
                PlayHistory.nonEmpty(item.finding.accountIdentifier))?.lowercased()
            order = PlayHistory.normalizedOrder(item.receipt.orderBase, baseOnly: true) ??
                PlayHistory.normalizedOrder(item.receipt.orderID, baseOnly: true)
            sku = PlayHistory.nonEmpty(item.receipt.sku)
        }

        private init(account: String?, order: String?, sku: String?) {
            self.account = account
            self.order = order
            self.sku = sku
        }

        func isMoreSpecific(than other: Scope) -> Bool {
            self != other && (other.account == nil || account == other.account) &&
                (other.order == nil || order == other.order) && (other.sku == nil || sku == other.sku)
        }

        func merging(_ other: Scope) -> Scope? {
            guard account == nil || other.account == nil || account == other.account,
                  order == nil || other.order == nil || order == other.order,
                  sku == nil || other.sku == nil || sku == other.sku else { return nil }
            return Scope(account: account ?? other.account, order: order ?? other.order, sku: sku ?? other.sku)
        }

        var key: [String] { [account ?? "", order ?? "", sku ?? ""] }
    }

    static func suggestions(from findings: [MailFinding], asOf: Date) -> [MailProductHistory] {
        let observations = findings.compactMap { finding -> Observation? in
            guard let receipt = finding.playReceipt, receipt.date <= asOf else { return nil }
            return Observation(finding: finding, receipt: receipt)
        }
        let plans = associatePlans(observations)
        return plans.flatMap { plan, items -> [MailProductHistory] in
            let groups = Dictionary(grouping: items, by: Scope.init)
            var scopes = groups.keys.filter { scope in !groups.keys.contains { $0.isMoreSpecific(than: scope) } }
            if scopes.count == 2, let combined = scopes[0].merging(scopes[1]) { scopes = [combined] }
            var scoped = [Scope: [Observation]]()
            for (scope, observations) in groups {
                let moreSpecific = scopes.filter { $0.isMoreSpecific(than: scope) }
                if moreSpecific.count > 1 { continue }
                if scope.order == nil {
                    let possibleOrders = Set(scopes.filter { scope.merging($0) != nil }.compactMap(\.order))
                    if possibleOrders.count > 1 { continue }
                }
                scoped[moreSpecific.first ?? scope, default: []].append(contentsOf: observations)
            }
            return scoped.compactMap { scope, observations in
                history(from: distinct(observations), plan: plan, scope: scope, asOf: asOf)
            }
        }.sorted { lhs, rhs in
            let left = lhs.findings.first?.playReceipt?.date ?? .distantPast
            let right = rhs.findings.first?.playReceipt?.date ?? .distantPast
            return left == right ? lhs.id < rhs.id : left > right
        }
    }

    private static func associatePlans(_ observations: [Observation]) -> [String: [Observation]] {
        let named = observations.filter { nonEmpty($0.receipt.plan) != nil }
        let namedWithOrder = named.filter { Scope($0).order != nil }
        let namedByOrder = Dictionary(grouping: namedWithOrder) { Scope($0).order }
        var plans = [String: [Observation]]()
        for item in namedWithOrder {
            let scope = Scope(item)
            let variants = planVariants(item.receipt.plan)
            let compatible = (namedByOrder[scope.order] ?? []).filter {
                scope.merging(Scope($0)) != nil && !variants.isDisjoint(with: planVariants($0.receipt.plan))
            }
            let key = compatible.map { normalizedPlan($0.receipt.plan) }.min() ?? normalizedPlan(item.receipt.plan)
            plans[key, default: []].append(item)
        }

        // Resolve incomplete notices only against named evidence. A previously
        // attached notice must not make a new order or account look established.
        let namedRoutes = plans
        for item in observations where Scope(item).order == nil || nonEmpty(item.receipt.plan) == nil {
            let scope = Scope(item)
            if let plan = nonEmpty(item.receipt.plan) {
                let key = normalizedPlan(plan)
                let matches = namedRoutes.keys.filter { route in
                    namedRoutes[route]?.contains {
                        normalizedPlan($0.receipt.plan) == key && scope.merging(Scope($0)) != nil
                    } == true
                }
                if matches.count <= 1 { plans[matches.first ?? key, default: []].append(item) }
            } else if let order = scope.order {
                let matches = namedRoutes.compactMap { route, entries -> (String, Set<Scope>)? in
                    let compatible = entries.map(Scope.init).filter {
                        $0.order == order && scope.merging($0) != nil
                    }
                    return compatible.isEmpty ? nil : (route, Set(compatible))
                }
                if matches.count == 1, let (route, compatible) = matches.first,
                   compatible.allSatisfy({ candidate in compatible.allSatisfy { candidate.merging($0) != nil } }) {
                    plans[route, default: []].append(item)
                }
            }
        }
        return plans
    }

    private static func history(from observations: [Observation], plan: String, scope: Scope, asOf: Date) -> MailProductHistory? {
        guard let latestNamed = observations.last(where: { nonEmpty($0.receipt.plan) != nil }) else { return nil }
        var barrier: Observation?
        var current = [Observation]()
        for item in observations {
            switch item.receipt.kind {
            case .cancelled, .suspended:
                if barrier?.receipt.kind != .expired { barrier = item }
            case .expired:
                barrier = item
            case .billingProblem:
                if barrier == nil || barrier?.receipt.kind == .billingProblem { barrier = item }
            case .payment, .reactivated:
                if let blocked = barrier {
                    guard restoresBilling(item.receipt, after: blocked.receipt) else { continue }
                    barrier = nil
                    current.removeAll()
                }
                current.append(item)
            case .renewalReminder, .introPriceEnding:
                if barrier == nil { current.append(item) }
            }
        }

        let today = billingDay(asOf)
        let payments = observations.filter { item in
            guard item.receipt.kind == .payment, let amount = item.receipt.amount else { return false }
            return amount > 0
        }
        let lastPaid = payments.last
        let status: PlayHistoryDetails.Status
        let basis: String
        let accessEnd: Date?
        let renewal: Observation?
        var stop: BillingDay?
        if let blocked = barrier?.receipt {
            accessEnd = blocked.accessEndDate
            renewal = nil
            let accessRemains = accessEnd.map { billingDay($0) >= today } == true
            switch blocked.kind {
            case .cancelled:
                guard accessRemains else { return nil }
                status = .cancelledWithAccess
                basis = "Google Play confirmed cancellation and gave a date through which access remains."
                if let lastPaid {
                    let paidDay = billingDay(lastPaid.receipt.date)
                    stop = paidDay < billingDay(blocked.date) ? billingDay(blocked.date) :
                        calendar.date(byAdding: .day, value: 1, to: paidDay.startOfDay(in: calendar)).map(billingDay)
                } else {
                    stop = billingDay(blocked.date)
                }
            case .billingProblem:
                guard accessRemains || isRecent(blocked.date, within: 30, asOf: today) else { return nil }
                status = .billingProblem
                basis = "Google Play reported a payment problem. Check whether billing has resumed."
            case .suspended:
                guard accessRemains else { return nil }
                status = .suspended
                basis = "Google Play reported a suspension. Check the subscription before adding it."
            default: return nil
            }
        } else {
            renewal = current.last { item in
                item.receipt.renewalDate.map { billingDay($0) >= today && billingDay($0) >= billingDay(item.receipt.date) } == true
            }
            let paidCurrent = current.last { $0.receipt.kind == .payment && ($0.receipt.amount ?? 0) > 0 }
            let currentPeriod = paidCurrent.flatMap { item in
                let cycle = item.receipt.cycle ?? current.last { $0.receipt.cycle != nil }?.receipt.cycle
                return cycle.flatMap { endOfPaidPeriod(start: item.receipt.date, cycle: $0) }
            }
            let recentRestore = current.last { $0.receipt.kind == .reactivated }.map {
                isRecent($0.receipt.date, within: 14, asOf: today)
            } == true
            guard renewal != nil || currentPeriod.map({ billingDay($0) >= today }) == true || recentRestore else { return nil }
            status = .active
            basis = renewal == nil
                ? "Google Play confirmed a recent payment or reactivation for this subscription."
                : "Google Play provided an upcoming renewal date for this subscription."
            accessEnd = nil
        }

        let terms = status == .active ? current : observations.filter { item in
            if item.receipt.kind == .payment { return true }
            return barrier.map { item.receipt.date <= $0.receipt.date } ?? true
        }
        let paidTerms = terms.last {
            $0.receipt.kind == .payment && ($0.receipt.amount ?? 0) > 0 && $0.receipt.currency != nil
        }?.receipt
        let futureTerms = renewal?.receipt.renewalDate.flatMap { date in
            current.last {
                let receipt = $0.receipt
                return (receipt.kind == .renewalReminder || receipt.kind == .introPriceEnding) &&
                    receipt.renewalDate.map(billingDay) == billingDay(date) &&
                    (receipt.amount ?? 0) > 0 && receipt.currency != nil
            }?.receipt
        }
        let details = PlayHistoryDetails(
            status: status, basis: basis, renewalDate: renewal?.receipt.renewalDate,
            accessEndDate: accessEnd, lastPaidDate: lastPaid?.receipt.date, amount: paidTerms?.amount,
            currency: paidTerms?.currency, paidCycle: paidTerms?.cycle,
            nextAmount: futureTerms?.amount, nextCurrency: futureTerms?.currency,
            nextCycle: futureTerms?.cycle,
            cycle: futureTerms?.cycle ?? terms.last { $0.receipt.cycle != nil }?.receipt.cycle,
            paymentMethod: terms.last { nonEmpty($0.receipt.paymentMethod) != nil }?.receipt.paymentMethod,
            billingStoppedOn: stop
        )
        return MailProductHistory(id: (["play", plan] + scope.key).joined(separator: "\u{1F}"),
                                  name: latestNamed.receipt.plan, website: nil, accountLabel: scope.account,
                                  findings: observations.reversed().map(\.finding), play: details)
    }

    private static func restoresBilling(_ later: PlayReceipt, after blocked: PlayReceipt) -> Bool {
        guard later.date > blocked.date else { return false }
        if later.kind == .reactivated { return true }
        guard later.kind == .payment, (later.amount ?? 0) > 0 else { return false }
        if let end = blocked.accessEndDate {
            let endDay = billingDay(end)
            return billingDay(later.date) > endDay ||
                (billingDay(later.date) == endDay && later.renewalDate.map { billingDay($0) > endDay } == true)
        }
        return blocked.kind == .billingProblem
    }

    private static func distinct(_ items: [Observation]) -> [Observation] {
        var messages = Set<String>()
        var orders = Set<String>()
        return items.sorted { lhs, rhs in
            if lhs.receipt.date != rhs.receipt.date { return lhs.receipt.date < rhs.receipt.date }
            let left = priority(lhs.receipt.kind), right = priority(rhs.receipt.kind)
            if left != right { return left < right }
            return lhs.finding.id < rhs.finding.id
        }.filter { item in
            if !item.finding.messageID.isEmpty, !messages.insert(item.finding.messageID).inserted { return false }
            guard item.receipt.kind == .payment, let order = normalizedOrder(item.receipt.orderID, baseOnly: false) else { return true }
            return orders.insert(order).inserted
        }
    }

    private static func priority(_ kind: PlayReceipt.Kind) -> Int {
        switch kind {
        case .payment, .reactivated, .renewalReminder, .introPriceEnding: 0
        case .billingProblem: 1
        case .suspended: 2
        case .cancelled: 3
        case .expired: 4
        }
    }

    private static func normalizedOrder(_ value: String?, baseOnly: Bool) -> String? {
        guard let value = nonEmpty(value)?.uppercased(),
              value.range(of: #"\A(?:GPA|SOP)\.[0-9][0-9.-]*\z"#, options: .regularExpression) != nil else { return nil }
        return baseOnly ? value.replacingOccurrences(of: #"\.\.\d+\z"#, with: "", options: .regularExpression) : value
    }

    private static func nonEmpty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func normalizedPlan(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func planVariants(_ plan: String) -> Set<String> {
        let normalized = normalizedPlan(plan)
        let quantity = #"\b(\d+)\s*(gb|tb)\b"#
        let base = normalized.replacingOccurrences(of: quantity, with: "$1 $2", options: .regularExpression)
        guard base.hasSuffix(")"), let open = base.lastIndex(of: "(") else { return [base] }
        // Google may print "storage (product)" in a receipt and reverse the
        // wording in a notice. Require the exact order before comparing variants.
        let unwrapped = normalizedPlan(String(base[..<open]))
        let parenthetical = normalizedPlan(String(base[base.index(after: open)..<base.index(before: base.endIndex)]))
        return [base, unwrapped + " " + parenthetical, parenthetical + " " + unwrapped]
    }

    private static func endOfPaidPeriod(start: Date, cycle: BillingCycle) -> Date? {
        switch cycle {
        case .weekly: calendar.date(byAdding: .day, value: 7, to: start)
        case .everyFourWeeks: calendar.date(byAdding: .day, value: 28, to: start)
        default: cycle.months.flatMap { calendar.date(byAdding: .month, value: $0, to: start) }
        }
    }

    private static func isRecent(_ date: Date, within days: Int, asOf: BillingDay) -> Bool {
        calendar.date(byAdding: .day, value: days, to: date).map { billingDay($0) >= asOf } == true
    }

    fileprivate static func billingDay(_ date: Date) -> BillingDay {
        BillingDay(date, calendar: calendar)
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }
}

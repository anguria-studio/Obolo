import Foundation
import OboloCore

/// Decides subscriptions over each merchant's series of evidence.
///
/// 1. Evidence is grouped by merchant (`MerchantResolver.isSame`, union-find in a fixed
///    order). Evidence via an intermediary with no merchant named is grouped by product.
/// 2. A merchant splits into contracts only on real grounds: several subscription
///    references on one channel that bill over overlapping spans, or several products that
///    each bill on their own regular schedule at the same time. References or product
///    labels that change from mail to mail (an order, plate or policy number) do not split.
/// 3. Charges and issued invoices (dated at their debit, or at issue plus the merchant's usual
///    delay when undated) collapse into one occurrence per billing event: the same reference,
///    or the same amount within a few days (4 days across channels, 1 day on one channel,
///    15 days between an undated invoice and its debit). An invoice due after `asOf` only
///    announces the next charge and, being the latest bill, its amount.
/// 4. Each contract is classified from the intervals between occurrences, the stated
///    terms, refunds, cancellations and how overdue the next expected payment is.
///
/// Further rules:
/// - `.other` mail is contact only: it never supplies a cycle, a price or a date.
/// - A notice mailed shortly before a charge of the same or an unstated amount belongs to
///   that charge, and a billing event is dated at its charge. Beside two or more priced
///   payments, a read message that states no amount is no payment and lends no date.
/// - Cadence comes from all payments fitting one cycle, else a class of equal amounts, else
///   a regular chain of five or more, else, for cycles of a year or more, the longest chain
///   with gaps in the cycle (335–396 days for yearly) and amounts rising at most 35% per
///   step, beside at most two strays unlike it in amount. Two lone payments a year apart at
///   very different amounts are not a series.
/// - The terms in force are the latest payment's: its stated cycle, else the span to the
///   stated end of access or next charge, else the pattern of the payments before it. A
///   cadence with two or more consistent intervals outweighs a cycle the latest payment
///   states. A switch (monthly to yearly) prices the contract at the latest payment.
/// - Prices: amounts within 2.5% of the one before are one level. A series whose latest two
///   payments agree and that holds at most three levels, or any series of a year or more,
///   has a fixed price (the latest) with a dated timeline; only many levels that keep
///   changing make `priceVaries`.
/// - A billing notice followed by a cancellation on or before its due date was never paid.
/// - A cancellation ends a subscription only if no charge, notice, start or price change is
///   mailed after it (after its access end, when stated); otherwise the candidate stays. With
///   a charge among them payments resumed and confidence is unaffected; with only notices,
///   starts or price changes it is `review` and the basis names both mails. A notice's due
///   date is never called a payment.
/// - A failed payment is a problem only with a contract to attach it to (payments, a start
///   or a stated cycle). A start without a fitting payment stays for review, with its stated
///   price, cycle and next date, while any mail from the merchant is recent (two cycles, at
///   least 13 months).
/// - Without a charge, a candidate resting on at most one priced mail is `review`. One billing
///   event is `review` too unless corroborated: a second event on the cadence, a start,
///   cancellation or price change, a notice for a later period, or a Google Play / App Store
///   channel. A lone unpriced payment whose only recurring signal is a stated cycle is a one-off.
/// - A notice is settled by a charge between its mail date and its due date (plus 4 days);
///   an amountless charge takes the notices' amount, and a settled notice's due date says
///   nothing about the next charge.
/// - A purchase restated within 5 days (same amount, or one read mail printing no amount) is
///   one payment, dated at the first mail.
/// - Payments all within 10 days with no cadence are one purchase. It recurs only when a
///   priced charge in it states a cycle (or a next date a month or more away) and nothing
///   contradicts it: a charge or authorisation of another amount, or a sibling whose product
///   shares no word with it. Otherwise it is a one-off.
/// - Products are judged as series of their own before the merchant is: an item naming no
///   product takes the product of the opened items sharing its subject (numbers and month names
///   aside) when they name one; products sharing a word other than a generic billing word are
///   one. Two product series that each hold a cadence (all intervals fitting, or a chain of five)
///   over overlapping spans are separate contracts. After such a split, a subject series whose
///   opened mails name several split products is account-wide mail: dismissed as ended when it
///   stopped before the per-product bills began; leftover notices with no amount, cycle or date
///   are no payments.
///   When only one product holds a cadence and the merchant's billing as a whole holds none,
///   that product is a contract of its own and the other products billing within its span are
///   listed with it, unpriced and unjudged, named in the basis.
///   When a merchant with such a split has a suggestion, its account-wide mail and leftover
///   notices are listed with the suggestion (with the products the account mail names, else with
///   every suggestion of the account), unpriced and named in the basis, never as dismissed
///   entries. A product contract that ended keeps its own entry.
/// - When no billing mail names a product, a fixed subject (numbers and month names aside)
///   identifies a series the way a product does. Series (by product or subject) whose priced
///   mails pair up as the same billing events (a reminder, an invoice and a receipt of one
///   payment) are one series; different amounts in the same period keep them apart.
/// - A loose chain whose mails state the cycle may miss up to as many periods as it bills. A
///   notice-only event is also measured at its issue date (due dates may drift while bills are
///   issued on a steady day); the longer chain wins.
/// - A step pattern moves one way; amounts that go up and then down vary, unless the latest
///   three stated bills (one issued but not yet due included) hold one price: that is fixed.
/// - Usage means irregular timing. Bills on a regular cadence (five or more, monthly to
///   quarterly, each within 8 days of its step, an occasional period missing) whose mails
///   state that cycle are a variable recurring bill, not usage: `priceVaries`, priced at the
///   latest amount, the basis giving the range, confidence at most `likely`. Without a stated
///   cycle the usual tolerance applies, so pay-as-you-go receipts stay usage.
/// - Within one merchant, named products that share no word are different subscriptions: a
///   cancellation, end or failed payment naming product X is a contract of its own and never
///   ends or troubles the contract whose billing mail names product Y.
///   Products are compared ignoring only the merchant's own name (display name, words all its
///   named identities share, domain labels), not other product names that sign its mail; billing
///   mail without a product belongs to neither side.
/// - Two billing events whose one interval is off the cycle the mail states are no series; the
///   latest stands alone and the other payment is left aside.
/// - A settled notice's amount and stated cycle belong to the payment that settles it (a
///   renewal paid by an amountless "policy issued" mail recurs); its due date implies no cycle.
/// - A payment that settles notices stating a due date pays the period from that due date: the
///   next charge is the due date plus one cycle. Without a settled notice it is the payment date
///   plus one cycle.
/// - A start is a contract: under 13 months old it is offered for review even with no price
///   or cycle; older, with no terms and nothing after it, it is dropped.
/// - Mail about a single order (a product that is only an order or reference number), and a
///   cancellation, end or failed payment naming no product and no subscription reference from
///   a merchant that also sells one-off (order mails, failed payments of two or more amounts)
///   while the contract's billing mail names its product, is left aside: it stays in the
///   evidence and is mentioned in the basis, but ends nothing.
/// - The display name is the most frequent name on direct mail that recurs or that a
///   merchant-domain sender supports, provided more items carry it than carry the bare
///   domain; otherwise the domain's label, capitalised and without the TLD. Free-mail
///   senders never name the merchant.
///
/// - `firstCharge` is the contract's earliest billing event, or, for a merchant with one
///   suggestion, its account-wide older payments. The editor's tracking anchor is set only for a
///   fixed price: the earliest series payment from which the app's schedule lands within
///   `anchorAgreement` days of the next charge (without one, of the latest payment); the
///   starting price starts there. A series found by subject alone is labelled by its subject.
///
/// Overdue rules, with d the cycle length in days: up to `grace` = max(3, min(0.2·d, 21))
/// days late is on time; later than that but within `lapse` (d + grace up to quarterly,
/// max(0.25·d, 60) days for longer cycles) the candidate stays with one level less
/// confidence and a basis that says the expected payment was not seen; beyond, the
/// merchant is dismissed as ended, but only after at least three occurrences showed a
/// habit of receipts. With one or two, the series stays for review while the merchant's
/// last mail is within 13 months (a cycle plus lapse for yearly and longer cycles). Monthly: on time until 6 days late, dismissed after
/// 36 days late (about 67 days after the last charge). Yearly: 21 and 91 days.
enum SubscriptionLedger {
    static func build(from evidence: [MailEvidence], asOf: Date) -> LedgerResult {
        var candidates = [SubscriptionCandidate]()
        var dismissed = [DismissedMerchant]()
        for group in merchantGroups(canonical(evidence.filter { $0.date <= asOf })) {
            var dismissals = [DismissedMerchant.Reason: (basis: String, evidence: [MailEvidence])]()
            let outcomes = contracts(in: group).map { ($0, evaluate($0, group: group, id: group.key + "\u{1F}" + $0.key, asOf: asOf)) }
            var suggested = outcomes.compactMap { contract, outcome -> (key: String, candidate: SubscriptionCandidate)? in
                if case .candidate(let candidate) = outcome { (contract.key, candidate) } else { nil }
            }
            var history = [Int: [MailEvidence]]()
            var earlier: Date?
            for (contract, outcome) in outcomes {
                switch outcome {
                case .candidate:
                    continue
                case .dismissed where contract.leftover && !suggested.isEmpty:
                    // Account-wide history and leftover notices of a merchant with a suggestion are
                    // listed with it, unpriced, rather than reported as "not a subscription".
                    let owners = suggested.indices.filter { contract.owners.contains(suggested[$0].key) }
                    for index in owners.isEmpty ? Array(suggested.indices) : owners { history[index, default: []] += contract.events }
                    // With one suggestion, the account's older payments are this relationship's earlier payments.
                    if suggested.count == 1, contract.superseded != nil,
                       let first = contract.events.filter({ $0.kind == .charge || $0.kind == .upcomingCharge }).map(\.date).min() {
                        earlier = min(earlier ?? first, first)
                    }
                case .dismissed(let reason, let basis):
                    let previous = dismissals[reason]
                    // The basis of the contract with the newest evidence speaks for the merchant.
                    let newer = (previous?.evidence.map(\.date).max() ?? .distantPast) <= (contract.events.map(\.date).max() ?? .distantPast)
                    dismissals[reason] = (newer ? basis : previous!.basis, (previous?.evidence ?? []) + contract.events)
                }
            }
            for (index, mails) in history { suggested[index].candidate = listing(mails, with: suggested[index].candidate, earlier: earlier) }
            candidates += suggested.map(\.candidate)
            for (reason, entry) in dismissals {
                dismissed.append(DismissedMerchant(merchant: group.merchant, reason: reason, basis: entry.basis,
                                                   evidence: newestFirst(entry.evidence)))
            }
        }
        candidates.sort { lhs, rhs in
            if lhs.confidence != rhs.confidence { return lhs.confidence > rhs.confidence }
            let left = lhs.evidence.first?.date ?? .distantPast, right = rhs.evidence.first?.date ?? .distantPast
            return left != right ? left > right : lhs.id < rhs.id
        }
        dismissed.sort { lhs, rhs in
            let left = lhs.evidence.first?.date ?? .distantPast, right = rhs.evidence.first?.date ?? .distantPast
            return left != right ? left > right : lhs.id < rhs.id
        }
        return LedgerResult(candidates: candidates, dismissed: dismissed)
    }

    /// The candidate with `history` added to its evidence and named in its basis, unpriced.
    private static func listing(_ history: [MailEvidence], with candidate: SubscriptionCandidate, earlier: Date? = nil) -> SubscriptionCandidate {
        let known = Set(candidate.evidence.map(\.id))
        let added = history.filter { !known.contains($0.id) }
        guard !added.isEmpty else { return candidate }
        let mails = added.filter { $0.kind != .other }.count
        let clause = mails == 0 ? "" : "; \(count(mails)) other bill\(mails == 1 ? "" : "s") for the whole account \(mails == 1 ? "is" : "are") listed with it, unpriced"
        let basis = candidate.basis.hasSuffix(".") ? String(candidate.basis.dropLast()) + clause + "." : candidate.basis + clause
        return SubscriptionCandidate(
            id: candidate.id, merchant: candidate.merchant, product: candidate.product, status: candidate.status,
            confidence: candidate.confidence, price: candidate.price, currency: candidate.currency, cycle: candidate.cycle,
            priceVaries: candidate.priceVaries, lastCharge: candidate.lastCharge, nextCharge: candidate.nextCharge,
            accessEnds: candidate.accessEnds, paymentMethod: candidate.paymentMethod, priceTimeline: candidate.priceTimeline,
            basis: basis, evidence: newestFirst(candidate.evidence + added),
            firstCharge: [candidate.firstCharge, earlier].compactMap { $0 }.min(),
            trackingAnchor: candidate.trackingAnchor, anchorFromPurchaseMail: candidate.anchorFromPurchaseMail)
    }

    // MARK: Grouping

    private struct Group {
        let key: String
        let merchant: MerchantIdentity
        let events: [MailEvidence]
        /// Words of the merchant's own names, ignored when comparing product labels.
        let ownWords: Set<String>
        /// "PayPal" when the merchant is unknown behind an intermediary.
        let via: String?
    }

    private struct Contract {
        let key: String
        let events: [MailEvidence]
        /// For mail covering several split products: when the per-product bills began.
        var superseded: Date? = nil
        /// Another product's irregular bills on the same account: listed, never priced or judged.
        var aside: [MailEvidence] = []
        /// Account-wide mail left after a product split. When the merchant has a suggestion it is
        /// listed with the suggestions of `owners` (product contract keys; empty: all of them)
        /// instead of being reported as a dismissed entry.
        var leftover = false
        var owners = Set<String>()
    }

    /// Input order never matters: sort fully, then drop repeated reports of one message.
    private static func canonical(_ evidence: [MailEvidence]) -> [MailEvidence] {
        let sorted = evidence.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            if lhs.id != rhs.id { return lhs.id < rhs.id }
            if lhs.certainty != rhs.certainty { return lhs.certainty == .stated }
            return "\(lhs.amount ?? -1)\(lhs.currency ?? "")" < "\(rhs.amount ?? -1)\(rhs.currency ?? "")"
        }
        var seen = Set<String>()
        return sorted.filter { seen.insert($0.id).inserted }
    }

    private static func merchantGroups(_ items: [MailEvidence]) -> [Group] {
        let known = items.filter { !MerchantResolver.isUnknown($0.merchant) }
        let identities = Set(known.map(\.merchant)).sorted { ($0.key, $0.name, $0.domain ?? "") < ($1.key, $1.name, $1.domain ?? "") }
        let profiles = identities.map(MerchantResolver.Profile.init)
        var parent = Array(identities.indices)
        func root(_ index: Int) -> Int {
            var index = index
            while parent[index] != index { parent[index] = parent[parent[index]]; index = parent[index] }
            return index
        }
        for i in profiles.indices {
            for j in profiles.indices where j > i && profiles[i].matches(profiles[j]) {
                let (a, b) = (root(i), root(j))
                if a != b { parent[max(a, b)] = min(a, b) }
            }
        }
        let indexOf = Dictionary(uniqueKeysWithValues: identities.enumerated().map { ($1, $0) })
        var groups = Dictionary(grouping: known) { root(indexOf[$0.merchant]!) }.map { index, events -> Group in
            let members = identities.indices.filter { root($0) == index }.map { identities[$0] }
            let domains = Dictionary(grouping: events.compactMap(\.merchant.domain), by: { $0 })
            let domain = domains.max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key
            // A merchant's own sender name beats the legal spelling an intermediary prints. Among
            // direct mail, each name scores the items that carry it (on the evidence or as the
            // display name of a merchant-domain sender; a personal free-mail sender names no
            // merchant). A name on two or more items, or one a sender supports, is eligible; the
            // most frequent eligible names win, a bare domain only when no real name is left.
            let directEvents = events.filter { $0.channel == .direct }
            let direct = Set(directEvents.map(\.merchant.name))
            let names = members.map(\.name).filter(direct.contains)
            var score = [String: Int]()
            var backed = Set<String>()
            var domainNames = Set(directEvents.compactMap { $0.merchant.domain?.lowercased() })
            for item in directEvents {
                var carried: Set<String> = [item.merchant.name]
                let sender = MerchantResolver.identity(named: nil, sender: item.sender)
                if let domain = sender.domain, !sender.name.isEmpty, !MerchantResolver.isUnknown(sender) {
                    domainNames.insert(domain.lowercased())
                    // A sender without a display name only repeats its domain.
                    if !MerchantResolver.isDomainName(sender.name) && sender.name.lowercased() != domain.lowercased() { carried.insert(sender.name) }
                    backed.formUnion(carried.filter { name in
                        MerchantResolver.isSame(MerchantIdentity(name: name, key: MerchantResolver.tokens(name).core.joined(), domain: nil), sender)
                    })
                }
                for name in carried { score[name, default: 0] += 1 }
            }
            let eligible = score.filter { $0.value >= 2 || backed.contains($0.key) }
            func isDomain(_ name: String) -> Bool { MerchantResolver.isDomainName(name) || domainNames.contains(name.lowercased()) }
            // A real name must be carried by more items than the bare domain to stand for the
            // merchant; otherwise the domain's label is the name.
            let domainScore = score.filter { isDomain($0.key) }.values.max() ?? 0
            let real = eligible.filter { !isDomain($0.key) && $0.value > domainScore }
            let bare = score.filter { isDomain($0.key) }
            let ranked = !real.isEmpty ? real : domainScore > 0 ? bare : eligible
            let top = ranked.values.max()
            let pool = top.map { top in ranked.filter { $0.value == top }.map(\.key) } ?? (names.isEmpty ? members.map(\.name) : names)
            let chosen = MerchantResolver.displayName(among: pool)
            // A bare domain is shown as its label, capitalised, never with the TLD.
            let shown = isDomain(chosen) ? MerchantResolver.label(of: chosen.lowercased()).prefix(1).uppercased() + MerchantResolver.label(of: chosen.lowercased()).dropFirst() : chosen
            let merchant = MerchantIdentity(name: shown,
                                            key: identities[index].key, domain: domain)
            let words = Set(members.flatMap { MerchantResolver.words($0.name) } + members.compactMap(\.domain).map { MerchantResolver.label(of: $0) })
            return Group(key: merchant.key, merchant: merchant, events: events, ownWords: words, via: nil)
        }
        let unknown = Dictionary(grouping: items.filter { MerchantResolver.isUnknown($0.merchant) }) { item -> String in
            let label = MerchantResolver.words(item.product ?? "").joined(separator: " ")
            let part = if !label.isEmpty { "p:" + label }
                else if let reference = normalized(item.subscriptionReference) { "r:" + reference }
                else if let amount = item.amount { "a:\(item.currency ?? "")\(amount)" }
                else { "m:" + item.messageID }
            return item.merchant.key + "|" + part
        }
        groups += unknown.map { key, events in
            let products = events.compactMap(\.product).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            let name = products.isEmpty ? events[0].merchant.name : MerchantResolver.displayName(among: products, cleaning: false)
            let merchant = MerchantIdentity(name: name, key: key, domain: nil)
            return Group(key: key, merchant: merchant, events: events, ownWords: [],
                         via: MerchantResolver.intermediaryName(of: events[0].merchant))
        }
        return groups.sorted { $0.key < $1.key }
    }

    // MARK: Contracts

    private static func contracts(in group: Group) -> [Contract] {
        let events = group.events
        var references = [MailEvidence.Channel: Set<String>]()
        for item in events { if let reference = normalized(item.subscriptionReference) { references[item.channel, default: []].insert(reference) } }
        if let best = references.filter({ $0.value.count >= 2 })
            .max(by: { ($0.value.count, $1.key.rawValue) < ($1.value.count, $0.key.rawValue) }) {
            let channel = best.key
            let seeds = best.value.sorted().map { ref in
                (key: "ref:" + ref, events: events.filter { $0.channel == channel && normalized($0.subscriptionReference) == ref })
            }
            // Numbers that succeed one another (a renewed policy, a number printed per mail)
            // are one contract; two references split only when they bill at the same time.
            let spans = seeds.compactMap { seed -> (first: Date, last: Date, count: Int)? in
                let dates = occurrences(seed.events, asOf: .distantFuture).map(\.date)
                guard let first = dates.first, let last = dates.last else { return nil }
                return (first, last, dates.count)
            }
            let concurrent = spans.indices.contains { i in
                spans.indices.contains { j in
                    guard i != j, max(spans[i].first, spans[j].first) <= min(spans[i].last, spans[j].last) else { return false }
                    return (spans[i].count >= 2 && spans[j].count >= 2) || day(spans[i].first) == day(spans[j].first)
                }
            }
            if concurrent { return distribute(events, seeds: seeds, group: group) }
        }
        // Different products split only when each bills on its own schedule at the same time.
        // Each product's series is judged on its own cadence before the merchant is: two supplies
        // on one account interleave into what looks irregular as a whole.
        let labels = samePayment(seriesLabels(events, group: group), events: events)
        let byLabel = Dictionary(grouping: events.filter { $0.kind == .charge || $0.kind == .upcomingCharge }) { labels[$0.id] ?? "" }
        let regular = byLabel.filter { !$0.key.isEmpty }.compactMap { label, items -> (String, Date, Date)? in
            let found = occurrences(items, asOf: .distantFuture)
            let dates = found.map(\.date)
            // The span is the cadence's own: earlier stray mail naming the product does not extend it.
            let chain = bestFit(dates) != nil ? dates : detectSeries(found).flatMap { $0.members.count >= 5 ? $0.members.map(\.date) : nil }
            guard dates.count >= 2, let chain, let first = chain.first, let last = chain.last else { return nil }
            return (label, first, last)
        }.sorted { $0.0 < $1.0 }
        let concurrent = regular.contains { lhs in
            regular.contains { rhs in lhs.0 != rhs.0 && max(lhs.1, rhs.1) < min(lhs.2, rhs.2) }
        }
        guard concurrent else {
            return onePriceSeries(events, labels: labels, regular: regular, group: group) ?? lifecycleApart(events, group: group)
        }
        let seeds = regular.map { label, _, _ in
            (key: "product:" + label, events: events.filter { labels[$0.id] == label })
        }
        return accountWide(distribute(events, seeds: seeds, group: group), all: events, labels: labels, split: Set(regular.map(\.0)),
                           start: regular.map(\.1).min()!)
    }

    /// One product holds a cadence of its own while the merchant's billing as a whole does not,
    /// and other products bill on the same account within its span (a gas supply billed every
    /// one to four months beside a monthly electricity supply). The regular product is a contract
    /// of its own; the other products' mail is listed with it, unpriced and unjudged, rather than
    /// making the whole account look like usage.
    private static func onePriceSeries(_ events: [MailEvidence], labels: [String: String], regular: [(String, Date, Date)], group: Group) -> [Contract]? {
        guard !regular.isEmpty else { return nil }
        let billing = events.filter { $0.kind == .charge || $0.kind == .upcomingCharge }
        let whole = occurrences(billing, asOf: .distantFuture)
        guard bestFit(whole.map(\.date)) == nil, detectSeries(whole) == nil else { return nil }
        let steady = Set(regular.map(\.0))
        let others = billing.filter { item in labels[item.id].map { !steady.contains($0) } ?? false }
        let siblings = Set(others.filter { item in regular.contains { item.date >= $0.1 && item.date <= $0.2 } }
            .compactMap { labels[$0.id] })
        guard !siblings.isEmpty else { return nil }
        let aside = events.filter { siblings.contains(labels[$0.id] ?? "") }
        let ids = Set(aside.map(\.id))
        let rest = events.filter { !ids.contains($0.id) }
        let seeds = regular.map { label, _, _ in (key: "product:" + label, events: rest.filter { labels[$0.id] == label }) }
        var result = accountWide(distribute(rest, seeds: seeds, group: group), all: events, labels: labels,
                                 split: steady.union(siblings), start: regular.map(\.1).min()!)
        if let index = result.firstIndex(where: { $0.key.hasPrefix("product:") }) { result[index].aside = aside }
        return result
    }

    /// After a product split, a subject series whose opened mails name two or more of the split
    /// products is account-wide mail (one payment confirmation for every supply): it forms a
    /// contract of its own and is not a further subscription.
    private static func accountWide(_ contracts: [Contract], all: [MailEvidence], labels: [String: String], split: Set<String>, start: Date) -> [Contract] {
        guard let index = contracts.firstIndex(where: { $0.key == "residual" }) else { return contracts }
        var contracts = contracts
        contracts[index].leftover = true
        let named = Dictionary(grouping: all.filter { $0.certainty == .stated && split.contains(labels[$0.id] ?? "") }) { subjectKey($0.subject) }
        let shared = Set(named.filter { !$0.key.isEmpty && Set($0.value.compactMap { labels[$0.id] }).count >= 2 }.keys)
        let residual = contracts[index].events
        let account = residual.filter { shared.contains(subjectKey($0.subject)) }
        guard !account.isEmpty else { return contracts }
        let ids = Set(account.map(\.id))
        var result = contracts
        result[index] = Contract(key: "residual", events: residual.filter { !ids.contains($0.id) }, leftover: true)
        if result[index].events.isEmpty { result.remove(at: index) }
        // The account-wide series belongs to the products its opened mails name.
        let owners = Set(account.flatMap { named[subjectKey($0.subject)] ?? [] }.compactMap { labels[$0.id] }.map { "product:" + $0 })
        return result + [Contract(key: "account", events: account, superseded: start, leftover: true, owners: owners)]
    }

    /// Products that are named and share no word are different subscriptions: a cancellation,
    /// end or failed payment naming product X never ends or troubles the contract whose billing
    /// mail (charges, notices, starts, price changes) names product Y. Such lifecycle mail forms
    /// a contract of its own per product. Mail about a single order is not a product.
    /// Billing mail without a product belongs to neither side and never prevents the split.
    private static func lifecycleApart(_ events: [MailEvidence], group: Group) -> [Contract] {
        let billing = Set(events.filter { [.charge, .upcomingCharge, .started, .priceChange].contains($0.kind) }
            .flatMap { offerWords($0.product, group) })
        let apart = events.filter { item in
            guard lifecycle.contains(item.kind), !isOrderReference(item.product) else { return false }
            let own = offerWords(item.product, group)
            return !billing.isEmpty && !own.isEmpty && own.isDisjoint(with: billing)
        }
        guard !apart.isEmpty else { return [Contract(key: "", events: events)] }
        let ids = Set(apart.map(\.id))
        let byLabel = Dictionary(grouping: apart) { label($0.product, group) }
        return [Contract(key: "", events: events.filter { !ids.contains($0.id) })]
            + byLabel.keys.sorted().map { key in Contract(key: "product:" + key, events: byLabel[key]!) }
    }

    /// The words that tell one of the merchant's products from another. Only the merchant's own
    /// name is ignored: its display name, the words every named identity of it shares, and its
    /// sender domains' labels; not the names of its other products, which may sign mail of their
    /// own ("Retailer Prime"). A product named only in such words keeps those that no domain
    /// label spells ("Prime" for the merchant "Retailer Prime").
    private static func offerWords(_ product: String?, _ group: Group) -> Set<String> {
        let words = MerchantResolver.words(product ?? "").filter { $0.count >= 3 && !filler.contains($0) }
        let labels = Set(group.events.compactMap(\.merchant.domain).map { MerchantResolver.compact(MerchantResolver.label(of: $0)) })
        let names = Set(group.events.map(\.merchant.name)).filter { !MerchantResolver.isDomainName($0) }.map { Set(MerchantResolver.words($0)) }
        let common = names.dropFirst().reduce(names.first ?? []) { $0.intersection($1) }
        let own = Set(MerchantResolver.words(group.merchant.name)).union(common).union(labels)
        let distinct = words.filter { !own.contains($0) }
        return Set(distinct.isEmpty ? words.filter { word in !labels.contains { $0.contains(word) } } : distinct)
    }

    private static let lifecycle: Set<MailEvidence.Kind> = [.cancelled, .ended, .paymentFailed]

    /// "Order no. 406-1234567", "Ordine n. 88123": once the tokens holding digits are removed,
    /// only words that introduce an order or reference number remain.
    private static func isOrderReference(_ product: String?) -> Bool {
        let tokens = (product ?? "").lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let numbers = tokens.filter { $0.contains { $0.isNumber } }
        let rest = tokens.filter { !$0.contains { $0.isNumber } }
        let order: Set<String> = ["order", "ordine", "ordinativo", "commande", "bestellung", "pedido", "encomenda", "no", "nr", "n",
                                  "num", "number", "numero", "nummer", "ref", "rif", "reference", "riferimento", "id", "di", "de", "del", "your", "il", "tuo", "votre"]
        return !numbers.isEmpty && !rest.isEmpty && rest.allSatisfy(order.contains)
    }

    /// Lifecycle mail that does not concern a subscription contract: mail about a single order,
    /// or a cancellation, end or failed payment naming no product and no subscription
    /// reference from a merchant that also sells one-off (order mails, or failed payments of
    /// two or more amounts) while the contract's billing mail names its product.
    private static func asides(_ events: [MailEvidence], group: Group) -> Set<String> {
        let failed = Set(events.filter { $0.kind == .paymentFailed && blank($0.product) }.compactMap(priceKey))
        let sellsOnce = events.contains { isOrderReference($0.product) } || failed.count >= 2
        let named = events.contains { [.charge, .upcomingCharge, .started, .priceChange].contains($0.kind) && !productWords($0.product, group).isEmpty }
        return Set(events.filter { item in
            guard lifecycle.contains(item.kind) else { return false }
            if isOrderReference(item.product) { return true }
            return sellsOnce && named && blank(item.product) && normalized(item.subscriptionReference) == nil
        }.map(\.id))
    }

    private static func blank(_ text: String?) -> Bool { (text ?? "").trimmingCharacters(in: .whitespaces).isEmpty }

    /// The product series each item belongs to. Products that share a word other than a generic
    /// billing word ("bill", "invoice") are one product: "Electricity bill" and "Electricity".
    /// An item naming no product takes the product of the opened items that share its subject
    /// (digits and month names aside), when they all name one: unread siblings of a bill series
    /// belong to it. A product of filler words only keeps its exact label.
    private static func seriesLabels(_ events: [MailEvidence], group: Group) -> [String: String] {
        func words(_ item: MailEvidence) -> Set<String> { Set(productWords(item.product, group)).subtracting(billingWords) }
        var clusters = [Set<String>]()
        for item in events {
            var own = words(item)
            guard !own.isEmpty else { continue }
            for cluster in clusters where !cluster.isDisjoint(with: own) { own.formUnion(cluster) }
            clusters.removeAll { !$0.isDisjoint(with: own) }
            clusters.append(own)
        }
        func key(_ item: MailEvidence) -> String? {
            let own = words(item)
            if let cluster = clusters.first(where: { !$0.isDisjoint(with: own) }) { return cluster.sorted().joined(separator: " ") }
            let exact = label(item.product, group)
            return exact.isEmpty ? nil : "=" + exact
        }
        var labels = [String: String]()
        for item in events { if let key = key(item) { labels[item.id] = key } }
        let bySubject = Dictionary(grouping: events.filter { labels[$0.id] != nil && $0.certainty == .stated }) { subjectKey($0.subject) }
        for item in events where labels[item.id] == nil && blank(item.product) {
            let subject = subjectKey(item.subject)
            guard !subject.isEmpty, let siblings = bySubject[subject] else { continue }
            let keys = Set(siblings.compactMap { labels[$0.id] })
            if keys.count == 1 { labels[item.id] = keys.first }
        }
        // When no billing mail names a product, a fixed subject identifies a series the way a
        // product does: two lines billed together under two fixed subjects are two series.
        let billing = events.filter { $0.kind == .charge || $0.kind == .upcomingCharge }
        if !billing.contains(where: { labels[$0.id] != nil }) {
            for item in billing {
                let subject = subjectKey(item.subject)
                if !subject.isEmpty { labels[item.id] = "~" + subject }
            }
        }
        return labels
    }

    /// Series that describe one payment (a reminder, an invoice and a receipt; a notice naming
    /// the plan and a receipt naming it differently) are one series. Two series are the same
    /// payment when, built into billing events together, at least half of the smaller one's
    /// events pair with the other's: same due day and amount, or a notice settled by the
    /// payment. Only mails that state an amount are compared (an unread sibling pairs with
    /// anything); different amounts in the same period never pair, so two supplies billed on
    /// one day stay apart. A series stating no amount at all is compared whole: when in doubt
    /// the series are one.
    private static func samePayment(_ labels: [String: String], events: [MailEvidence]) -> [String: String] {
        let billing = events.filter { $0.kind == .charge || $0.kind == .upcomingCharge }
        let all = Dictionary(grouping: billing.filter { labels[$0.id] != nil }) { labels[$0.id]! }
        let series = all.mapValues { items in
            let priced = items.filter { $0.certainty == .stated && $0.amount != nil }
            return priced.isEmpty ? items : priced
        }
        let keys = series.keys.sorted()
        guard keys.count >= 2 else { return labels }
        var parent = Dictionary(uniqueKeysWithValues: keys.map { ($0, $0) })
        func root(_ key: String) -> String { var key = key; while parent[key]! != key { key = parent[key]! }; return key }
        let counts = series.mapValues { occurrences($0, asOf: .distantFuture).count }
        for (i, lhs) in keys.enumerated() {
            for rhs in keys.dropFirst(i + 1) {
                let together = occurrences(series[lhs]! + series[rhs]!, asOf: .distantFuture).count
                let paired = counts[lhs]! + counts[rhs]! - together
                guard paired > 0, paired * 2 >= min(counts[lhs]!, counts[rhs]!) else { continue }
                let (a, b) = (root(lhs), root(rhs))
                if a != b { parent[max(a, b)] = min(a, b) }
            }
        }
        return labels.mapValues { label in parent[label] == nil ? label : root(label) }
    }

    private static let billingWords: Set<String> = ["bill", "bills", "billing", "bolletta", "bollette", "invoice", "fattura", "fatture",
                                                    "statement", "supply", "fornitura", "service", "servizio", "account", "conto",
                                                    "payment", "pagamento", "receipt", "ricevuta", "charge", "addebito"]

    /// How far the app's schedule from a tracking anchor may land from the ledger's next charge.
    static let anchorAgreement: Double = 3

    /// All 7 supported languages' month names (folded to lowercase ASCII) for subject-series grouping.
    private static let subjectMonths: Set<String> = Set("""
        january february march april may june july august september october november december \
        jan feb mar apr jun jul aug sep sept oct nov dec \
        gennaio febbraio marzo aprile maggio giugno luglio agosto settembre ottobre novembre dicembre gen mag giu lug ott dic \
        janvier fevrier mars avril mai juin juillet aout septembre octobre decembre janv fevr avr juil \
        januar februar marz juni juli oktober dezember mrz okt dez \
        enero febrero abril mayo junio julio septiembre setiembre octubre noviembre diciembre ene abr \
        januari februari maart mei augustus mrt \
        janeiro fevereiro marco maio junho julho setembro outubro novembro dezembro fev
        """.split(separator: " ").map(String.init))

    /// A subject shown as a product label: its words as written, without numbers, month names
    /// or dates. "Your electricity bill 3/2026" reads "Your electricity bill".
    private static func subjectText(_ subject: String) -> String {
        return subject.split(whereSeparator: \.isWhitespace).map(String.init)
            .filter { word in
                let folded = word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                    .filter(\.isLetter)
                return !word.contains { $0.isNumber } && !subjectMonths.contains(folded)
            }
            .joined(separator: " ").trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
    }

    /// A subject with its numbers and month names removed: "Your bill 3/2026 for March" and
    /// "Your bill 4/2026 for April" are one series.
    private static func subjectKey(_ subject: String) -> String {
        let folded = subject.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return folded.split { !$0.isLetter }.map(String.init).filter { !subjectMonths.contains($0) }.joined(separator: " ")
    }

    /// Attaches the remaining events to the one seed they share product words or an
    /// amount with. Events that fit several or none form a residual contract.
    private static func distribute(_ events: [MailEvidence], seeds: [(key: String, events: [MailEvidence])], group: Group) -> [Contract] {
        let seeded = Set(seeds.flatMap { $0.events.map(\.id) })
        var buckets = seeds.map { (key: $0.key, events: $0.events) }
        let words = seeds.map { Set($0.events.flatMap { productWords($0.product, group) }) }
        let amounts = seeds.map { Set($0.events.filter { $0.kind == .charge }.compactMap(priceKey)) }
        var residual = [MailEvidence]()
        for item in events where !seeded.contains(item.id) {
            let own = Set(productWords(item.product, group))
            var matches = buckets.indices.filter { !own.isEmpty && !own.isDisjoint(with: words[$0]) }
            if matches.count != 1, let key = priceKey(item) { matches = buckets.indices.filter { amounts[$0].contains(key) } }
            if matches.count == 1 { buckets[matches[0]].events.append(item) } else { residual.append(item) }
        }
        if !residual.isEmpty { buckets.append((key: "residual", events: residual)) }
        return buckets.map { Contract(key: $0.key, events: $0.events.sorted { ($0.date, $0.id) < ($1.date, $1.id) }) }
    }

    private static let filler: Set<String> = ["plan", "subscription", "membership", "monthly", "yearly", "annual", "abbonamento",
                                              "mensile", "annuale", "renewal", "rinnovo", "premium", "plus", "pro", "basic"]

    private static func productWords(_ product: String?, _ group: Group) -> [String] {
        return MerchantResolver.words(product ?? "").filter { $0.count >= 3 && !group.ownWords.contains($0) && !filler.contains($0) }
    }

    private static func label(_ product: String?, _ group: Group) -> String {
        MerchantResolver.words(product ?? "").filter { !group.ownWords.contains($0) }.joined(separator: " ")
    }

    private static func priceKey(_ item: MailEvidence) -> String? {
        guard item.certainty == .stated, let amount = item.amount, let currency = item.currency else { return nil }
        return "\(currency):\(amount)"
    }

    // MARK: Occurrences

    /// One billing event, possibly reported by several messages.
    private struct Occurrence {
        var date: Date
        var members: [MailEvidence]
        var refunded = false

        /// Only stated amounts price a series; an inferred sibling only marks a date.
        var priced: MailEvidence? {
            members.first { $0.kind == .charge && $0.certainty == .stated && $0.amount != nil && $0.currency != nil }
                ?? members.first { $0.certainty == .stated && $0.amount != nil && $0.currency != nil }
        }
        var amount: Decimal? { priced?.amount }
        var currency: String? { priced?.currency }
        var money: String? { priced.flatMap { format($0.amount, $0.currency) } }
    }

    private static func occurrences(_ events: [MailEvidence], asOf: Date) -> [Occurrence] {
        // An invoice is the billing event of its period, dated at its debit. Undated ones
        // (often unread siblings) take the merchant's usual issue-to-debit delay.
        let delays = events.filter { $0.kind == .upcomingCharge && $0.certainty == .stated }
            .compactMap { item in item.nextChargeDate.map { days(from: item.date, to: $0) } }
            .filter { $0 >= 0 && $0 <= 45 }.sorted()
        let delay = delays.isEmpty ? 0 : delays[delays.count / 2]
        let billing = events.compactMap { item -> (date: Date, item: MailEvidence)? in
            switch item.kind {
            case .charge:
                if let amount = item.amount, amount <= 0 { return nil }
                return (item.date, item)
            case .upcomingCharge:
                // One that falls due after `asOf` only announces the next charge.
                let due = item.nextChargeDate ?? calendar.date(byAdding: .day, value: Int(delay), to: item.date)!
                return due <= asOf ? (due, item) : nil
            default:
                return nil
            }
        }.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            if (lhs.item.kind == .charge) != (rhs.item.kind == .charge) { return lhs.item.kind == .charge }
            if lhs.item.certainty != rhs.item.certainty { return lhs.item.certainty == .stated }
            return lhs.item.id < rhs.item.id
        }
        var result = [Occurrence]()
        for (date, item) in billing {
            if let index = result.indices.reversed().first(where: { sameEvent(result[$0], item, date) }) {
                result[index].members.append(item)
            } else {
                result.append(Occurrence(date: date, members: [item]))
            }
        }
        // A charge dates its billing event; notices only announce it.
        for index in result.indices {
            if let paid = result[index].members.filter({ $0.kind == .charge }).map(\.date).min() { result[index].date = paid }
        }
        // A notice is settled by the first charge of the same amount (or with either amount unstated) that
        // falls between the notice's mail date and its due date plus 4 days of grace (paying
        // early is normal). Undated notices reach up to 45 days, and never further than half
        // the interval since the previous charge. A settled notice is no payment of its own.
        result.sort { $0.date < $1.date }
        let charges = result.indices.filter { result[$0].members.contains { $0.kind == .charge } }
        var settled = [Int: [MailEvidence]]()
        var absorbed = Set<Int>()
        for index in result.indices where !charges.contains(index) && result[index].members.allSatisfy({ $0.kind == .upcomingCharge }) {
            let notice = result[index]
            let target = charges.first { candidate in
                let charge = result[candidate]
                let previous = charges.last { $0 < candidate }.map { result[$0].date }
                let reach = min(45, previous.map { days(from: $0, to: charge.date) / 2 } ?? 45)
                guard notice.amount == nil || charge.amount == nil || (notice.amount == charge.amount && notice.currency == charge.currency) else { return false }
                return notice.members.allSatisfy { item in
                    let lead = days(from: item.date, to: charge.date)
                    guard lead >= 0 else { return false }
                    if let due = item.nextChargeDate { return days(from: charge.date, to: due) >= -4 && lead <= 45 }
                    return lead < reach
                }
            }
            if let target { settled[target, default: []] += notice.members; absorbed.insert(index) }
        }
        for (target, members) in settled { result[target].members += members }
        return result.indices.filter { !absorbed.contains($0) }.map { result[$0] }
    }

    private static func sameEvent(_ occurrence: Occurrence, _ item: MailEvidence, _ date: Date) -> Bool {
        var conflicting = false
        for member in occurrence.members {
            guard let lhs = normalized(member.reference), let rhs = normalized(item.reference) else { continue }
            if lhs == rhs { return true }
            if member.channel == item.channel { conflicting = true }
        }
        if conflicting { return false }
        if item.certainty == .stated, let amount = item.amount, let priced = occurrence.priced {
            guard priced.amount == amount, priced.currency == item.currency || item.currency == nil else { return false }
        }
        let undatedInvoice = (occurrence.members + [item]).contains { $0.kind == .upcomingCharge && $0.nextChargeDate == nil }
        let crossChannel = occurrence.members.contains { $0.channel != item.channel || $0.kind != item.kind }
        // A purchase restated a few days later (confirmation, documents, receipt) is one payment:
        // two charges up to 5 days apart at the same amount, or with one that was read and
        // prints no amount. Unread siblings without an amount stay separate payments.
        let unpricedRead = { (members: [MailEvidence]) in members.allSatisfy { $0.certainty == .stated && $0.amount == nil } }
        let restated = item.kind == .charge && occurrence.members.contains { $0.kind == .charge } &&
            ((item.amount != nil && item.amount == occurrence.amount) || unpricedRead([item]) || (occurrence.priced == nil && unpricedRead(occurrence.members)))
        let window = undatedInvoice ? 15.0 : restated ? 5 : crossChannel ? 4 : 1
        return abs(days(from: occurrence.date, to: date)) <= window
    }

    private static func applyRefunds(_ occurrences: inout [Occurrence], _ events: [MailEvidence]) {
        for refund in events where refund.kind == .refund {
            let reference = normalized(refund.reference)
            let byReference = reference.flatMap { reference in
                occurrences.indices.first { index in !occurrences[index].refunded && occurrences[index].members.contains { normalized($0.reference) == reference } }
            }
            let byAmount = occurrences.indices.last { index in
                let charge = occurrences[index]
                let gap = days(from: charge.date, to: refund.date)
                guard !charge.refunded, gap >= -1, gap <= 45 else { return false }
                guard let amount = refund.amount else { return true }
                return charge.amount == amount && (refund.currency == nil || charge.currency == refund.currency)
            }
            if let index = byReference ?? byAmount { occurrences[index].refunded = true }
        }
    }

    // MARK: Cadence

    private struct Series {
        let cycle: BillingCycle
        let members: [Occurrence]
        let gaps: Int
        /// Some payments in the series' span fall outside it.
        let partial: Bool
    }

    private static let cycles: [BillingCycle] = [.monthly, .yearly, .weekly, .everyFourWeeks, .quarterly,
                                                 .custom(months: 2), .custom(months: 6), .everyTwoYears]

    /// The cycle whose consecutive intervals all fit, at most one skipped period allowed,
    /// with the least mean deviation. Ties keep the order of `cycles`, monthly first.
    private static func bestFit(_ dates: [Date]) -> (cycle: BillingCycle, gaps: Int)? {
        guard dates.count >= 2 else { return nil }
        var best: (cycle: BillingCycle, gaps: Int, error: Double)?
        for cycle in cycles {
            var gaps = 0, singles = 0, error = 0.0
            var fits = true
            for (lhs, rhs) in zip(dates, dates.dropFirst()) {
                let steps = (1...2).map { ($0, abs(days(from: advance(lhs, cycle, by: $0), to: rhs))) }
                    .filter { $0.1 <= tolerance(cycle) }
                guard let step = steps.min(by: { $0.1 < $1.1 }) else { fits = false; break }
                if step.0 == 1 { singles += 1 } else { gaps += 1 }
                error += step.1
            }
            guard fits, singles >= 1, gaps <= 1 else { continue }
            let mean = error / Double(dates.count - 1)
            if best == nil || mean < best!.error { best = (cycle, gaps, mean) }
        }
        return best.map { ($0.cycle, $0.gaps) }
    }

    private static func detectSeries(_ occurrences: [Occurrence]) -> Series? {
        if let fit = bestFit(occurrences.map(\.date)) {
            // One interval of a year or more is weak: the two amounts must look like one price.
            if occurrences.count == 2, (fit.cycle.months ?? 0) >= 12, !similar(occurrences[0], occurrences[1]) { return nil }
            return Series(cycle: fit.cycle, members: occurrences, gaps: fit.gaps, partial: false)
        }
        // A fixed fee among irregular extra payments: the equal amounts carry the series.
        let classes = Dictionary(grouping: occurrences.filter { $0.amount != nil }) { "\($0.currency ?? ""):\($0.amount!)" }
            .values.filter { $0.count >= 3 }
            .compactMap { members in bestFit(members.map(\.date)).map { Series(cycle: $0.cycle, members: members, gaps: $0.gaps, partial: false) } }
        if let series = classes.max(by: { ($0.members.count, $0.members.last!.date) < ($1.members.count, $1.members.last!.date) }) {
            return series
        }
        // A varying bill (or one with an occasional extra payment): a regular chain of at least
        // five, four or more periods, that covers four fifths of the payments in its span. Bills
        // issued on a working day drift: for monthly to quarterly cycles a step may land up to 8
        // days off, and an occasional period may be missing (one per six members), but only when
        // a mail in the chain states that cycle. Pay-as-you-go receipts state none, so random
        // gaps never pass for a bill.
        // Bills are issued on a steady day while their due dates may shift: a notice-only event is
        // also measured at its issue date, and the longer chain wins.
        var chains = [Series]()
        for issued in [false, true] {
        func when(_ occurrence: Occurrence) -> Date {
            guard issued, !occurrence.members.contains(where: { $0.kind == .charge }) else { return occurrence.date }
            return occurrence.members.map(\.date).min() ?? occurrence.date
        }
        for cycle in cycles {
            let months = cycle.months ?? 0
            let reach = (1...3).contains(months) ? max(tolerance(cycle), 8) : tolerance(cycle)
            for start in occurrences.indices.suffix(3) {
                var chain = [start], gaps = 0, singles = 0, loose = false
                while let current = chain.last {
                    func previous(_ steps: Int) -> (index: Int, off: Double)? {
                        let expected = advance(when(occurrences[current]), cycle, by: -steps)
                        return occurrences.indices.filter { $0 < current }
                            .map { ($0, abs(days(from: expected, to: when(occurrences[$0])))) }
                            .filter { $0.1 <= reach }.min { $0.1 < $1.1 }
                    }
                    if let one = previous(1) {
                        loose = loose || one.off > tolerance(cycle)
                        singles += 1
                        chain.append(one.index)
                        continue
                    }
                    guard months >= 1, gaps <= singles, let two = previous(2) else { break }
                    gaps += 1
                    loose = true
                    chain.append(two.index)
                }
                // A loose chain (8-day steps, missing periods) needs a mail stating its cycle. Missing
                // periods may then number up to the periods billed: a supply billed monthly in winter
                // and every other month in summer.
                let states = chain.contains { occurrences[$0].members.contains { $0.statedCycle == cycle } }
                guard chain.count >= 5, !loose || states, gaps <= max(1, singles), let first = chain.last else { continue }
                let span = occurrences.indices.filter { $0 >= first && $0 <= start }.count
                if Double(chain.count) / Double(span) >= 0.8 {
                    chains.append(Series(cycle: cycle, members: chain.reversed().map { occurrences[$0] }, gaps: gaps, partial: true))
                }
            }
        }
        }
        if let chain = chains.max(by: { ($0.members.count, $0.members.last!.date) < ($1.members.count, $1.members.last!.date) }) {
            return chain
        }
        return longCycleChain(occurrences)
    }

    /// A cycle of a year or more shows few intervals in a few years of mail. The longest
    /// chain of payments whose consecutive gaps each fit the cycle (335–396 days for yearly,
    /// the usual tolerance for longer cycles) and whose consecutive amounts are similar
    /// (a rise of up to 35% per step) carries the series when at most two other payments sit
    /// beside it, each unlike the chain in amount. A merchant paid often always holds some
    /// chain about a year apart, so beyond two strays the series must come from the rules above.
    private static func longCycleChain(_ occurrences: [Occurrence]) -> Series? {
        func fits(_ lhs: Date, _ rhs: Date, _ cycle: BillingCycle) -> Bool {
            if cycle == .yearly { return (335...396).contains(days(from: lhs, to: rhs)) }
            return abs(days(from: advance(lhs, cycle, by: 1), to: rhs)) <= tolerance(cycle)
        }
        var best = [(cycle: BillingCycle, members: [Int])]()
        for cycle in cycles where (cycle.months ?? 0) >= 12 {
            for start in occurrences.indices where occurrences[start].amount != nil {
                var chain = [start]
                while let next = occurrences.indices.filter({ $0 > chain.last! && occurrences[$0].amount != nil &&
                    fits(occurrences[chain.last!].date, occurrences[$0].date, cycle) && similar(occurrences[chain.last!], occurrences[$0]) })
                    .min(by: { abs(days(from: advance(occurrences[chain.last!].date, cycle, by: 1), to: occurrences[$0].date))
                        < abs(days(from: advance(occurrences[chain.last!].date, cycle, by: 1), to: occurrences[$1].date)) }) {
                    chain.append(next)
                }
                guard chain.count >= 2 else { continue }
                if best.isEmpty || chain.count > best[0].members.count { best = [(cycle, chain)] }
                else if chain.count == best[0].members.count, !best.contains(where: { $0.members == chain }) { best.append((cycle, chain)) }
            }
        }
        // Two different chains of the same length leave the cadence open.
        guard best.count == 1, let chain = best.first else { return nil }
        let members = chain.members.map { occurrences[$0] }
        let strays = occurrences.indices.filter { !chain.members.contains($0) }.map { occurrences[$0] }
        guard strays.count <= 2, strays.allSatisfy({ stray in stray.amount != nil && !members.contains { similar($0, stray) } }) else { return nil }
        return Series(cycle: chain.cycle, members: members, gaps: 0, partial: !strays.isEmpty)
    }

    /// Two payments look like one price: same currency, the larger at most 35% above the
    /// smaller (a yearly price rise). Unpriced payments do not argue against it.
    private static func similar(_ lhs: Occurrence, _ rhs: Occurrence) -> Bool {
        guard let left = lhs.amount, let right = rhs.amount else { return true }
        guard lhs.currency == rhs.currency, left > 0, right > 0 else { return false }
        return max(left, right) <= min(left, right) * Decimal(string: "1.35")!
    }

    // MARK: Classification

    private enum Outcome {
        case candidate(SubscriptionCandidate)
        case dismissed(DismissedMerchant.Reason, String)
    }

    private static func evaluate(_ contract: Contract, group: Group, id: String, asOf: Date) -> Outcome {
        let contact = contract.events + contract.aside
        let via = group.via.map { " (billed via \($0), merchant not named)" } ?? ""
        func dismiss(_ reason: DismissedMerchant.Reason, _ basis: String) -> Outcome { .dismissed(reason, basis + via + ".") }
        let billed = contract.events.filter { $0.kind == .charge || $0.kind == .upcomingCharge }
        // Account-wide payment mail that stopped before the per-product bills began.
        if let start = contract.superseded, let last = billed.map(\.date).max(), last < start {
            return dismiss(.ended, "\(count(billed.count).capitalizedFirst) bill\(billed.count == 1 ? "" : "s") covering several supplies on one account, the last on \(text(last)); the bills issued since \(text(start)) are judged per supply")
        }
        // Left over after a product split: notices with no amount, cycle or date are no payments.
        if contract.key == "residual", !billed.isEmpty, billed.allSatisfy({ $0.kind == .upcomingCharge && $0.amount == nil && $0.statedCycle == nil }) {
            let last = contact.map(\.date).max()!
            return dismiss(.noBillingEvidence, "Only notices without charges or recurring terms, the latest on \(text(last))")
        }

        // `.other` mail is contact only: it never supplies a cycle, a price or a date. Mail
        // about single orders is left aside: it never ends or troubles the subscription.
        let orders = asides(contract.events, group: group)
        let aside = orders.union(contract.aside.map(\.id))
        var events = contact.filter { $0.kind != .other && !aside.contains($0.id) }
        var all = occurrences(events, asOf: asOf)
        // A notice that a charge will happen, followed by a cancellation on or before its due
        // date, was never paid: only a charge, or a notice already due before the
        // cancellation, pays for a period.
        let stops = events.filter { $0.kind == .cancelled || $0.kind == .ended }
        let unpaid = all.filter { occurrence in
            occurrence.members.allSatisfy { $0.kind == .upcomingCharge } && stops.contains { stop in
                day(stop.date) <= day(occurrence.date) && occurrence.members.allSatisfy { day($0.date) <= day(stop.date) }
            }
        }
        all.removeAll { occurrence in unpaid.contains { $0.date == occurrence.date && $0.members.map(\.id) == occurrence.members.map(\.id) } }
        // Beside priced payments, a message that was read and states no amount is not a payment
        // (a notice for another product): it counts for no payment, interval or date. Unread
        // siblings (`inferred`) still mark the dates of a series.
        if all.filter({ $0.amount != nil }).count >= 2 {
            let silent = all.filter { $0.amount == nil && $0.members.allSatisfy { $0.certainty == .stated } }
            let ids = Set(silent.flatMap { $0.members.map(\.id) })
            all.removeAll { $0.members.contains { ids.contains($0.id) } }
            events.removeAll { ids.contains($0.id) }
        }
        applyRefunds(&all, events)
        let live = all.filter { !$0.refunded }
        if let last = all.last, last.refunded {
            let refund = events.last { $0.kind == .refund }
            return dismiss(.refunded, "The payment\(last.money.map { " of " + $0 } ?? "") on \(text(last.date)) was refunded\(refund.map { " on " + text($0.date) } ?? "") and nothing was charged after")
        }

        let terminal = events.last { $0.kind == .cancelled || $0.kind == .ended }
        let revived = terminal.map { end in live.contains { day($0.date) > day(end.date) } } ?? false
        var stated = events.last { $0.statedCycle != nil }?.statedCycle
        let failure = events.last { $0.kind == .paymentFailed }

        var terms = Terms(group: group, id: id, events: contact, via: via)
        terms.asOf = asOf
        terms.firstCharge = live.first?.date
        if contract.key.hasPrefix("product:~"),
           let subject = contract.events.last(where: { $0.kind == .charge || $0.kind == .upcomingCharge })?.subject {
            terms.subjectLabel = subjectText(subject)
        }
        terms.aside = aside
        if !orders.isEmpty {
            terms.asideClause = "; \(count(orders.count)) cancellation or failed-payment mail\(orders.count == 1 ? "" : "s") about single orders left aside"
        }
        let siblingBills = contract.aside.filter { $0.kind == .charge || $0.kind == .upcomingCharge }
        if !siblingBills.isEmpty {
            let name = siblingBills.compactMap(\.product).last { !blank($0) }.map { " for " + $0.lowercased() } ?? ""
            let priced = siblingBills.filter { $0.certainty == .stated && $0.amount != nil }
            let currency = priced.last?.currency
            let amounts = priced.filter { $0.currency == currency }.compactMap(\.amount)
            let spread: String
            if amounts.count >= 2, let currency,
               let low = amounts.min().flatMap({ format($0, currency) }),
               let high = amounts.max().flatMap({ format($0, currency) }) {
                spread = " (\(low.dropLast(currency.count + 1))–\(high))"
            } else {
                spread = ""
            }
            terms.asideClause += "; \(count(siblingBills.count)) bill\(siblingBills.count == 1 ? "" : "s")\(name) on the same account, issued at irregular intervals\(spread), are listed with it but not in its price"
        }
        // A cancellation ends a subscription only if nothing billing-related follows it (after
        // its stated access end, when there is one). A later charge, notice, start or price
        // change means it runs again or the cancellation mail was wrong: active. Without a
        // charge among them it is for review and the basis names both mails.
        if let end = terminal, end.kind == .cancelled {
            let threshold = max(end.date, end.accessEnds ?? end.date)
            let after = events.filter { [.charge, .upcomingCharge, .started, .priceChange].contains($0.kind) && days(from: threshold, to: $0.date) > 0 }
            // A charge after it means payments resumed: judged as if the cancellation mail were
            // not there (the revived path), with no review cap and no clause.
            if !after.contains(where: { $0.kind == .charge }), let later = after.last {
                let what = switch later.kind {
                case .charge: "payment"
                case .upcomingCharge: "billing notice"
                case .started: "sign-up mail"
                default: "price change notice"
                }
                terms.contradiction = "; a cancellation mail of \(text(end.date)) is contradicted by the \(what) of \(text(later.date))"
            }
        }
        if let end = terminal, !revived, terms.contradiction == nil {
            terms.status = .cancelledWithAccess
            let series = detectSeries(live)
            // Cancelling stops renewal; without a stated end, access runs to the end of the paid period.
            let explicit = end.kind == .cancelled
                ? end.accessEnds ?? events.last(where: { $0.kind == .cancelled && $0.accessEnds != nil })?.accessEnds : nil
            let current = currentTerms(live, series: series, stated: stated, horizon: explicit)
            let cycle = current.cycle
            let paidThrough = end.kind == .cancelled && explicit == nil
                ? live.last.flatMap { last in cycle.map { advance(last.date, $0, by: 1) } } : nil
            if let access = explicit ?? paidThrough, access > asOf,
               !live.isEmpty || events.contains(where: { [.started, .upcomingCharge].contains($0.kind) }) {
                if !current.members.isEmpty { terms.adopt(current.members, cycle: cycle) }
                terms.accessEnds = access
                terms.confidence = terms.price == nil || terms.priceVaries ? .review : .likely
                terms.basis = explicit != nil
                    ? "Cancelled on \(text(end.date)) with access until \(text(access))" + terms.lastPaymentClause
                    : "Cancelled on \(text(end.date)) with no end date stated; access until \(text(access)) is derived from the \(terms.cycle!.displayName.lowercased()) \(noun(terms.members))\(terms.amountClause) on \(text(terms.lastCharge!))"
                return .candidate(terms.candidate)
            }
            // An unsettled notice's due date is never called a payment.
            let paid = live.last.map { $0.members.contains { $0.kind == .charge } } ?? false
            let lastPayment = live.last.map { paid ? "; the last payment was on \(text($0.date))" : "; the last billing notice was due on \(text($0.date))" } ?? ""
            if end.kind == .cancelled {
                let access = if let explicit { explicit > asOf ? ", access ends on \(text(explicit)), and no payment was found" : ", access ended on \(text(explicit))" }
                    else if let paidThrough { ", and the period \(paid ? "paid" : "billed") on \(text(live.last!.date)) ended on \(text(paidThrough))" }
                    else { "" }
                let notice = unpaid.last.map { occurrence in
                    "; no payment was found for the charge\(occurrence.money.map { " of " + $0 } ?? "") announced for \(text(occurrence.date))"
                } ?? ""
                return dismiss(.ended, "Cancelled on \(text(end.date))\(access)\(access.contains("period ") ? "" : lastPayment)\(live.isEmpty ? notice : "")")
            }
            return dismiss(.ended, "The plan ended or expired on \(text(end.date))\(lastPayment)")
        }

        guard !live.isEmpty else {
            return noPayments(events, contact: contact, terms: &terms, stated: stated, failure: failure, asOf: asOf, dismiss: dismiss)
        }

        // After a cancellation, payments that do not continue the old schedule start a new
        // one; the old cycle then stands in for a stated one.
        var pool = live

        if revived, let end = terminal, bestFit(live.map(\.date)) == nil {
            let before = live.filter { day($0.date) <= day(end.date) }
            pool = live.filter { day($0.date) > day(end.date) }
            stated = stated ?? detectSeries(before)?.cycle
        }
        let latest = pool.last!

        // Cadence. Repeated observed intervals beat a stated cycle; a single interval does not.
        var series = detectSeries(pool)
        // Two billing events whose one interval is off the cycle the mail states are no series:
        // a payment off a yearly renewal's schedule is another purchase, left aside.
        if let found = series, found.members.count == 2, let stated, found.cycle != stated,
           !(1...2).contains(where: { abs(days(from: advance(found.members[0].date, stated, by: $0), to: found.members[1].date)) <= tolerance(stated) }) {
            series = nil
        }
        // A notice a charge settled was due for that charge: its date says nothing about the next one.
        let settled = Set(live.filter { $0.members.contains { $0.kind == .charge } }
            .flatMap { $0.members.filter { $0.kind == .upcomingCharge }.map(\.id) })
        let nextAfterLast = events.filter { $0.date >= latest.date.addingTimeInterval(-86_400) && !settled.contains($0.id) }
            .compactMap(\.nextChargeDate).filter { $0 > latest.date }.max()
        // A stray fee (a replacement card) must not stand in for a membership agreed without receipts.
        if series == nil, pool.count <= 2,
           let agreement = events.last(where: { $0.kind == .started && ($0.statedCycle != nil || $0.amount != nil) }),
           pool.allSatisfy({ !belongs($0, to: agreement, group: group) }) {
            return noPayments(events, contact: contact, terms: &terms, stated: stated, failure: failure, asOf: asOf, asides: pool.count, dismiss: dismiss)
        }
        let current = series.map { currentTerms(pool, series: $0, stated: stated, horizon: nil) }
        if let series, let current, current.switched, let cycle = current.cycle {
            // The latest payment moved the contract to another cycle: its terms are the current ones.
            terms.adopt(current.members, cycle: cycle)
            terms.confidence = .likely
            let before = series.members.count
            terms.basis = "One \(phrase(cycle, 1, noun: noun(current.members)))\(terms.amountClause) on \(text(latest.date)), after \(count(before)) \(phrase(series.cycle, before, noun: noun(series.members)))"
        } else if let series {
            let observed = series.members.count >= 3 || stated == nil
            terms.adopt(series.members, cycle: observed ? series.cycle : stated!)
            let yearlyOrLonger = (terms.cycle?.months ?? 0) >= 12
            if series.members.count >= (yearlyOrLonger ? 3 : 4) && observed {
                terms.confidence = .confirmed
            } else if series.members.count >= 3 || stated != nil || nextAfterLast != nil {
                terms.confidence = .likely
            } else if yearlyOrLonger {
                terms.confidence = .review
            } else {
                return dismiss(.oneOff, "\(count(2).capitalizedFirst) payments \(spacing(series.cycle)) apart, the last on \(text(series.members.last!.date)), are not yet enough to confirm a subscription")
            }
            if series.gaps > 0 || series.partial { terms.confidence = min(terms.confidence, .likely) }
            let extras = pool.count - series.members.count
            terms.basis = "\(count(series.members.count).capitalizedFirst) \(phrase(terms.cycle!, series.members.count, noun: noun(series.members)))\(terms.stepClause ?? terms.amountClause), the last on \(text(series.members.last!.date))"
                + (extras > 0 ? " (\(count(extras)) other payment\(extras == 1 ? "" : "s") to this merchant left aside)" : "")
        } else if let purchase = onePurchase(pool, events: events, group: group, signal: stated != nil || nextAfterLast != nil) {
            return dismiss(.oneOff, purchase)
        } else if pool.count == 2, stated == nil, nextAfterLast == nil, let fit = bestFit(pool.map(\.date)),
                  let first = pool[0].money, let second = pool[1].money {
            return dismiss(.usage, "Two payments \(spacing(fit.cycle)) apart at very different amounts (\(first) and \(second)), the last on \(text(latest.date))")
        } else if pool.count >= 3 || (pool.count == 2 && stated == nil && nextAfterLast == nil) {
            let amounts = Set(pool.compactMap(\.amount)).count
            return dismiss(.usage, "\(count(pool.count).capitalizedFirst) payments at irregular intervals\(amounts > 1 ? " with different amounts" : ""), the last on \(text(latest.date))")
        } else if pool.count == 1, latest.amount == nil, nextAfterLast == nil,
                  !events.contains(where: { [.started, .upcomingCharge, .priceChange, .cancelled].contains($0.kind) }) {
            // Nothing beside a stated cycle on one unpriced payment: nothing for the user to add.
            return dismiss(.oneOff, "A single payment on \(text(latest.date)) with no amount stated\(stated.map { " and only a stated \($0.displayName.lowercased()) cycle" } ?? "")")
        } else {
            let cycle = stated ?? nextAfterLast.flatMap { cycleBetween(latest.date, $0) }
            guard let cycle else {
                let mandate = events.contains { $0.kind == .authorization } ? " after a payment authorization" : ""
                return dismiss(.oneOff, "A single payment\(latest.money.map { " of " + $0 } ?? "") on \(text(latest.date))\(mandate) with no recurring terms")
            }
            terms.adopt([latest], cycle: cycle)
            terms.confidence = .likely
            let extras = pool.count - 1
            let aside = extras > 0 ? " (\(count(extras)) other payment\(extras == 1 ? "" : "s") to this merchant left aside)" : ""
            if latest.members.contains(where: { $0.kind == .charge }), let notice = latest.members.first(where: { $0.kind == .upcomingCharge }) {
                // A renewal notice settled by its payment.
                terms.basis = "One \(cycle.displayName.lowercased()) renewal\(terms.amountClause) paid on \(text(latest.date)), announced on \(text(notice.date))\(aside)"
            } else {
                terms.basis = "One \(noun([latest]))\(terms.amountClause) on \(text(latest.date)) with \(stated != nil ? "a stated \(cycle.displayName.lowercased()) cycle" : "the next charge due on \(text(nextAfterLast!))")\(aside)"
            }
        }

        // Price checks. A bill of varying amounts on a regular cadence of four or more, whose
        // mails state that cycle, is a variable recurring bill: confidence stays (at most likely).
        let statedVariable = terms.priceVaries && terms.members.count >= 4
            && terms.members.contains { $0.members.contains { $0.statedCycle == terms.cycle } }
        if statedVariable { terms.confidence = min(terms.confidence, .likely) }
        else if terms.priceVaries || terms.mixedCurrency || terms.price == nil { terms.confidence = .review }

        // Recency.
        let cycle = terms.cycle!
        let last = terms.lastCharge!
        let futureNext = events.filter { $0.date >= last.addingTimeInterval(-86_400) && !settled.contains($0.id) }.compactMap(\.nextChargeDate)
            .filter { $0 > last }.max()
        let today = calendar.startOfDay(for: asOf)
        if let futureNext, futureNext >= today {
            terms.nextCharge = futureNext
        } else {
            // The period runs from the due date of the notices the latest payment settled (within
            // the settlement window), not from the day it happened to be paid.
            let due = terms.members.last?.members.filter { $0.kind == .upcomingCharge && settled.contains($0.id) }
                .compactMap(\.nextChargeDate).max()
            let expected = futureNext ?? advance(due ?? last, cycle, by: 1)
            let overdue = days(from: expected, to: asOf)
            if overdue <= 0 {
                terms.nextCharge = expected
            } else if overdue > lapse(cycle) {
                // Silence ends a series only where receipts had been a habit; some merchants
                // mail one receipt and then debit quietly. Such a series stays for review
                // while the merchant's last mail is within 13 months (a cycle plus lapse for longer cycles).
                let window = (cycle.months ?? 0) >= 12 ? nominalDays(cycle) + lapse(cycle) : 396
                let lastMail = events.map(\.date).max()!
                if terms.members.count >= 3 || days(from: lastMail, to: asOf) > window {
                    return dismiss(.ended, terms.basis + "; nothing since the payment expected around \(text(expected))")
                }
                terms.confidence = .review
                let mails = terms.members.count == 1 ? "Only one \(noun(terms.members)) mail\(terms.amountClause) was found, on \(text(last)),"
                    : "Only two \(noun(terms.members)) mails\(terms.amountClause) were found, the last on \(text(last)),"
                terms.basis = mails + " with a \(cycle.displayName.lowercased()) cycle; later payments may not be mailed, so confirm it is still active"
            } else if overdue > grace(cycle) {
                terms.confidence = SubscriptionCandidate.Confidence(rawValue: max(0, terms.confidence.rawValue - 1))!
                terms.basis += ", but the payment expected around \(text(expected)) was not seen"
            }
        }
        if let failure,
           day(failure.date) > day(last) || (day(failure.date) == day(last) && failure.date >= last),
           days(from: failure.date, to: asOf) <= max(lapse(cycle), 45) {
            terms.status = .paymentProblem
            terms.nextCharge = nil
            terms.basis += "; a payment failed on \(text(failure.date))"
        }
        if terms.mixedCurrency { terms.basis += "; the payments use different currencies" }
        return .candidate(terms.candidate)
    }

    /// Contracts with no billing occurrence: trials, announced charges, failed payments,
    /// direct debits that never mail a receipt, and plain notices.
    private static func noPayments(
        _ events: [MailEvidence], contact: [MailEvidence], terms: inout Terms, stated: BillingCycle?, failure: MailEvidence?, asOf: Date,
        asides: Int = 0, dismiss: (DismissedMerchant.Reason, String) -> Outcome
    ) -> Outcome {
        let futureNext = events.compactMap(\.nextChargeDate).filter { $0 > asOf }.max()
        let started = events.last { $0.kind == .started }
        let priced = events.last { $0.certainty == .stated && $0.amount != nil && $0.currency != nil &&
            [.started, .upcomingCharge, .priceChange].contains($0.kind) && !isIntroductory($0) }
        // Any mail from the merchant, a stray payment or a newsletter included, is contact.
        let lastContact = contact.map(\.date).max()!
        terms.cycle = stated
        terms.setPrice(priced, from: priced?.nextChargeDate ?? priced?.date)
        if let started, let futureNext {
            terms.status = .trial
            terms.nextCharge = futureNext
            terms.confidence = stated != nil && terms.price != nil ? .likely : .review
            terms.basis = "A trial started on \(text(started.date)); the first charge is due on \(text(futureNext))"
            return .candidate(terms.candidate)
        }
        if let futureNext, let notice = events.last(where: { [.upcomingCharge, .priceChange].contains($0.kind) }) {
            terms.nextCharge = futureNext
            terms.confidence = stated != nil && terms.price != nil ? .likely : .review
            terms.basis = "A charge\(terms.amountClause) is announced for \(text(futureNext)) in a notice of \(text(notice.date)), but no payment mails were found"
            return .candidate(terms.candidate)
        }
        // A failed payment is a subscription problem only with a contract to attach it to.
        if let failure, days(from: failure.date, to: asOf) <= 45, started != nil || stated != nil {
            terms.status = .paymentProblem
            terms.confidence = .review
            terms.basis = "A payment failed on \(text(failure.date)) and no successful payment mails were found"
            return .candidate(terms.candidate)
        }
        let agreement = events.last { ($0.kind == .started && ($0.statedCycle != nil || $0.amount != nil)) || ($0.kind == .priceChange && $0.amount != nil) }
        if let start = agreement {
            // A direct debit can run for years without a receipt. It stays while the merchant
            // keeps writing; with no contact for two cycles (at least 13 months) it is dropped.
            let stale = max(2 * nominalDays(stated ?? .monthly), 396)
            let what = start.kind == .started ? "A contract\(terms.amountClause) started on \(text(start.date))"
                : "A price change\(terms.amountClause.isEmpty ? "" : " to" + terms.amountClause.dropFirst(3)) was announced on \(text(start.date))"
            if days(from: lastContact, to: asOf) > stale {
                if asides > 0 {
                    return dismiss(.noBillingEvidence, "\(what), but no payment mails for it were found and nothing from the merchant since \(text(lastContact)) (\(count(asides)) unrelated payment\(asides == 1 ? "" : "s") left aside)")
                }
                return dismiss(.noBillingEvidence, "\(what), but there are no payment mails and nothing from the merchant since \(text(lastContact))")
            }
            terms.confidence = .review
            if start.kind == .started, let cycle = stated {
                var next = advance(start.date, cycle, by: 1)
                var steps = 1
                while next < calendar.startOfDay(for: asOf) && steps < 1_000 { steps += 1; next = advance(start.date, cycle, by: steps) }
                terms.nextCharge = next
            }
            let aside = asides == 0 ? "" : " (\(count(asides)) unrelated payment\(asides == 1 ? "" : "s") left aside)"
            let still = day(lastContact) > day(start.date) ? ", the merchant was still in contact on \(text(lastContact))," : ","
            let debit = days(from: start.date, to: asOf) > nominalDays(stated ?? .monthly) + grace(stated ?? .monthly)
                ? "; it may be billed by direct debit without receipts" : ""
            let unknown = terms.price != nil ? ""
                : events.contains(where: { $0.amount != nil && isIntroductory($0) }) ? "; the price is unknown (only an introductory price was stated)"
                : "; the price is unknown"
            terms.basis = "\(what)\(still) but no payment mails\(asides == 0 ? "" : " for it") were found\(aside)\(debit)\(unknown); confirm it is still active"
            return .candidate(terms.candidate)
        }
        // A start is a contract by definition: under 13 months old it is offered for review
        // even with no terms; older, with nothing after it, it is dropped below.
        if let started, days(from: started.date, to: asOf) <= 396 {
            terms.confidence = .review
            let unknown = terms.price == nil ? (stated == nil ? "the price and billing interval are unknown" : "the price is unknown")
                : "the billing interval is unknown"
            let still = day(lastContact) > day(started.date) ? ", the merchant was still in contact on \(text(lastContact))" : ""
            terms.basis = "A contract started on \(text(started.date))\(still); \(unknown); confirm it is still active"
            return .candidate(terms.candidate)
        }
        if let mandate = events.last(where: { $0.kind == .authorization }) {
            return dismiss(.noBillingEvidence, "A payment authorization was set up on \(text(mandate.date)), but no charge followed")
        }
        if let failure {
            return dismiss(.noBillingEvidence, "A payment failed on \(text(failure.date)), but no charge, contract or billing cycle with this merchant was found")
        }
        return dismiss(.noBillingEvidence, "Only notices without charges or recurring terms, the latest on \(text(lastContact))")
    }

    /// Payments that all fall within 10 days, with no series among them, are one purchase
    /// however many mails describe it. A stated cycle or next date makes it recurring only
    /// when it sits on a priced charge (a next date only for a period of a month or more, not
    /// a payment deadline) and nothing in the window contradicts it: a charge or authorisation
    /// of another amount, or a sibling whose product shares no word with it. Returns the
    /// dismissal basis, or nil when the rule does not apply or the purchase may recur.
    private static func onePurchase(_ pool: [Occurrence], events: [MailEvidence], group: Group, signal: Bool) -> String? {
        guard let first = pool.first?.date, let last = pool.last?.date, days(from: first, to: last) <= 10,
              signal || pool.count >= 2,
              pool.allSatisfy({ $0.members.contains { $0.kind == .charge } }) else { return nil }
        let window = events.filter { days(from: first, to: $0.date) >= -1 && days(from: last, to: $0.date) <= 1 }
        let charges = window.filter { $0.kind == .charge }
        // A notice the charge settles lends it its amount and stated cycle.
        let anchor = pool.last { occurrence in
            guard occurrence.amount != nil, let charge = occurrence.members.last(where: { $0.kind == .charge }) else { return false }
            if occurrence.members.contains(where: { $0.statedCycle != nil }) { return true }
            guard let next = charge.nextChargeDate, let cycle = cycleBetween(charge.date, next) else { return false }
            return (cycle.months ?? 0) >= 1
        }.map { occurrence in
            (amount: occurrence.amount, currency: occurrence.currency,
             product: occurrence.members.first { $0.kind == .charge && $0.product != nil }?.product ?? occurrence.members.compactMap(\.product).first)
        }
        if let anchor {
            // Amountless restatements of the same payment are not contradictions. What
            // contradicts recurrence: a charge or authorisation of another amount in the window,
            // or a sibling whose product shares no word with the priced charge's product.
            let otherAmount = window.contains { item in
                [.charge, .authorization].contains(item.kind) && item.amount != nil &&
                    (item.amount != anchor.amount || (item.currency != nil && item.currency != anchor.currency))
            }
            let own = Set(MerchantResolver.words(anchor.product ?? ""))
            let otherProduct = !own.isEmpty && charges.contains { item in
                let words = Set(MerchantResolver.words(item.product ?? ""))
                return !words.isEmpty && words.isDisjoint(with: own)
            }
            if !otherAmount && !otherProduct { return nil }
        }
        let mails = window.filter { [.charge, .upcomingCharge, .authorization].contains($0.kind) }.count
        let money = pool.compactMap(\.money)
        let what = mails <= 1 ? "A single payment" : "\(count(mails).capitalizedFirst) mails"
        let span = days(from: first, to: last) < 1 ? "on \(text(first))" : "between \(text(first)) and \(text(last))"
        let priced = money.isEmpty ? " with no amount stated" : " (\(money.joined(separator: ", ")))"
        return "\(what) \(span)\(priced) describe\(mails <= 1 ? "s" : "") one purchase, and nothing repeats on a cadence"
    }

    /// The terms in force. The latest payment's own cycle (stated, else implied by the span to
    /// `horizon` or to its stated next charge) wins over the pattern of the earlier payments
    /// when it differs from it and the latest payment is not simply the next one of the
    /// pattern at the same price, and not a payment that continues a series with two or
    /// more consistent intervals; the price is then the latest payment's.
    private static func currentTerms(_ live: [Occurrence], series: Series?, stated: BillingCycle?, horizon: Date?)
        -> (members: [Occurrence], cycle: BillingCycle?, switched: Bool) {
        guard let latest = live.last else { return ([], stated, false) }
        // A notice the payment settled was due for this payment: its due date implies no cycle.
        let paid = latest.members.contains { $0.kind == .charge }
        let dated = latest.members.filter { !(paid && $0.kind == .upcomingCharge) }
        let own = latest.members.compactMap(\.statedCycle).last
            ?? (horizon ?? dated.compactMap(\.nextChargeDate).filter { $0 > latest.date }.max()).flatMap { cycleBetween(latest.date, $0) }
        guard let series else { return ([latest], own ?? stated, false) }
        let patterned = series.members.count >= 3 ? series.cycle : stated ?? series.cycle
        let ids = Set(latest.members.map(\.id))
        let inSeries = series.members.last.map { $0.members.contains { ids.contains($0.id) } } ?? false
        // Two or more consistent intervals outweigh a cycle the latest payment states.
        if let own, own != patterned, !(inSeries && series.members.count >= 3) {
            let earlier = series.members.dropLast(inSeries ? 1 : 0).last { $0.amount != nil }
            let samePlan = inSeries && earlier != nil && earlier?.amount == latest.amount && earlier?.currency == latest.currency
            if !samePlan { return ([latest], own, true) }
        }
        return (series.members, patterned, false)
    }

    private static func belongs(_ occurrence: Occurrence, to agreement: MailEvidence, group: Group) -> Bool {
        let terms = Set(productWords(agreement.product, group))
        return occurrence.members.contains { member in
            member.statedCycle != nil || !terms.isDisjoint(with: productWords(member.product, group)) ||
                (member.amount != nil && member.amount == agreement.amount && !isIntroductory(agreement))
        }
    }

    /// Payments, or billing notices when no payment mail backs the series.
    private static func noun(_ occurrences: [Occurrence]) -> String {
        occurrences.contains { $0.members.contains { $0.kind == .charge } } ? "payment" : "billing notice"
    }

    private static func isIntroductory(_ item: MailEvidence) -> Bool {
        if item.isIntroductoryAmount { return true }
        let text = (item.excerpt + " " + item.subject).lowercased()
        return ["introductory", "intro price", "intro offer", "promotional", "promo price", "for the first",
                "first month", "first year", "first 3 months", "first three months", "special offer"].contains { text.contains($0) }
    }

    /// What a candidate is built from, filled in as the evaluation goes.
    private struct Terms {
        let group: Group
        let id: String
        let events: [MailEvidence]
        let via: String
        var status = SubscriptionCandidate.Status.active
        var confidence = SubscriptionCandidate.Confidence.review
        var cycle: BillingCycle?
        var members = [Occurrence]()
        var price: Decimal?
        var currency: String?
        var priceVaries = false
        var mixedCurrency = false
        var timeline = [PriceChange]()
        var nextCharge: Date?
        var accessEnds: Date?
        var basis = ""
        /// Set when billing mail follows a cancellation: the candidate is for review and says so.
        var contradiction: String?
        /// Names the lifecycle mail about single orders that was left aside.
        var asideClause = ""
        /// The contract's earliest billing event, and when the ledger judged it.
        var firstCharge: Date?
        var asOf = Date.distantFuture
        /// A product label for a series identified by its subject alone.
        var subjectLabel: String?
        var aside = Set<String>()

        init(group: Group, id: String, events: [MailEvidence], via: String) {
            self.group = group
            self.id = id
            self.events = events
            self.via = via
        }

        var lastCharge: Date? { members.last?.date }

        /// The lowest and highest stated amounts in the price's currency, for a varying bill.
        var range: (low: Decimal, high: Decimal)?

        var amountClause: String {
            guard let price, let currency else { return "" }
            guard priceVaries else { return " of \(format(price, currency)!)" }
            let spread = range.map { " \(format($0.low, currency)!.dropLast(currency.count + 1))–\(format($0.high, currency)!)," } ?? ""
            return " of varying amounts,\(spread) the latest \(format(price, currency)!)"
        }

        /// " , 109.80 EUR since 29 Aug 2026 (21.96 EUR before)" for a fixed price that stepped.
        var stepClause: String? {
            guard !priceVaries, !mixedCurrency, timeline.count >= 2, let currency else { return nil }
            let now = timeline[timeline.count - 1], before = timeline[timeline.count - 2]
            let date = now.effectiveFrom.startOfDay(in: calendar)
            let since = lastCharge.map { date <= $0 } ?? true ? "since" : "from"
            return ", \(format(now.price, currency)!) \(since) \(text(date)) (\(format(before.price, before.currency)!) before)"
        }

        var lastPaymentClause: String {
            lastCharge.map { date in
                SubscriptionLedger.noun(members) == "payment" ? "; the last payment\(amountClause) was on \(text(date))"
                    : "; the last billing notice\(amountClause) was due on \(text(date))"
            } ?? ""
        }

        mutating func setPrice(_ item: MailEvidence?, from date: Date?) {
            guard let item, let amount = item.amount, let currency = item.currency, let date else { return }
            price = amount
            self.currency = currency
            timeline = [PriceChange(effectiveFrom: day(date), price: amount, currency: currency)]
        }

        /// Prices the series from stated amounts. Amounts within 2.5% of the one before are
        /// one price level (a fixed fee converted or rounded differently each time).
        /// `priceVaries` means a metered bill: at least three levels, more than one level per
        /// two payments, and not a step pattern. A step pattern (a plan change, a price
        /// rise) is a series whose latest two payments agree and that holds at most three
        /// levels: it has a fixed price, the latest, with each level a dated rate in the
        /// timeline. A later notice of a new price wins.
        mutating func adopt(_ series: [Occurrence], cycle: BillingCycle?) {
            members = series
            self.cycle = cycle
            let priced = series.compactMap(\.priced)
            guard let latest = priced.last, let amount = latest.amount, let code = latest.currency else { return }
            mixedCurrency = Set(priced.compactMap(\.currency)).count > 1
            let amounts = priced.filter { $0.currency == code }.compactMap(\.amount)
            func levels(_ same: (Decimal, Decimal) -> Bool) -> Int {
                zip(amounts, amounts.dropFirst()).filter { !same($0, $1) }.count + 1
            }
            let exact = levels(==), near = levels(SubscriptionLedger.near)
            let lastTwo = Array(amounts.suffix(2))
            // A step pattern moves one way (a rise, an upgrade, a discount ending); up then down is a bill that varies.
            var moves = [Bool]()
            for (lhs, rhs) in zip(amounts, amounts.dropFirst()) where !SubscriptionLedger.near(lhs, rhs) { moves.append(rhs > lhs) }
            let oneWay = Set(moves).count <= 1
            // A price that has held for the latest three stated periods is fixed, whatever came before;
            // a bill issued but not yet due counts as the latest period.
            let pending = series.last.map { last in
                events.filter { [.upcomingCharge, .priceChange].contains($0.kind) && $0.certainty == .stated && $0.date > last.date && $0.currency == code }
                    .compactMap(\.amount)
            } ?? []
            let stated = amounts + pending
            let held = stated.count >= 3 && stated.suffix(3).allSatisfy { SubscriptionLedger.near($0, stated.last!) }
            let stepped = held || oneWay && lastTwo.count == 2 && ((lastTwo[0] == lastTwo[1] && exact <= 3) || (SubscriptionLedger.near(lastTwo[0], lastTwo[1]) && near <= 3))
            // A bill of a year or more is a price set per period, never a metered one.
            let longCycle = (cycle?.months ?? 0) >= 12
            priceVaries = !stepped && !longCycle && near >= 3 && near * 2 > amounts.count
            range = amounts.min().map { ($0, amounts.max()!) }
            // Dated rates: exact runs, or price levels when exact amounts wander within a level.
            let byLevel = !priceVaries && exact > 3
            var runs = [(date: Date, amount: Decimal, currency: String)]()
            for (occurrence, item) in zip(series.filter { $0.priced != nil }, priced) {
                if let run = runs.last, run.currency == item.currency,
                   byLevel ? SubscriptionLedger.near(run.amount, item.amount!) : run.amount == item.amount {
                    runs[runs.count - 1].amount = item.amount!
                    continue
                }
                runs.append((occurrence.date, item.amount!, item.currency!))
            }
            price = amount
            currency = code
            timeline = (priceVaries ? Array(runs.suffix(1)) : runs).map {
                PriceChange(effectiveFrom: day($0.date), price: $0.amount, currency: $0.currency)
            }
            // A later notice (a price change, or a bill issued but not yet due) is the current amount.
            guard let last = series.last?.date else { return }
            let notice = events.last { [.priceChange, .upcomingCharge].contains($0.kind) && $0.certainty == .stated &&
                $0.date > last && $0.currency == code && $0.amount != nil && $0.amount != amount }
            if let notice, let newPrice = notice.amount {
                price = newPrice
                let change = PriceChange(effectiveFrom: day(notice.nextChargeDate ?? notice.date), price: newPrice, currency: code)
                timeline = priceVaries ? [change] : timeline + [change]
            }
        }

        var candidate: SubscriptionCandidate {
            // Without a charge, a candidate resting on at most one priced mail (one notice, one
            // start, one price change) is a lead to review, whatever amountless notices or
            // contacts sit beside it.
            let substantive = events.filter { $0.kind != .other && !aside.contains($0.id) }
            let priced = Set(substantive.filter { $0.amount != nil && $0.certainty == .stated }.map(\.messageID))
            let thin = !substantive.contains { $0.kind == .charge } && priced.count <= 1
            // One billing event needs corroboration before it is more than a lead: a second event
            // on the cadence, a start, cancellation or price change, a notice for a later period,
            // or a store channel that only bills subscriptions.
            let billed = Set(members.flatMap(\.members).map(\.id))
            let corroborated = members.count >= 2
                || substantive.contains { [.started, .cancelled, .priceChange].contains($0.kind) }
                || substantive.contains { $0.kind == .upcomingCharge && !billed.contains($0.id) && ($0.nextChargeDate ?? $0.date) > (lastCharge ?? .distantPast) }
                || members.flatMap(\.members).contains { [.googlePlay, .appStore].contains($0.channel) }
            let confidence = thin || (members.count == 1 && !corroborated) || contradiction != nil ? .review : self.confidence
            let source = members.isEmpty ? substantive : members.flatMap(\.members).sorted { ($0.date, $0.id) < ($1.date, $1.id) }
            let product = source.compactMap(\.product).last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? subjectLabel
            let method = (members.flatMap(\.members) + events).last { $0.paymentMethod != nil }?.paymentMethod
            return SubscriptionCandidate(
                id: id, merchant: group.merchant, product: product, status: status, confidence: confidence,
                price: price, currency: price == nil ? nil : currency, cycle: cycle, priceVaries: priceVaries,
                lastCharge: lastCharge, nextCharge: status == .cancelledWithAccess ? nil : nextCharge,
                accessEnds: accessEnds, paymentMethod: method, priceTimeline: price == nil ? [] : timeline,
                basis: basis + (contradiction ?? "") + asideClause + via + ".", evidence: newestFirst(events),
                firstCharge: members.isEmpty ? nil : firstCharge, trackingAnchor: tracking?.date, anchorFromPurchaseMail: tracking?.purchase ?? false)
        }

        /// The first payment the editor may track from. Never for a varying price (the app would
        /// count every past payment at the latest amount). Otherwise the earliest payment of the
        /// contract's series whose schedule in the app lands within `anchorAgreement` days of the
        /// reference date: the next charge, or without one the latest payment. A billing day that
        /// moved starts it at the first payment on the new day; one wandering due date does not.
        var tracking: (date: Date, purchase: Bool)? {
            guard !priceVaries, status != .trial, let cycle, let latest = members.last else { return nil }
            let reference = nextCharge ?? latest.date
            let window = reference.addingTimeInterval(-SubscriptionLedger.anchorAgreement * 86_400)
            func agrees(_ anchor: Date) -> Bool {
                let scheduled = RenewalSchedule.nextPayment(anchor: anchor, cycle: cycle, today: window, calendar: calendar)
                return abs(SubscriptionLedger.days(from: scheduled, to: reference)) <= SubscriptionLedger.anchorAgreement
            }
            guard let first = members.first(where: { agrees($0.date) }) else { return nil }
            return (first.date, first.members.contains { $0.kind == .charge && $0.certainty == .stated })
        }
    }

    // MARK: Calendar and text

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private static func day(_ date: Date) -> BillingDay { BillingDay(date, calendar: calendar) }

    private static func days(from start: Date, to end: Date) -> Double {
        (calendar.startOfDay(for: end).timeIntervalSince(calendar.startOfDay(for: start)) / 86_400).rounded()
    }

    private static func advance(_ date: Date, _ cycle: BillingCycle, by steps: Int) -> Date {
        switch cycle {
        case .weekly: calendar.date(byAdding: .day, value: 7 * steps, to: date)!
        case .everyFourWeeks: calendar.date(byAdding: .day, value: 28 * steps, to: date)!
        default: calendar.date(byAdding: .month, value: (cycle.months ?? 1) * steps, to: date)!
        }
    }

    private static func nominalDays(_ cycle: BillingCycle) -> Double {
        switch cycle {
        case .weekly: 7
        case .everyFourWeeks: 28
        default: Double(cycle.months ?? 1) * 30.44
        }
    }

    /// How far one payment may land from its expected day and still belong to the series.
    private static func tolerance(_ cycle: BillingCycle) -> Double {
        switch cycle {
        case .weekly: 1
        case .everyFourWeeks: 2
        default:
            switch cycle.months ?? 1 {
            case ...1: 5
            case ...2: 7
            case ...3: 10
            case ...6: 15
            case ...12: 20
            default: 30
            }
        }
    }

    /// Two amounts within 2.5% of the larger: one price level.
    private static func near(_ lhs: Decimal, _ rhs: Decimal) -> Bool {
        abs(lhs - rhs) <= max(abs(lhs), abs(rhs)) * Decimal(string: "0.025")!
    }

    private static func grace(_ cycle: BillingCycle) -> Double { max(3, min((0.2 * nominalDays(cycle)).rounded(), 21)) }

    private static func lapse(_ cycle: BillingCycle) -> Double {
        let length = nominalDays(cycle)
        return length <= 92 ? (length + grace(cycle)).rounded() : max((0.25 * length).rounded(), 60)
    }

    /// The cycle a stated next charge date implies after a payment, if it fits one.
    private static func cycleBetween(_ paid: Date, _ next: Date) -> BillingCycle? {
        cycles.first { abs(days(from: advance(paid, $0, by: 1), to: next)) <= tolerance($0) }
    }

    private static func normalized(_ reference: String?) -> String? {
        guard let value = reference?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !value.isEmpty else { return nil }
        return value
    }

    private static func newestFirst(_ evidence: [MailEvidence]) -> [MailEvidence] {
        evidence.sorted { $0.date != $1.date ? $0.date > $1.date : $0.id < $1.id }
    }

    private static let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func text(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.day!) \(monthNames[parts.month! - 1]) \(parts.year!)"
    }

    static func format(_ amount: Decimal?, _ currency: String?) -> String? {
        guard let amount, let currency else { return nil }
        let style = Decimal.FormatStyle(locale: Locale(identifier: "en_US_POSIX")).precision(.fractionLength(2...)).grouping(.never)
        return "\(amount.formatted(style)) \(currency)"
    }

    private static func count(_ value: Int) -> String {
        let words = ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
        return value < words.count ? words[value] : String(value)
    }

    private static func phrase(_ cycle: BillingCycle, _ count: Int, noun base: String = "payment") -> String {
        let noun = count == 1 ? base : base + "s"
        return switch cycle {
        case .weekly: "weekly \(noun)"
        case .everyFourWeeks: "\(noun) every four weeks"
        case .monthly: "monthly \(noun)"
        case .quarterly: "quarterly \(noun)"
        case .yearly: "yearly \(noun)"
        case .everyTwoYears: "\(noun) every two years"
        case .custom(let months): months == 1 ? "monthly \(noun)" : "\(noun) every \(months) months"
        }
    }

    private static func spacing(_ cycle: BillingCycle) -> String {
        switch cycle {
        case .weekly: "a week"
        case .everyFourWeeks: "four weeks"
        case .monthly: "a month"
        case .quarterly: "three months"
        case .yearly: "a year"
        case .everyTwoYears: "two years"
        case .custom(let months): "\(months) months"
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

extension SubscriptionCandidate {
    /// Seeds the editor with what the ledger is sure of. A metered or review-level price
    /// is marked for review; an unknown cycle asks the user to choose one.
    var prefill: SubscriptionFormPrefill {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let name = MerchantResolver.isUnknown(merchant) ? (product ?? merchant.name) : merchant.name
        var prefill = SubscriptionFormPrefill(name: name, price: price, currency: price == nil ? nil : currency, cycle: cycle,
                                              website: merchant.domain, priceTimeline: price == nil ? [] : priceTimeline,
                                              paymentMethod: paymentMethod)
        prefill.requiresCycleSelection = cycle == nil
        if let anchor = trackingAnchor {
            let day = BillingDay(anchor, calendar: calendar)
            prefill.anchorDate = day
            prefill.usesPurchaseEmailDate = anchorFromPurchaseMail
            // The starting price starts at the first tracked payment: the rate in force there, or the
            // first rate observed when the earlier payments stated no amount. An earlier start would
            // show a change before the first payment; a later one a starting price that begins late.
            let rates = prefill.priceTimeline.sorted { $0.effectiveFrom < $1.effectiveFrom }
            let before = rates.filter { $0.effectiveFrom <= day }, after = rates.filter { $0.effectiveFrom > day }
            if let opening = before.last ?? after.first {
                prefill.priceTimeline = [PriceChange(effectiveFrom: day, price: opening.price, currency: opening.currency)]
                    + (before.isEmpty ? Array(after.dropFirst()) : after)
            }
        }
        prefill.reviewLastPayment = price != nil && lastCharge != nil && (priceVaries || confidence == .review)
        switch status {
        case .cancelledWithAccess:
            prefill.status = .cancelled
            prefill.endsOn = accessEnds.map { BillingDay($0, calendar: calendar) }
            prefill.billingStoppedOn = evidence.first { $0.kind == .cancelled }.map { BillingDay($0.date, calendar: calendar) }
        case .trial:
            prefill.status = .trial
            prefill.nextRenewalDate = nextCharge.map { BillingDay($0, calendar: calendar) }
        case .active, .paymentProblem:
            prefill.status = .active
            prefill.nextRenewalDate = nextCharge.map { BillingDay($0, calendar: calendar) }
        }
        return prefill
    }
}

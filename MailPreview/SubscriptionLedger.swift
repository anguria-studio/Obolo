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
    static func listing(_ history: [MailEvidence], with candidate: SubscriptionCandidate, earlier: Date? = nil) -> SubscriptionCandidate {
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

    struct Group {
        let key: String
        let merchant: MerchantIdentity
        let events: [MailEvidence]
        /// Words of the merchant's own names, ignored when comparing product labels.
        let ownWords: Set<String>
        /// "PayPal" when the merchant is unknown behind an intermediary.
        let via: String?
    }

    struct Contract {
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
    static func canonical(_ evidence: [MailEvidence]) -> [MailEvidence] {
        let sorted = evidence.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            if lhs.id != rhs.id { return lhs.id < rhs.id }
            if lhs.certainty != rhs.certainty { return lhs.certainty == .stated }
            return "\(lhs.amount ?? -1)\(lhs.currency ?? "")" < "\(rhs.amount ?? -1)\(rhs.currency ?? "")"
        }
        var seen = Set<String>()
        return sorted.filter { seen.insert($0.id).inserted }
    }

    static func merchantGroups(_ items: [MailEvidence]) -> [Group] {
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

    static func contracts(in group: Group) -> [Contract] {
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
    static func onePriceSeries(_ events: [MailEvidence], labels: [String: String], regular: [(String, Date, Date)], group: Group) -> [Contract]? {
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
    static func accountWide(_ contracts: [Contract], all: [MailEvidence], labels: [String: String], split: Set<String>, start: Date) -> [Contract] {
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
    static func lifecycleApart(_ events: [MailEvidence], group: Group) -> [Contract] {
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
    static func offerWords(_ product: String?, _ group: Group) -> Set<String> {
        let words = MerchantResolver.words(product ?? "").filter { $0.count >= 3 && !filler.contains($0) }
        let labels = Set(group.events.compactMap(\.merchant.domain).map { MerchantResolver.compact(MerchantResolver.label(of: $0)) })
        let names = Set(group.events.map(\.merchant.name)).filter { !MerchantResolver.isDomainName($0) }.map { Set(MerchantResolver.words($0)) }
        let common = names.dropFirst().reduce(names.first ?? []) { $0.intersection($1) }
        let own = Set(MerchantResolver.words(group.merchant.name)).union(common).union(labels)
        let distinct = words.filter { !own.contains($0) }
        return Set(distinct.isEmpty ? words.filter { word in !labels.contains { $0.contains(word) } } : distinct)
    }

    static let lifecycle: Set<MailEvidence.Kind> = [.cancelled, .ended, .paymentFailed]

    /// "Order no. 406-1234567", "Ordine n. 88123": once the tokens holding digits are removed,
    /// only words that introduce an order or reference number remain.
    static func isOrderReference(_ product: String?) -> Bool {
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
    static func asides(_ events: [MailEvidence], group: Group) -> Set<String> {
        let failed = Set(events.filter { $0.kind == .paymentFailed && blank($0.product) }.compactMap(priceKey))
        let sellsOnce = events.contains { isOrderReference($0.product) } || failed.count >= 2
        let named = events.contains { [.charge, .upcomingCharge, .started, .priceChange].contains($0.kind) && !productWords($0.product, group).isEmpty }
        return Set(events.filter { item in
            guard lifecycle.contains(item.kind) else { return false }
            if isOrderReference(item.product) { return true }
            return sellsOnce && named && blank(item.product) && normalized(item.subscriptionReference) == nil
        }.map(\.id))
    }

    static func blank(_ text: String?) -> Bool { (text ?? "").trimmingCharacters(in: .whitespaces).isEmpty }

    /// The product series each item belongs to. Products that share a word other than a generic
    /// billing word ("bill", "invoice") are one product: "Electricity bill" and "Electricity".
    /// An item naming no product takes the product of the opened items that share its subject
    /// (digits and month names aside), when they all name one: unread siblings of a bill series
    /// belong to it. A product of filler words only keeps its exact label.
    static func seriesLabels(_ events: [MailEvidence], group: Group) -> [String: String] {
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
    static func samePayment(_ labels: [String: String], events: [MailEvidence]) -> [String: String] {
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

    static let billingWords: Set<String> = ["bill", "bills", "billing", "bolletta", "bollette", "invoice", "fattura", "fatture",
                                                    "statement", "supply", "fornitura", "service", "servizio", "account", "conto",
                                                    "payment", "pagamento", "receipt", "ricevuta", "charge", "addebito"]

    /// How far the app's schedule from a tracking anchor may land from the ledger's next charge.
    static let anchorAgreement: Double = 3

    /// All 7 supported languages' month names (folded to lowercase ASCII) for subject-series grouping.
    static let subjectMonths: Set<String> = Set("""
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
    static func subjectText(_ subject: String) -> String {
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
    static func subjectKey(_ subject: String) -> String {
        let folded = subject.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return folded.split { !$0.isLetter }.map(String.init).filter { !subjectMonths.contains($0) }.joined(separator: " ")
    }

    /// Attaches the remaining events to the one seed they share product words or an
    /// amount with. Events that fit several or none form a residual contract.
    static func distribute(_ events: [MailEvidence], seeds: [(key: String, events: [MailEvidence])], group: Group) -> [Contract] {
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

    static let filler: Set<String> = ["plan", "subscription", "membership", "monthly", "yearly", "annual", "abbonamento",
                                              "mensile", "annuale", "renewal", "rinnovo", "premium", "plus", "pro", "basic"]

    static func productWords(_ product: String?, _ group: Group) -> [String] {
        return MerchantResolver.words(product ?? "").filter { $0.count >= 3 && !group.ownWords.contains($0) && !filler.contains($0) }
    }

    static func label(_ product: String?, _ group: Group) -> String {
        MerchantResolver.words(product ?? "").filter { !group.ownWords.contains($0) }.joined(separator: " ")
    }

    static func priceKey(_ item: MailEvidence) -> String? {
        guard item.certainty == .stated, let amount = item.amount, let currency = item.currency else { return nil }
        return "\(currency):\(amount)"
    }

}

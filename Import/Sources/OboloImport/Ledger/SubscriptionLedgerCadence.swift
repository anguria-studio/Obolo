import Foundation
import OboloCore

extension SubscriptionLedger {
    // MARK: Occurrences

    /// One billing event, possibly reported by several messages.
    struct Occurrence {
        var date: Date
        var members: [MailEvidence]
        var refunded = false

        /// Only stated amounts price a series; an inferred sibling only marks a date.
        /// When a billing event merges distinct sources in different currencies (e.g. a USD
        /// merchant email and a EUR bank CSV/PDF debit), prefer the billed invoice/receipt
        /// currency so monthly FX drift does not distort the subscription price.
        var priced: MailEvidence? {
            let statedCharges = members.filter { $0.kind == .charge && $0.certainty == .stated && $0.amount != nil && $0.currency != nil }
            if let preferred = statedCharges.min(by: {
                SubscriptionLedger.priceSourcePriority($0) < SubscriptionLedger.priceSourcePriority($1)
            }) {
                return preferred
            }
            return members.first { $0.certainty == .stated && $0.amount != nil && $0.currency != nil }
        }
        var amount: Decimal? { priced?.amount }
        var currency: String? { priced?.currency }
        var money: String? { priced.flatMap { format($0.amount, $0.currency) } }
    }

    static func occurrences(_ events: [MailEvidence], asOf: Date) -> [Occurrence] {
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

    static func sameEvent(_ occurrence: Occurrence, _ item: MailEvidence, _ date: Date) -> Bool {
        var conflicting = false
        for member in occurrence.members {
            guard let lhs = normalized(member.reference), let rhs = normalized(item.reference) else { continue }
            if lhs == rhs { return true }
            if member.channel == item.channel { conflicting = true }
        }
        if conflicting { return false }
        var crossCurrencyFX = false
        if item.certainty == .stated, let amount = item.amount, let priced = occurrence.priced {
            let sameCurrency = priced.currency == item.currency || item.currency == nil
            if sameCurrency {
                guard priced.amount == amount else { return false }
            } else {
                guard item.kind == .charge,
                      priced.kind == .charge,
                      let itemCurrency = item.currency,
                      let pricedCurrency = priced.currency,
                      let pricedAmount = priced.amount,
                      let itemSource = fxSourceKey(of: item),
                      !occurrence.members.contains(where: { fxSourceKey(of: $0) == itemSource }),
                      occurrence.members.contains(where: {
                          $0.kind == .charge && $0.certainty == .stated
                              && $0.currency == pricedCurrency
                              && fxSourceKey(of: $0) != itemSource
                      }),
                      fxPlausible(pricedAmount, pricedCurrency, amount, itemCurrency) else {
                    return false
                }
                crossCurrencyFX = true
            }
        }
        let undatedInvoice = (occurrence.members + [item]).contains { $0.kind == .upcomingCharge && $0.nextChargeDate == nil }
        let crossChannel = occurrence.members.contains { $0.channel != item.channel || $0.kind != item.kind }
        // A purchase restated a few days later (confirmation, documents, receipt) is one payment:
        // two charges up to 5 days apart at the same amount, or with one that was read and
        // prints no amount. Unread siblings without an amount stay separate payments.
        let unpricedRead = { (members: [MailEvidence]) in members.allSatisfy { $0.certainty == .stated && $0.amount == nil } }
        let restated = item.kind == .charge && occurrence.members.contains { $0.kind == .charge } &&
            ((item.amount != nil && item.amount == occurrence.amount) || unpricedRead([item]) || (occurrence.priced == nil && unpricedRead(occurrence.members)))
        let window = crossCurrencyFX ? 4.0 : undatedInvoice ? 15.0 : restated ? 5 : crossChannel ? 4 : 1
        return abs(days(from: occurrence.date, to: date)) <= window
    }

    /// Precedence for choosing the canonical currency/amount when one occurrence combines
    /// distinct sources in different currencies: merchant/processor email > invoice PDF > PayPal > bank statement (CSV or PDF).
    static func priceSourcePriority(_ item: MailEvidence) -> Int {
        if let file = item.file {
            if file.kind == .image { return 1 }
            return (file.kind == .csv || file.row != nil) ? 3 : 1
        }
        return item.channel == .payPal ? 2 : 0
    }

    /// Identifies the origin of a charge so cross-currency FX reconciliation only pairs
    /// charges from distinct sources (e.g. email vs CSV, email vs PDF, PDF vs CSV, direct vs
    /// PayPal) and never collapses two charges from the same statement or same email channel.
    private static func fxSourceKey(of item: MailEvidence) -> String? {
        if item.file != nil {
            return "file:" + ImportFileReader.baseKey(of: item.messageID)
        }
        return "mail:" + item.channel.rawValue
    }

    /// Approximate static USD-anchored reference rates for offline FX sanity checking.
    /// Used only with a generous tolerance (±35%) to pair same-merchant, same-window charges
    /// from distinct sources (never for financial conversion or display).
    private static let approxPerUSD: [String: Double] = [
        "USD": 1.0, "EUR": 0.92, "GBP": 0.79, "CHF": 0.88, "CAD": 1.37, "AUD": 1.53,
        "NZD": 1.66, "JPY": 150.0, "SEK": 10.6, "NOK": 10.8, "DKK": 6.86, "PLN": 4.0,
        "CZK": 23.2, "HUF": 365.0, "RON": 4.58, "BGN": 1.80, "TRY": 34.0, "INR": 84.0,
        "BRL": 5.5, "MXN": 19.0, "SGD": 1.34, "HKD": 7.8, "KRW": 1380.0, "CNY": 7.2,
        "TWD": 32.0, "ILS": 3.7, "AED": 3.67, "SAR": 3.75, "ZAR": 18.2,
    ]

    /// True when two amounts in different currencies plausibly represent the same payment
    /// after exchange-rate drift, card FX fees, or local VAT (within a 1.35x ratio band).
    static func fxPlausible(_ lhsAmount: Decimal, _ lhsCurrency: String, _ rhsAmount: Decimal, _ rhsCurrency: String) -> Bool {
        guard lhsCurrency != rhsCurrency,
              let lhsRate = approxPerUSD[lhsCurrency.uppercased()],
              let rhsRate = approxPerUSD[rhsCurrency.uppercased()] else { return false }
        let lhsUSD = NSDecimalNumber(decimal: lhsAmount).doubleValue / lhsRate
        let rhsUSD = NSDecimalNumber(decimal: rhsAmount).doubleValue / rhsRate
        guard lhsUSD > 0, rhsUSD > 0 else { return false }
        let ratio = max(lhsUSD, rhsUSD) / min(lhsUSD, rhsUSD)
        return ratio <= 1.35
    }

    static func applyRefunds(_ occurrences: inout [Occurrence], _ events: [MailEvidence]) {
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
                return charge.members.contains { member in
                    member.amount == amount && (refund.currency == nil || member.currency == refund.currency)
                }
            }
            if let index = byReference ?? byAmount { occurrences[index].refunded = true }
        }
    }

    // MARK: Cadence

    struct Series {
        let cycle: BillingCycle
        let members: [Occurrence]
        let gaps: Int
        /// Some payments in the series' span fall outside it.
        let partial: Bool
    }

    static let cycles: [BillingCycle] = [.monthly, .yearly, .weekly, .everyFourWeeks, .quarterly,
                                                 .custom(months: 2), .custom(months: 6), .everyTwoYears]

    /// The cycle whose consecutive intervals all fit, at most one skipped period allowed,
    /// with the least mean deviation. Ties keep the order of `cycles`, monthly first.
    static func bestFit(_ dates: [Date]) -> (cycle: BillingCycle, gaps: Int)? {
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

    static func detectSeries(_ occurrences: [Occurrence]) -> Series? {
        if let fit = bestFit(occurrences.map(\.date)) {
            // One interval of a year or more is weak: the two amounts must look like one price.
            if occurrences.count == 2, (fit.cycle.months ?? 0) >= 12, !similar(occurrences[0], occurrences[1]) { return nil }
            return Series(cycle: fit.cycle, members: occurrences, gaps: fit.gaps, partial: false)
        }
        // A fixed fee among irregular extra payments: the equal amounts carry the series.
        // When a plan upgrades mid-cycle and shifts the billing day (e.g. 0.99 € on the 8th,
        // a prorated 2.26 € charge on the 17th, then 2.99 € on the 17th), each tier sits in its
        // own equal-amount bucket. Walk backward from the latest prior occurrence in each
        // same-currency bucket that stopped before the current tier began, extracting its
        // trailing contiguous `cycle`-spaced run so older pre-gap or unrelated same-price
        // payments (e.g. a 2023–2025 plan on the 19th) never block stitching the recent tier.
        func trailingRun(in members: [Occurrence], cycle: BillingCycle) -> (members: [Occurrence], gaps: Int)? {
            guard members.count >= 2 else { return nil }
            var chain = [members.count - 1], gaps = 0, singles = 0
            while let current = chain.last {
                func previous(_ steps: Int) -> Int? {
                    let expected = advance(members[current].date, cycle, by: -steps)
                    return (0..<current)
                        .map { ($0, abs(days(from: expected, to: members[$0].date))) }
                        .filter { $0.1 <= tolerance(cycle) }
                        .min { $0.1 < $1.1 }?.0
                }
                if let one = previous(1) {
                    singles += 1
                    chain.append(one)
                } else if gaps < 1, let two = previous(2) {
                    gaps += 1
                    chain.append(two)
                } else {
                    break
                }
            }
            guard chain.count >= 2, singles >= 1 else { return nil }
            let run = chain.reversed().map { members[$0] }
            if run.count == 2, (cycle.months ?? 0) >= 12, !similar(run[0], run[1]) { return nil }
            return (run, gaps)
        }
        let byAmount = Dictionary(grouping: occurrences.filter { $0.amount != nil }) { "\($0.currency ?? ""):\($0.amount!)" }
        let primaries: [(key: String, currency: String, series: Series)] = byAmount.compactMap { key, members in
            guard members.count >= 3, let fit = bestFit(members.map(\.date)) else { return nil }
            return (key, members[0].currency ?? "", Series(cycle: fit.cycle, members: members, gaps: fit.gaps, partial: false))
        }
        let stitched: [Series] = primaries.map { primary in
            var tiers = [primary.series]
            var usedKeys: Set<String> = [primary.key]
            var earliest = primary.series.members.first!.date
            let cycle = primary.series.cycle
            let maxHandoff = 2 * nominalDays(cycle) + tolerance(cycle)
            while tiers.count < 3 {
                let candidates: [(key: String, series: Series)] = byAmount.compactMap { key, members in
                    guard !usedKeys.contains(key),
                          (members.first?.currency ?? "") == primary.currency else { return nil }
                    let prior = members.filter { $0.date < earliest }
                    guard let end = prior.last?.date else { return nil }
                    let gap = days(from: end, to: earliest)
                    guard gap > 0, gap <= maxHandoff else { return nil }
                    // A concurrent subscription at the old price continues after `earliest`; never stitch it.
                    let after = members.filter { $0.date >= earliest }
                    let continues = after.count > 1 || after.contains { item in
                        (1...2).contains { abs(days(from: advance(end, cycle, by: $0), to: item.date)) <= tolerance(cycle) }
                    }
                    guard !continues, let run = trailingRun(in: prior, cycle: cycle) else { return nil }
                    return (key, Series(cycle: cycle, members: run.members, gaps: run.gaps, partial: false))
                }
                guard let prev = candidates.max(by: {
                    ($0.series.members.last!.date, $0.series.members.count) < ($1.series.members.last!.date, $1.series.members.count)
                }) else { break }
                tiers.insert(prev.series, at: 0)
                usedKeys.insert(prev.key)
                earliest = prev.series.members.first!.date
            }
            guard tiers.count > 1 else { return primary.series }
            let combined = tiers.flatMap(\.members).sorted { $0.date < $1.date }
            let totalGaps = tiers.reduce(0) { $0 + $1.gaps }
            return Series(cycle: cycle, members: combined, gaps: totalGaps, partial: false)
        }
        if let series = stitched.max(by: { ($0.members.count, $0.members.last!.date) < ($1.members.count, $1.members.last!.date) }) {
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
    static func longCycleChain(_ occurrences: [Occurrence]) -> Series? {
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
        let chainStart = members[0].date
        let strays = occurrences.indices.filter { !chain.members.contains($0) }.map { occurrences[$0] }
        // Unpriced notices on the same account do not argue against a paid yearly chain, and
        // when the trailing chain holds at least three consecutive yearly payments (e.g. 2024–2026),
        // older pre-gap renewal notices before the chain began are earlier history rather than strays.
        let judgedStrays = strays.filter { stray in
            guard stray.amount != nil else { return false }
            if members.count >= 3, stray.date < chainStart { return false }
            return true
        }
        guard judgedStrays.count <= 2,
              judgedStrays.allSatisfy({ stray in !members.contains { similar($0, stray) } }) else { return nil }
        return Series(cycle: chain.cycle, members: members, gaps: 0, partial: !strays.isEmpty)
    }

    /// Two payments look like one price: same currency, the larger at most 35% above the
    /// smaller (a yearly price rise). Unpriced payments do not argue against it.
    static func similar(_ lhs: Occurrence, _ rhs: Occurrence) -> Bool {
        guard let left = lhs.amount, let right = rhs.amount else { return true }
        guard lhs.currency == rhs.currency, left > 0, right > 0 else { return false }
        return max(left, right) <= min(left, right) * Decimal(string: "1.35")!
    }


    // MARK: Calendar and text

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    static func day(_ date: Date) -> BillingDay { BillingDay(date, calendar: calendar) }

    static func days(from start: Date, to end: Date) -> Double {
        (calendar.startOfDay(for: end).timeIntervalSince(calendar.startOfDay(for: start)) / 86_400).rounded()
    }

    static func advance(_ date: Date, _ cycle: BillingCycle, by steps: Int) -> Date {
        switch cycle {
        case .weekly: calendar.date(byAdding: .day, value: 7 * steps, to: date)!
        case .everyFourWeeks: calendar.date(byAdding: .day, value: 28 * steps, to: date)!
        default: calendar.date(byAdding: .month, value: (cycle.months ?? 1) * steps, to: date)!
        }
    }

    static func nominalDays(_ cycle: BillingCycle) -> Double {
        switch cycle {
        case .weekly: 7
        case .everyFourWeeks: 28
        default: Double(cycle.months ?? 1) * 30.44
        }
    }

    /// How far one payment may land from its expected day and still belong to the series.
    static func tolerance(_ cycle: BillingCycle) -> Double {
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
    static func near(_ lhs: Decimal, _ rhs: Decimal) -> Bool {
        abs(lhs - rhs) <= max(abs(lhs), abs(rhs)) * Decimal(string: "0.025")!
    }

    static func grace(_ cycle: BillingCycle) -> Double { max(3, min((0.2 * nominalDays(cycle)).rounded(), 21)) }

    static func lapse(_ cycle: BillingCycle) -> Double {
        let length = nominalDays(cycle)
        return length <= 92 ? (length + grace(cycle)).rounded() : max((0.25 * length).rounded(), 60)
    }

    /// The cycle a stated next charge date implies after a payment, if it fits one.
    static func cycleBetween(_ paid: Date, _ next: Date) -> BillingCycle? {
        cycles.first { abs(days(from: advance(paid, $0, by: 1), to: next)) <= tolerance($0) }
    }

    static func normalized(_ reference: String?) -> String? {
        guard let value = reference?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !value.isEmpty else { return nil }
        return value
    }

    static func newestFirst(_ evidence: [MailEvidence]) -> [MailEvidence] {
        evidence.sorted { $0.date != $1.date ? $0.date > $1.date : $0.id < $1.id }
    }

    static let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func text(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.day!) \(monthNames[parts.month! - 1]) \(parts.year!)"
    }

    static func format(_ amount: Decimal?, _ currency: String?) -> String? {
        guard let amount, let currency else { return nil }
        let style = Decimal.FormatStyle(locale: Locale(identifier: "en_US_POSIX")).precision(.fractionLength(2...)).grouping(.never)
        return "\(amount.formatted(style)) \(currency)"
    }

    static func count(_ value: Int) -> String {
        let words = ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
        return value < words.count ? words[value] : String(value)
    }

    static func phrase(_ cycle: BillingCycle, _ count: Int, noun base: String = "payment") -> String {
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

    static func spacing(_ cycle: BillingCycle) -> String {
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
            // The starting price starts at the first tracked payment, unless a real price change
            // happened on or before a billing-day shift (e.g. upgrading iCloud+ 0.99 → 2.99 on a
            // new day of the month): in that case keep the full observed price history so the
            // prior price is preserved in the Add sheet instead of clipped away.
            let rates = prefill.priceTimeline.sorted { $0.effectiveFrom < $1.effectiveFrom }
            let before = rates.filter { $0.effectiveFrom <= day }, after = rates.filter { $0.effectiveFrom > day }
            if before.count >= 2 {
                prefill.anchorDate = rates[0].effectiveFrom
                prefill.priceTimeline = rates
                prefill.usesPurchaseEmailDate = evidence.contains {
                    $0.file == nil && $0.kind == .charge && $0.certainty == .stated
                        && BillingDay($0.date, calendar: calendar) == rates[0].effectiveFrom
                }
            } else if let opening = before.last ?? after.first {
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

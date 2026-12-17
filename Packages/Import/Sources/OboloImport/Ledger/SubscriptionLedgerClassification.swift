import Foundation
import OboloCore

extension SubscriptionLedger {
    // MARK: Classification

    enum Outcome {
        case candidate(SubscriptionCandidate)
        case dismissed(DismissedMerchant.Reason, String)
    }

    static func evaluate(_ contract: Contract, group: Group, id: String, asOf: Date) -> Outcome {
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
    static func noPayments(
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
    static func onePurchase(_ pool: [Occurrence], events: [MailEvidence], group: Group, signal: Bool) -> String? {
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
    static func currentTerms(_ live: [Occurrence], series: Series?, stated: BillingCycle?, horizon: Date?)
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

    static func belongs(_ occurrence: Occurrence, to agreement: MailEvidence, group: Group) -> Bool {
        let terms = Set(productWords(agreement.product, group))
        return occurrence.members.contains { member in
            member.statedCycle != nil || !terms.isDisjoint(with: productWords(member.product, group)) ||
                (member.amount != nil && member.amount == agreement.amount && !isIntroductory(agreement))
        }
    }

    /// Payments, or billing notices when no payment mail backs the series.
    static func noun(_ occurrences: [Occurrence]) -> String {
        occurrences.contains { $0.members.contains { $0.kind == .charge } } ? "payment" : "billing notice"
    }

    static func isIntroductory(_ item: MailEvidence) -> Bool {
        if item.isIntroductoryAmount { return true }
        let text = (item.excerpt + " " + item.subject).lowercased()
        return ["introductory", "intro price", "intro offer", "promotional", "promo price", "for the first",
                "first month", "first year", "first 3 months", "first three months", "special offer"].contains { text.contains($0) }
    }

    /// What a candidate is built from, filled in as the evaluation goes.
    struct Terms {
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
            return (first.date, first.members.contains { $0.kind == .charge && $0.certainty == .stated && $0.file == nil })
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

import Foundation
import OboloCore

struct MailReceiptFacts {
    let name: String
    let excerpt: String
    let invoiceReference: String?
    let workspaceIdentifier: String?
    let periodStart: Date?
    let periodEnd: Date?
    let cycle: BillingCycle?
    let amountPaid: Decimal
    let currency: String
    let recurringPrice: Decimal?
    let previousPlan: String?
    let isAdjusted: Bool
    let isSubscriptionReceipt: Bool
    var planLineAmount: Decimal? = nil
    var observedPeriodicLineAmount: Decimal? = nil
    var hasAdditionalItems = false

    struct RecurringQuote {
        let price: Decimal
        let currency: String
        let cycle: BillingCycle?
        let evidence: String
    }

    private struct Money: Equatable {
        let amount: Decimal
        let currency: String
    }

    private static let settlement = #"(?i)^(?:amount paid|total paid|payment received|you paid|importo pagato|totale pagato|montant payé)\b[: ]*"#
    private static let conflicts = #"(?i)\b(refunded|refund issued|cancelled|canceled|payment failed|declined|past due|free trial|upgrade to|special offer)\b"#
    private static let adjustment = #"(?i)\b(unused time on|remaining time on|prorat\w*|account credit|credit applied|discount|coupon)\b"#
    private static let knownPlan = #"(?i)^(Claude (?:Pro|Max|Team|Enterprise)|ChatGPT (?:Plus|Pro|Business|Team|Enterprise))\b"#
    private static let anthropicPlan = #"(?i)^(Max|Pro) plan\b"#
    private static let genericPlan = #"(?i)^([\p{L}\p{N}][\p{L}\p{N} .&’'+-]{1,60}?) subscription\b"#
    private static let receiptSummary = #"(?i)^(subtotal|total|amount paid|total paid|payment received|you paid|importo pagato|totale pagato|montant payé|vat|tax|sales tax)\b"#

    private static let nonRecurring = #"(?i)\b(?:promo(?:tion(?:al)?)?|(?:special|limited[ -]time) offer|introductory|first (?:month|year|(?:4|four)[ -]weeks?)|prim[eoia] 4 settimane|premières? 4 semaines|eerste 4 weken|(?:used|applied) Credits?|cart|one[ -]time(?: charge| purchase)?|add[ -]on|shipping|top[ -]?up|price changes? from|save (?:up to|\d)|starting at|as low as|subject to tax|(?:plus|excluding|before) tax|taxes not included)\b"#
    private static let nextCharge = #"(?i)\b(?:next (?:charge|payment|renewal)(?: amount)?|renew(?:s|ed|al)? (?:at|for)|(?:renewal|subscription) (?:amount|price|fee)|subscription (?:was charged|costs)|(?:will|scheduled to) be (?:charged|billed)|we will (?:charge|bill)|recurring (?:charge|price|amount)|prossimo addebito|importo del rinnovo|prezzo dell['’]abbonamento|si rinnoverà (?:a|al costo di)|prochain prélèvement|montant du renouvellement)\b"#

    static func recurringQuote(for name: String, in body: String, allowAdjacent: Bool = true,
                               trustedExcerpt: Bool = false, requireChargeLabel: Bool = false) -> RecurringQuote? {
        let cleaned = body.replacingOccurrences(of: #"(?i)\(?https?://[^\s<>)]*\)?"#, with: "", options: .regularExpression)
        let lines = cleaned.components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let namePattern = #"(?i)(?<![\p{L}\p{N}])\#(NSRegularExpression.escapedPattern(for: name))(?![\p{L}\p{N}])"#
        guard !name.isEmpty else { return nil }
        let declared = declaredCurrency(in: cleaned)
        let canLinkDistantCharge = allowAdjacent && firstMatch(namePattern, in: cleaned) != nil &&
            firstMatch(nonRecurring, in: cleaned) == nil && firstMatch(adjustment, in: cleaned) == nil
        let hits = lines.indices.compactMap { index -> (money: Money?, cycle: BillingCycle?, evidence: String)? in
            let line = lines[index]
            let previous = index > 0 ? lines[index - 1] : ""
            let following = index + 1 < lines.count ? lines[index + 1] : ""
            let ownName = trustedExcerpt || firstMatch(namePattern, in: line) != nil
            let relatedName = allowAdjacent && (firstMatch(namePattern, in: previous) != nil ||
                                                firstMatch(namePattern, in: following) != nil)
            let labelStartsLine = firstMatch(#"(?i)^(?:(?:your |the )?(?:next |recurring |renewal |subscription (?:price|fee|amount)|prossimo |importo del rinnovo|prezzo dell['’]abbonamento|prochain |montant du renouvellement)|you will be (?:charged|billed)|we will (?:charge|bill))"#, in: line) != nil
            let amountStartsLine = firstMatch(#"(?i)^(?:(?:[A-Z]{1,3})\s*)?[$€£0-9]"#, in: line) != nil
            let related = relatedName && (labelStartsLine || amountStartsLine)
            let cycle = explicitCycle(in: line)
            let labelled = firstMatch(nextCharge, in: line) != nil
            let splitLabel = allowAdjacent && firstMatch(nextCharge + #"\s*[:–—-]?\s*$"#, in: previous) != nil
            // A standalone neighbouring total is insufficient. A service-free line
            // must explicitly label the charge or state a cadence with the amount.
            let distantLabel = canLinkDistantCharge && ((labelStartsLine && labelled) || (amountStartsLine && splitLabel))
            guard ownName || related || distantLabel ||
                    (splitLabel && index > 1 && firstMatch(namePattern, in: lines[index - 2]) != nil),
                  labelled || splitLabel || (!requireChargeLabel && cycle != nil) else { return nil }
            let context = [line, previous, following].joined(separator: "\n")
            guard firstMatch(nonRecurring, in: context) == nil, firstMatch(adjustment, in: context) == nil,
                  firstMatch(conflicts, in: context) == nil,
                  firstMatch(receiptSummary, in: line) == nil, !amounts(in: line).isEmpty else { return nil }
            let evidence = splitLabel ? previous + " " + line : line
            return (singleAmount(in: line, declaredCurrency: declared),
                    cycle ?? (splitLabel ? explicitCycle(in: previous) : nil), evidence)
        }
        guard let hit = hits.first, let money = hit.money, money.amount > 0, money.currency != "$",
              hits.allSatisfy({ $0.money == money }) else { return nil }
        let cycles = Set(hits.compactMap(\.cycle))
        guard cycles.count < 2 else { return nil }
        return RecurringQuote(price: money.amount, currency: money.currency, cycle: cycles.first, evidence: hit.evidence)
    }

    /// The caller has already grounded exactly one ongoing service. A confirmed
    /// purchase records its settled payment without establishing a recurring rate.
    static func settledSubscriptionPayment(in text: String) -> RecurringQuote? {
        let cleaned = text.replacingOccurrences(of: #"(?i)\(?https?://[^\s<>)]*\)?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        let exclusions = #"(?i)\b(?:carrello|prodott[io] aggiuntiv[io]|acquisti multipli|(?:abbonamenti|subscriptions)|extra|bundle|scont[oi]|promozion\w*|buon[oi] sconto|(?<!carta di )credit[oi]|rimbor\w+|storn\w+|rifiutat\w*|annullat\w*|non (?:è|e) (?:andat\w+ a buon fine|stato completat\w+|riuscit\w+)|(?:payment|purchase) (?:was |has )?(?:not|unsuccessful|failed|pending)|(?:not|never) (?:been )?(?:successful|completed|processed)|refund\w*|credits?\b(?! cards?\b)|(?:multiple|[2-9]|[1-9]\d+) (?:items|products|articoli|prodotti)|(?:qty|quantity|quantità)\s*:?\s*(?:[2-9]|[1-9]\d+)\b)\b"#
        guard firstMatch(exclusions, in: cleaned) == nil,
              firstMatch(nonRecurring, in: cleaned) == nil,
              firstMatch(adjustment, in: cleaned) == nil,
              firstMatch(conflicts, in: cleaned) == nil else { return nil }

        let purchase = #"(?i)\b(?:abbonamento[^.!?]{0,60}acquistato con successo|acquisto (?:del(?: tuo)?|di un) abbonamento[^.!?]{0,65}(?:confermato|completato|andato a buon fine)|subscription[^.!?]{0,60}(?:purchased successfully|purchase (?:was |is |has been )?(?:successful|confirmed|complete(?:d)?)|successfully purchased)|successfully purchased (?:your |a |the )?subscription|confirmed (?:your |the )?subscription purchase)\b"#
        let success = #"(?i)\b(?:pagamento.{0,100}?(?:(?:è|e) andato a buon fine|(?:è|e) stato completato con successo|riuscito)|payment.{0,100}?(?:(?:was |is |has been )?successful|completed successfully|processed successfully|went through|succeeded)|successfully (?:processed|completed) (?:your |the )?payment)\b"#
        let separator = #"(?<=[.!?])(?= |$)"#
        let sentences = cleaned.replacingOccurrences(of: separator, with: "\n", options: .regularExpression)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let declared = declaredCurrency(in: cleaned)
        guard let payment = singleAmount(in: cleaned, declaredCurrency: declared),
              payment.amount > 0, payment.currency != "$" else { return nil }
        let proofs = sentences.indices.compactMap { index -> String? in
            let sentence = sentences[index]
            guard sentence.count <= 350, firstMatch(success, in: sentence) != nil,
                  singleAmount(in: sentence, declaredCurrency: declared) == payment else { return nil }
            if firstMatch(purchase, in: sentence) != nil { return sentence }
            if index > 0, sentences[index - 1].count <= 350, firstMatch(purchase, in: sentences[index - 1]) != nil {
                return sentences[index - 1] + " " + sentence
            }
            if index + 1 < sentences.count, sentences[index + 1].count <= 350,
               firstMatch(purchase, in: sentences[index + 1]) != nil {
                return sentence + " " + sentences[index + 1]
            }
            return nil
        }
        guard let proof = proofs.first else { return nil }
        let cycles = Set(proofs.compactMap { explicitCycle(in: $0) })
        return RecurringQuote(price: payment.amount, currency: payment.currency,
                              cycle: cycles.count == 1 ? cycles.first : nil, evidence: proof)
    }

    static func extract(in body: String, subject: String, sender: String, date: Date, expectedName: String? = nil) -> MailReceiptFacts? {
        guard firstMatch(conflicts, in: subject) == nil else { return nil }
        let lines = receiptLines(in: body, expectedName: expectedName)
        let declared = declaredCurrency(in: body)
        let paidLines = lines.indices.compactMap { index -> (index: Int, valueLine: Int, money: Money, proof: String)? in
            guard let match = firstMatch(settlement, in: lines[index]) else { return nil }
            let tail = String(lines[index].dropFirst(match[0].count))
            let valueLine = tail.isEmpty ? index + 1 : index
            guard lines.indices.contains(valueLine), valueLine == index || isStandaloneAmount(lines[valueLine]),
                  let amount = singleAmount(in: tail.isEmpty ? lines[valueLine] : tail, declaredCurrency: declared)
            else { return nil }
            return (index: index, valueLine: valueLine, money: amount,
                    proof: valueLine == index ? lines[index] : lines[index] + " " + lines[valueLine])
        }
        guard let paid = paidLines.first, paid.money.amount > 0,
              paidLines.allSatisfy({ $0.money == paid.money }) else { return nil }

        let paidRows = Set(paidLines.flatMap { [$0.index, $0.valueLine] })
        let duplicatedPayment = repeatedPayments(in: lines, paid: paid.money, declaredCurrency: declared)

        let merchant = #"(?i)^(?:your )?(?:receipt from )?anthropic(?:,? pbc)?(?:\s*#\S+)?$"#
        let isAnthropic = firstMatch(#"(?i)@(?:[a-z0-9-]+\.)*anthropic\.com(?=$|[>\s,])"#, in: sender) != nil ||
            [subject, sender].contains(where: { firstMatch(merchant, in: $0) != nil }) ||
            lines.prefix(16).contains(where: { firstMatch(merchant, in: $0) != nil })
        let candidates = lines.indices.compactMap { index -> (index: Int, name: String, known: Bool)? in
            let line = lines[index]
            guard abs(index - paid.index) <= 35, firstMatch(adjustment, in: line) == nil else { return nil }
            if let plan = firstMatch(knownPlan, in: line) {
                guard validPlanSuffix(String(line.dropFirst(plan[0].count))) else { return nil }
                return (index, plan[1], true)
            }
            if isAnthropic, let plan = firstMatch(anthropicPlan, in: line),
               validPlanSuffix(String(line.dropFirst(plan[0].count))) {
                return (index, "Claude " + plan[1].capitalized, true)
            }
            if let expectedName, !expectedName.isEmpty,
               let match = firstMatch("(?i)^" + NSRegularExpression.escapedPattern(for: expectedName) + #"(?=$|[^\p{L}\p{N}])"#, in: line),
               validPlanSuffix(String(line.dropFirst(match[0].count))) {
                return (index, expectedName, false)
            }
            guard let plan = firstMatch(genericPlan, in: line),
                  !["your", "this", "our", "the"].contains(plan[1].lowercased()),
                  validPlanSuffix(String(line.dropFirst(plan[0].count))) else { return nil }
            return (index, plan[1], false)
        }
        guard let plan = candidates.first,
              candidates.allSatisfy({ $0.name.caseInsensitiveCompare(plan.name) == .orderedSame }),
              !lines[max(0, plan.index - 3)...min(lines.count - 1, plan.index + 1)]
                .contains(where: { firstMatch(conflicts, in: $0) != nil }) else { return nil }

        // Item details end at the next adjustment or summary. A date printed on an
        // unused-time row describes the previous plan and cannot set the new cadence.
        let following = lines.indices.dropFirst(plan.index + 1).prefix(6).prefix(while: {
            !duplicatedPayment.contains($0) && !paidRows.contains($0) && isItemDetail(lines[$0], near: date)
        })
        let itemRows = Set([plan.index] + Array(following))
        let itemLines = itemRows.sorted().map { lines[$0] }
        let itemText = itemLines.joined(separator: " ")
        let preceding = plan.index > 0 ? lines[plan.index - 1] : ""
        let itemPeriod = servicePeriod(in: itemText, near: date)
        let beforeItem = amounts(in: preceding).isEmpty && firstMatch(adjustment, in: preceding) == nil ?
            servicePeriod(in: preceding, near: date) : nil
        let period = itemPeriod ?? beforeItem
        let explicit = explicitCycle(in: itemText)
        let serviceCycle = explicit == .everyFourWeeks ? explicit :
            period.flatMap { cycle(between: $0.start, and: $0.end) } ?? explicit
        let nearbyRows = max(0, min(paid.index, plan.index) - 12)...min(lines.count - 1, max(paid.index, plan.index) + 10)
        let nearby = nearbyRows.map { lines[$0] }
        let adjustedLines = nearby.filter { firstMatch(adjustment, in: $0) != nil }
        let previous = adjustedLines.lazy.compactMap { line -> String? in
            guard let change = firstMatch(#"(?i)\bunused time on (Claude (?:Pro|Max|Team|Enterprise)|ChatGPT (?:Plus|Pro|Business|Team|Enterprise))\b"#, in: line),
                  change[1].caseInsensitiveCompare(plan.name) != .orderedSame else { return nil }
            return change[1]
        }.first
        let isAdjusted = !adjustedLines.isEmpty || nearby.contains { amounts(in: $0).contains { $0.amount < 0 } }
        let itemPrice = singleAmount(in: itemText, declaredCurrency: declared)
        let quantityLabel = #"(?i)\b(?:qty|quantity)\s*[:x]?\s*(\d+)\b"#
        let quantities = matches(quantityLabel, in: itemText).map { $0[1] }
        let subscription = plan.known || serviceCycle != nil || itemPrice != nil
        let positiveLine = itemPrice.flatMap { value in
            value.amount > 0 && value.currency == paid.money.currency && quantities.allSatisfy { $0 == "1" } ? value : nil
        }
        let canUseReceiptTotal = itemPrice == nil && plan.known && candidates.count == 1 &&
            firstMatch(#"(?i)^item purchased\s*:?$"#, in: preceding) != nil &&
            paid.index == plan.index + 1
        let regularItem = positiveLine ?? (canUseReceiptTotal ? paid.money : nil)
        let taxLabel = #"(?i)^(?:vat|tax|sales tax)\b"#
        let summaryRows = Set(nearbyRows).subtracting(paidRows.union(duplicatedPayment))
        let net = summaryAmounts(#"(?i)^(?:subtotal|total excluding tax)\b"#, in: lines,
                                 rows: summaryRows, declaredCurrency: declared)
        let gross = summaryAmounts(#"(?i)^total\b(?! excluding tax| paid)"#, in: lines,
                                   rows: summaryRows, declaredCurrency: declared)
        let tax = summaryAmounts(taxLabel, in: lines, rows: summaryRows, declaredCurrency: declared, allowsPercentage: true)
        let claimed = itemRows.union(paidRows).union(duplicatedPayment).union(net.rows).union(gross.rows).union(tax.rows)
        let hasAdditionalItems = nearbyRows.contains { index in
            let line = lines[index]
            return (!claimed.contains(index) && (!amounts(in: line).isEmpty ||
                    firstMatch(quantityLabel, in: line) != nil)) ||
                (firstMatch(receiptSummary, in: line) == nil && firstMatch(nonRecurring, in: line) != nil &&
                    !duplicatedPayment.contains(index))
        }
        let balance = regularItem.map { paid.money.amount - $0.amount }
        let taxConsistent = balance.map { difference in
            tax.values.allSatisfy { $0.currency == paid.money.currency && $0.amount == difference } &&
                tax.rates.allSatisfy { rate in
                    regularItem.map { taxAmount(on: $0.amount, rate: rate) == difference } == true
                }
        } == true
        let itemConsistent = subscription && !isAdjusted && paid.money.currency != "$" && !hasAdditionalItems &&
            net.complete && gross.complete && tax.complete &&
            net.values.allSatisfy { $0 == regularItem } && gross.values.allSatisfy { $0 == paid.money } &&
            (balance ?? -1) >= 0 && taxConsistent
        let included = itemConsistent && (balance == 0 || !tax.values.isEmpty || !tax.rates.isEmpty)
        let observed = itemConsistent && candidates.count == 1 && quantities == ["1"] && period != nil
            ? positiveLine?.amount : nil
        let invoice = identifier(#"(?i)^(?:invoice (?:number|no\.?|id|#)|invoice\s*#)\s*[:#]?\s*"#, lines: lines) ??
            identifier(#"(?i)^receipt\s*#\s*"#, lines: lines) ??
            firstMatch(#"(?i)\breceipt from [^#]+#([a-z0-9][a-z0-9_-]{2,79})\s*$"#, in: subject)?[1]
        let workspace = identifier(#"(?i)^(?:workspace|organization|organisation) (?:id|number|#)\s*[:#]?\s*"#, lines: lines)
        let itemAmountLine = itemLines.dropFirst().first { singleAmount(in: $0) != nil }
        let context: [String?] = [lines[plan.index], period?.proof, itemAmountLine, adjustedLines.first, paid.proof]
        var unique = Set<String>()
        let excerpt = context.compactMap { $0 }.filter { unique.insert($0).inserted }.joined(separator: " … ")
        return MailReceiptFacts(name: plan.name, excerpt: excerpt, invoiceReference: invoice,
                                workspaceIdentifier: workspace, periodStart: period?.start, periodEnd: period?.end,
                                cycle: serviceCycle, amountPaid: paid.money.amount, currency: paid.money.currency,
                                recurringPrice: included ? paid.money.amount : nil, previousPlan: previous,
                                isAdjusted: isAdjusted, isSubscriptionReceipt: subscription,
                                planLineAmount: subscription && paid.money.currency != "$" ? positiveLine?.amount : nil,
                                observedPeriodicLineAmount: observed, hasAdditionalItems: hasAdditionalItems)
    }

    private static func receiptLines(in body: String, expectedName: String?) -> [String] {
        let cleaned = body.replacingOccurrences(of: #"(?i)https?://[^\s<>)]+"#, with: "", options: .regularExpression)
        let identified = expectedName.map { NSRegularExpression.escapedPattern(for: $0) + "|" } ?? ""
        let product = #"(?:\#(identified)(?:Claude (?:Pro|Max|Team|Enterprise)|ChatGPT (?:Plus|Pro|Business|Team|Enterprise))(?: plan)?|(?:Max|Pro) plan)(?: [-–—] [^\n]{1,16}?)?\s+(?=qty\b|quantity\b|[$€£])"#
        let adjustment = #"(?:unused time on|remaining time on|proration for|credit applied)\b"#
        let summary = #"(?:subtotal|total excluding tax|vat|sales tax|tax|total|amount paid|total paid|payment received|importo pagato|totale pagato|montant payé|download receipt|download invoice)\b"#
        // Some email and PDF readers flatten the whole invoice table into a line.
        // Split at labelled fields and plans with item data, retaining the original words.
        let boundary = #"(?i)(?<!excluding)(?<!sales)[ \t]+(?=(?:\#(product)|\#(adjustment)|\#(summary)))"#
        return cleaned.replacingOccurrences(of: boundary, with: "\n", options: .regularExpression)
            .components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func isItemDetail(_ line: String, near date: Date) -> Bool {
        guard firstMatch(receiptSummary, in: line) == nil, firstMatch(adjustment, in: line) == nil,
              firstMatch(nonRecurring, in: line) == nil else { return false }
        let labelled = #"(?i)^(?:qty|quantity|unit price|billing period|service period|monthly subscription|annual subscription)\b"#
        return firstMatch(labelled, in: line) != nil || isStandaloneAmount(line) ||
            servicePeriod(in: line, near: date)?.proof == line
    }

    private static func validPlanSuffix(_ suffix: String) -> Bool {
        let text = suffix.trimmingCharacters(in: .whitespaces)
        return text.isEmpty || firstMatch(#"(?i)^(?:plan\b|subscription\b|[-–— (]|qty\b|quantity\b|monthly\b|annual(?:ly)?\b|yearly\b|weekly\b|per\s|[$€£]|(?:USD|EUR|GBP|CAD|AUD|NZD|CHF)\s|(?:US|CA|A|NZ)\$|\d)"#, in: text) != nil
    }

    private static let standaloneAmount = #"(?:(?:USD|EUR|GBP|CAD|AUD|NZD|CHF|US|CA|A|NZ)\s*)?[$€£0-9][0-9 .,−$€£-]*?(?:\s*(?:USD|EUR|GBP|CAD|AUD|NZD|CHF))?"#

    private static func isStandaloneAmount(_ text: String) -> Bool {
        firstMatch(#"(?i)^[−-]?\#(standaloneAmount)$"#, in: text) != nil && !amounts(in: text).isEmpty
    }

    private static func repeatedPayments(in lines: [String], paid: Money, declaredCurrency: String?) -> Set<Int> {
        let marker = #"(?i)^(?:date paid|paid(?: on)?)\b"#
        let dateLabel = #"(?i)^(?:paid(?: on)?|date paid)\s*:?$"#
        let month = #"(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)"#
        let date = #"\b(?:\d{4}-\d{1,2}-\d{1,2}|\d{1,2}/\d{1,2}/\d{2,4}|(?:\d{1,2} \#(month)|\#(month) \d{1,2})(?:,? \d{4})?)\b"#
        let item = #"(?i)\b(?:qty|quantity|unit price|subtotal|shipping|add[ -]on|fee)\b"#
        let merchantHeader = #"(?i)^receipt from [\p{L}\p{N}][\p{L}\p{M}\p{N} .,&’'()/-]{0,100}? (\#(standaloneAmount)) paid(?: on)? \#(date)"#
        let datedPayments = Set(lines.indices.filter { index in
            let line = lines[index]
            return firstMatch(marker, in: line) != nil && firstMatch("(?i)" + date, in: line) != nil &&
                firstMatch(item, in: line) == nil && firstMatch(receiptSummary, in: line) == nil
        })
        return Set(lines.indices.filter { index in
            let line = lines[index]
            guard singleAmount(in: line, declaredCurrency: declaredCurrency) == paid else { return false }
            if datedPayments.contains(index) { return true }
            if let header = firstMatch(merchantHeader, in: line),
               isStandaloneAmount(header[1]), singleAmount(in: header[1], declaredCurrency: declaredCurrency) == paid,
               amounts(in: line).count == 1, firstMatch(item, in: line) == nil,
               firstMatch(nonRecurring, in: line) == nil, firstMatch(adjustment, in: line) == nil {
                return true
            }
            if let paidWord = line.range(of: #"(?i)\bpaid\b"#, options: .regularExpression),
               isStandaloneAmount(String(line[..<paidWord.lowerBound]).trimmingCharacters(in: .whitespaces)) {
                return true
            }
            guard isStandaloneAmount(line) else { return false }
            return [-1, 1].contains { offset in
                let other = index + offset
                if datedPayments.contains(other) { return true }
                let farther = other + offset
                guard lines.indices.contains(other), lines.indices.contains(farther) else { return false }
                let dateOnly = "(?i)^" + date + "$"
                return (firstMatch(dateLabel, in: lines[other]) != nil && firstMatch(dateOnly, in: lines[farther]) != nil) ||
                    (firstMatch(dateOnly, in: lines[other]) != nil && firstMatch(dateLabel, in: lines[farther]) != nil)
            }
        })
    }

    private struct SummaryAmounts {
        var values: [Money] = []
        var rates: [Decimal] = []
        var rows: Set<Int> = []
        var complete = true
    }

    private static func summaryAmounts(_ label: String, in lines: [String], rows: Set<Int>, declaredCurrency: String?,
                                       allowsPercentage: Bool = false) -> SummaryAmounts {
        let percentage = #"(?<![\d.,])(\d{1,3}(?:[.,]\d{1,2})?)\s*%"#
        var summary = SummaryAmounts()
        for index in rows.sorted() where firstMatch(label, in: lines[index]) != nil {
            summary.rows.insert(index)
            let line = lines[index]
            let rates = allowsPercentage ? matches(percentage, in: line).compactMap {
                Decimal(string: $0[1].replacingOccurrences(of: ",", with: "."), locale: Locale(identifier: "en_US_POSIX"))
            } : []
            summary.rates.append(contentsOf: rates)
            let next = index + 1
            if !amounts(in: line).isEmpty {
                if let value = singleAmount(in: line, declaredCurrency: declaredCurrency) {
                    summary.values.append(value)
                } else {
                    summary.complete = false
                }
            } else if rows.contains(next), isStandaloneAmount(lines[next]),
                      let value = singleAmount(in: lines[next], declaredCurrency: declaredCurrency) {
                summary.rows.insert(next)
                summary.values.append(value)
            } else if rates.isEmpty {
                summary.complete = false
            }
        }
        return summary
    }

    private static func taxAmount(on net: Decimal, rate: Decimal) -> Decimal {
        var raw = net * rate / 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &raw, 2, .plain)
        return rounded
    }

    private static func identifier(_ label: String, lines: [String]) -> String? {
        let values = Set(lines.indices.compactMap { index -> String? in
            guard let match = firstMatch(label, in: lines[index]) else { return nil }
            let suffix = String(lines[index].dropFirst(match[0].count))
            let value = suffix.isEmpty && lines.indices.contains(index + 1) ? lines[index + 1] : suffix
            // Require a compact identifier with at least one numeral. Names, inbox
            // addresses and unlabelled text cannot serve as workspace identifiers.
            return firstMatch(#"(?i)^(?=[a-z0-9_-]*\d)[a-z0-9][a-z0-9_-]{2,79}(?=\s|$)"#, in: value)?[0]
        })
        return values.count == 1 ? values.first : nil
    }

    private static let dollarCode = #"USD|CAD|AUD|NZD"#

    private static func declaredCurrency(in text: String) -> String? {
        let labels = matches(#"(?im)\b(?:billing |payment )?currency\s*[:=]\s*(\#(dollarCode))\b"#, in: text)
        let codes = Set(labels.map { $0[1].uppercased() })
        return codes.count == 1 ? codes.first : nil
    }

    private static func singleAmount(in text: String, declaredCurrency: String? = nil) -> Money? {
        let qualifiers = matches(#"(?i)\$\s*\d[\d., ]*\s*\(?(\#(dollarCode))\b"#, in: text)
        let prefixes = matches(#"(?i)\b(\#(dollarCode))\s*\$\s*\d"#, in: text)
        let codes = Set((qualifiers + prefixes).map { $0[1].uppercased() } + [declaredCurrency].compactMap { $0 })
        let values = amounts(in: text).map { value in
            if value.currency == "$", codes.count == 1, let code = codes.first {
                return Money(amount: value.amount, currency: code)
            }
            return value
        }
        guard let first = values.first, values.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    private static func amounts(in text: String) -> [Money] {
        let currency = #"(?:US\$|CA\$|A\$|NZ\$|USD|EUR|GBP|CAD|AUD|NZD|CHF|[$€£])"#
        let number = #"(?:\d{1,3}(?:[., \u00A0\u202F]\d{3})+|\d+)(?:[.,]\d{1,2})?"#
        let pattern = #"(?i)(?<![\p{L}\d.,])([−-]?)\s*(?:(\#(currency))\s*([−-]?\#(number))|([−-]?\#(number))\s*(\#(currency)))(?![\p{L}\d]|[.,]\d)"#
        return matches(pattern, in: text).compactMap { captures in
            let unit = (captures[2].isEmpty ? captures[5] : captures[2]).uppercased()
            let code = ["€": "EUR", "£": "GBP", "US$": "USD", "CA$": "CAD", "A$": "AUD", "NZ$": "NZD"][unit] ?? unit
            var raw = (captures[3].isEmpty ? captures[4] : captures[3]).replacingOccurrences(of: " ", with: "")
            let negative = !captures[1].isEmpty || raw.hasPrefix("-") || raw.hasPrefix("−")
            if raw.hasPrefix("-") || raw.hasPrefix("−") { raw.removeFirst() }
            if let separator = raw.lastIndex(where: { $0 == "." || $0 == "," }),
               raw.distance(from: raw.index(after: separator), to: raw.endIndex) <= 2 {
                let whole = raw[..<separator].filter(\.isNumber)
                let fraction = raw[raw.index(after: separator)...]
                raw = whole + "." + fraction
            } else {
                raw = raw.filter(\.isNumber)
            }
            guard let amount = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
            return Money(amount: negative ? -amount : amount, currency: code)
        }
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private static func servicePeriod(in text: String, near date: Date) -> (start: Date, end: Date, proof: String)? {
        let month = #"(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)"#
        let endpoint = #"(?:(?:\d{1,2} \#(month)\.?|\#(month)\.? \d{1,2})(?:,? \d{4})?|\d{4}-\d{2}-\d{2})"#
        guard let match = firstMatch(#"(?i)\b(\#(endpoint))\s*(?:[–—-]|\bto\b|\bthrough\b)\s*(\#(endpoint))\b"#, in: text) else { return nil }
        let startYear = firstMatch(#"\b\d{4}\b"#, in: match[1]).flatMap { Int($0[0]) }
        let endYear = firstMatch(#"\b\d{4}\b"#, in: match[2]).flatMap { Int($0[0]) }
        let year = endYear ?? startYear ?? calendar.component(.year, from: date)
        guard var start = parseDate(match[1], year: year), var end = parseDate(match[2], year: year) else { return nil }
        if end < start {
            let priorStart = startYear == nil ? parseDate(match[1], year: year - 1) : nil
            let nextEnd = endYear == nil ? parseDate(match[2], year: year + 1) : nil
            switch (priorStart, nextEnd) {
            case let (prior?, next?):
                if abs(prior.timeIntervalSince(date)) < abs(start.timeIntervalSince(date)) {
                    start = prior
                } else {
                    end = next
                }
            case let (prior?, nil):
                start = prior
            case let (nil, next?):
                end = next
            case (nil, nil):
                return nil
            }
        }
        guard end > start else { return nil }
        return (start, end, match[0])
    }

    private static func parseDate(_ text: String, year: Int) -> Date? {
        let date = text.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: "")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.isLenient = false
        let hasYear = firstMatch(#"\b\d{4}\b"#, in: date) != nil
        for format in ["yyyy-MM-dd", "MMM d yyyy", "d MMM yyyy"] {
            formatter.dateFormat = format
            if let parsed = formatter.date(from: hasYear ? date : date + " " + String(year)) { return parsed }
        }
        return nil
    }

    private static func cycle(between start: Date, and end: Date) -> BillingCycle? {
        if calendar.dateComponents([.day], from: start, to: end).day == 7 { return .weekly }
        let from = calendar.dateComponents([.year, .month], from: start)
        let to = calendar.dateComponents([.year, .month], from: end)
        guard let fromYear = from.year, let fromMonth = from.month, let toYear = to.year, let toMonth = to.month else { return nil }
        let months = (toYear - fromYear) * 12 + toMonth - fromMonth
        guard [1, 3, 12, 24].contains(months), calendar.date(byAdding: .month, value: months, to: start) == end else { return nil }
        return BillingCycle.canonical(months: months)
    }

    private static let fourWeekTerms = #"(?i)\b(?:(?:every|each|per|first|alle?|chaque|tous les|toutes les|par|ogni|prim[eoia]|om de|elke|eerste)\s+(?:4|four|quatre|quattro|vier)\s+(?:weeks?|semaines?|settimane?|weken)|(?:4|quatre)\s+premières?\s+semaines|(?:4|four)[ -]weeks? (?:period|billing (?:period|cycle))|(?:every|each|per|ogni|alle?|tous les|om de|elke)\s+28\s+(?:days?|giorni|jours|dagen))\b|/\s*4\s*(?:weeks?|wk|semaines?|settimane?|weken)\b"#

    static func explicitCycle(in text: String) -> BillingCycle? {
        if firstMatch(fourWeekTerms, in: text) != nil { return .everyFourWeeks }
        for (cycle, signal): (BillingCycle, String) in [
            (.weekly, #"weekly|per week|every week|each week|à la semaine|a settimana"#),
            (.monthly, #"monthly|per month|every month|each month|mensile|mensuel(?:le)?|par mois|al mese|monatlich"#),
            (.quarterly, #"quarterly|per quarter|every quarter"#),
            (.yearly, #"yearly|annually|annual|per year|every year|each year|annuel(?:le)?|par an|all['’]anno|jährlich"#)
        ] where firstMatch("(?i)\\b(?:" + signal + ")\\b", in: text) != nil {
            return cycle
        }
        if firstMatch(#"(?i)/\s*(?:mo|month)\b"#, in: text) != nil { return .monthly }
        if firstMatch(#"(?i)/\s*(?:yr|year)\b"#, in: text) != nil { return .yearly }
        if firstMatch(#"(?i)/\s*(?:wk|week)\b"#, in: text) != nil { return .weekly }
        return nil
    }

    /// The caller has already grounded a membership signup. A first-period charge
    /// and an optional upgrade should never supply the ordinary membership rate.
    static func containsOrdinaryMembershipRate(_ line: String) -> Bool {
        let terms = #"(?i)\b(?:ongoing|recurring|regular|standard|thereafter|afterwards|renews? at|membership (?:fee|cost)|canone (?:ordinario|ricorrente)|quota (?:ordinaria|ricorrente)|in seguito|dopodiché|tarif (?:normal|standard)|cotisation (?:régulière|récurrente)|ensuite|par la suite|standaardtarief|regulier tarief|abonnementskosten|daarna)\b"#
        let introductory = #"(?i)\b(?:first|introductory|initial|prim[aoei]|premi(?:ère|er)s?|eerste|one[ -]time|registration|sign[ -]?up fee|activation|iscrizione|inscription|inschrijfkosten|discount|sconto|réduction|korting|upgrade|passa a|offre|promozione|aanbieding)\b"#
        return firstMatch(terms, in: line) != nil && firstMatch(introductory, in: line) == nil
    }

    static func membershipRate(in lines: [String]) -> RecurringQuote? {
        let declared = declaredCurrency(in: lines.joined(separator: "\n"))
        let rates = lines.indices.compactMap { index -> (Money?, String)? in
            let line = lines[index]
            guard containsOrdinaryMembershipRate(line) else { return nil }
            let splitRate = amounts(in: line).isEmpty && line.hasSuffix(":") && index + 1 < lines.count
            let proof = splitRate ? line + " " + lines[index + 1] : line
            guard containsOrdinaryMembershipRate(proof), explicitCycle(in: proof) == .everyFourWeeks,
                  !amounts(in: proof).isEmpty else { return nil }
            return (singleAmount(in: proof, declaredCurrency: declared), proof)
        }
        guard let (first, evidence) = rates.first, let value = first, value.amount > 0, value.currency != "$",
              rates.allSatisfy({ $0.0 == value }) else { return nil }
        return RecurringQuote(price: value.amount, currency: value.currency, cycle: .everyFourWeeks, evidence: evidence)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        matches(pattern, in: text).first
    }

    private static func matches(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (0..<match.numberOfRanges).map { index in
                Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
            }
        }
    }
}

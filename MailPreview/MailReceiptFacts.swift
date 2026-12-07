import Foundation
import OboloCore

/// Reads a structured subscription receipt ("<Name> plan" or "<Name> subscription" item, a settled
/// "Amount paid" line, an optional service period) without the model. Merchant-neutral: the
/// merchant comes from `MerchantResolver`, never from this reader.
struct MailReceiptFacts {
    /// The plan or subscription item as printed.
    let name: String
    let excerpt: String
    let cycle: BillingCycle?
    let amountPaid: Decimal
    let currency: String
    /// The plan this receipt moves away from, from a proration line ("Unused time on Basic plan after …").
    let previousPlan: String?
    /// Prorations, credits, discounts or negative lines change what was paid this time.
    let isAdjusted: Bool
    let isSubscriptionReceipt: Bool

    private struct Money: Equatable {
        let amount: Decimal
        let currency: String
    }

    private static let settlement = #"(?i)^(?:amount paid|total paid|payment received|you paid|importo pagato|totale pagato|montant payé)\b[: ]*"#
    private static let conflicts = #"(?i)\b(refunded|refund issued|cancelled|canceled|payment failed|declined|past due|free trial|upgrade to|special offer)\b"#
    private static let adjustment = #"(?i)\b(unused time on|remaining time on|prorat\w*|account credit|credit applied|discount|coupon)\b"#
    /// "Team plan", "Pro Annual plan": a named plan is a subscription item.
    private static let namedPlan = #"^((?:\p{Lu}|\p{N})[\p{L}\p{N}+&.'’-]*(?: [\p{L}\p{N}+&.'’-]+){0,3}) [Pp]lan\b"#
    private static let genericPlan = #"(?i)^([\p{L}\p{N}][\p{L}\p{N} .&’'+-]{1,60}?) subscription\b"#
    private static let receiptSummary = #"(?i)^(subtotal|total|amount paid|total paid|payment received|you paid|importo pagato|totale pagato|montant payé|vat|tax|sales tax)\b"#
    private static let nonRecurring = #"(?i)\b(?:promo(?:tion(?:al)?)?|(?:special|limited[ -]time) offer|introductory|first (?:month|year|(?:4|four)[ -]weeks?)|prim[eoia] 4 settimane|premières? 4 semaines|eerste 4 weken|(?:used|applied) Credits?|cart|one[ -]time(?: charge| purchase)?|add[ -]on|shipping|top[ -]?up|price changes? from|save (?:up to|\d)|starting at|as low as|subject to tax|(?:plus|excluding|before) tax|taxes not included)\b"#

    static func extract(in body: String, subject: String, sender: String, date: Date) -> MailReceiptFacts? {
        guard firstMatch(conflicts, in: subject) == nil else { return nil }
        let lines = receiptLines(in: body)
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
        let candidates = lines.indices.compactMap { index -> (index: Int, name: String, known: Bool)? in
            let line = lines[index]
            guard abs(index - paid.index) <= 35, firstMatch(adjustment, in: line) == nil else { return nil }
            if let plan = firstMatch(namedPlan, in: line), !["Your", "This", "Our", "The", "Payment"].contains(plan[1]),
               validPlanSuffix(String(line.dropFirst(plan[0].count))) {
                return (index, plan[1] + " plan", true)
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
        let itemLines = ([plan.index] + Array(following)).map { lines[$0] }
        let itemText = itemLines.joined(separator: " ")
        let preceding = plan.index > 0 ? lines[plan.index - 1] : ""
        let itemPeriod = servicePeriod(in: itemText, near: date)
        let beforeItem = amounts(in: preceding).isEmpty && firstMatch(adjustment, in: preceding) == nil ?
            servicePeriod(in: preceding, near: date) : nil
        let period = itemPeriod ?? beforeItem
        let explicit = statedCycle(in: itemText)
        let serviceCycle = explicit == .everyFourWeeks ? explicit :
            period.flatMap { cycle(between: $0.start, and: $0.end) } ?? explicit
        let nearbyRows = max(0, min(paid.index, plan.index) - 12)...min(lines.count - 1, max(paid.index, plan.index) + 10)
        let nearby = nearbyRows.map { lines[$0] }
        let adjustedLines = nearby.filter { firstMatch(adjustment, in: $0) != nil }
        // "Unused time on Basic plan after 3 Mar 2026": the plan being left, for any merchant.
        let previous = adjustedLines.lazy.compactMap { line -> String? in
            guard let change = firstMatch(#"(?i)\b(?:unused|remaining) time on (.+?)(?=\s+(?:after|from|since|until)\b|\s*\(|\s+[−-]?[$€£]|\s+[−-]?\d|\s*$)"#, in: line)
            else { return nil }
            let name = change[1].trimmingCharacters(in: .whitespaces)
            return sameName(name, plan.name) ? nil : name
        }.first
        let isAdjusted = !adjustedLines.isEmpty || nearby.contains { amounts(in: $0).contains { $0.amount < 0 } }
        let subscription = plan.known || serviceCycle != nil || singleAmount(in: itemText, declaredCurrency: declared) != nil
        let itemAmountLine = itemLines.dropFirst().first { singleAmount(in: $0) != nil }
        let context: [String?] = [lines[plan.index], period?.proof, itemAmountLine, adjustedLines.first, paid.proof]
        var unique = Set<String>()
        let excerpt = context.compactMap { $0 }.filter { unique.insert($0).inserted }.joined(separator: " … ")
        return MailReceiptFacts(name: plan.name, excerpt: excerpt, cycle: serviceCycle, amountPaid: paid.money.amount,
                                currency: paid.money.currency, previousPlan: previous, isAdjusted: isAdjusted,
                                isSubscriptionReceipt: subscription)
    }

    /// "Basic" and "Basic plan" name the same plan.
    private static func sameName(_ lhs: String, _ rhs: String) -> Bool {
        func key(_ value: String) -> String {
            value.lowercased().replacingRegex(#"\s+(?:plan|subscription)$"#, with: "")
        }
        return key(lhs) == key(rhs)
    }

    private static func receiptLines(in body: String) -> [String] {
        let cleaned = body.replacingRegex(#"(?i)https?://[^\s<>)]+"#, with: "")
        let product = #"(?-i:\p{Lu})[\p{L}\p{N}+&.'’-]*(?: [\p{L}\p{N}+&.'’-]+){0,2} (?:plan|subscription)(?: [-–—] [^\n]{1,16}?)?\s+(?=qty\b|quantity\b|[$€£])"#
        let adjustment = #"(?:unused time on|remaining time on|proration for|credit applied)\b"#
        let summary = #"(?:subtotal|total excluding tax|vat|sales tax|tax|total|amount paid|total paid|payment received|importo pagato|totale pagato|montant payé|download receipt|download invoice)\b"#
        // Some email and PDF readers flatten the whole invoice table into a line.
        // Split at labelled fields and plans with item data, retaining the original words.
        let boundary = #"(?i)(?<!excluding)(?<!sales)[ \t]+(?=(?:\#(product)|\#(adjustment)|\#(summary)))"#
        return cleaned.replacingRegex(boundary, with: "\n")
            .components(separatedBy: .newlines)
            .map { $0.replacingRegex(#"\s+"#, with: " ").trimmingCharacters(in: .whitespaces) }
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
            if let paidWord = line.regexRange(#"(?i)\bpaid\b"#),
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

    private static func statedCycle(in text: String) -> BillingCycle? {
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

    private static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        MailRegex.firstMatch(pattern, in: text)
    }

    private static func matches(_ pattern: String, in text: String) -> [[String]] {
        MailRegex.matches(pattern, in: text)
    }
}

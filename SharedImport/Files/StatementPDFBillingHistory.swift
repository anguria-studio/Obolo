import Foundation

extension StatementPDFParser {
    // MARK: - SaaS / Account Billing History Table Fallback

    private enum BillingStatus { case paid, refunded, skipped }

    private struct BillingHistoryCandidate {
        let row: PositionedRow
        let date: Date
        let dateRange: NSRange
        let dateMinX: Double
        let dateMaxX: Double
        let money: MoneyHit
        let status: BillingStatus?
        let statusRange: NSRange?
        let statusMaxX: Double?
    }

    private static let paidStatusWords: Set<String> = [
        "paid", "pagato", "pagata", "paye", "bezahlt", "pagado", "betaald",
        "completed", "succeeded", "charged", "billed", "settled",
    ]
    private static let refundedStatusWords: Set<String> = [
        "refunded", "rimborsato", "rembourse", "erstattet", "reembolsado",
    ]
    private static let skippedStatusWords: Set<String> = [
        "failed", "unpaid", "void", "canceled", "cancelled", "pending", "open", "declined", "expired",
    ]

    private static let billingHistoryHeadingRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(?:transaction history|billing history|invoice history|payment history|order history|past transactions|past invoices|storico pagamenti|storico fatture|historique de facturation|rechnungsverlauf)\b"#
    )
    private static let embeddedNumericDateRegex = try! NSRegularExpression(
        pattern: #"(?<![\d./-])(\d{1,2})([./-])(\d{1,2})\2(\d{2,4})(?![\d./-])"#
    )
    private static let embeddedISODateRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)(\d{4})-(\d{2})-(\d{2})(?!\d)"#
    )
    private static let embeddedMonthFirstDateRegex = try! NSRegularExpression(
        pattern: #"\b([a-z]{3,9})\.?\s+(\d{1,2})(?:st|nd|rd|th)?(?:,?\s+(\d{4}))\b"#
    )
    private static let embeddedDayFirstDateRegex = try! NSRegularExpression(
        pattern: #"\b(\d{1,2})(?:st|nd|rd|th)?\.?\s+([a-z]{3,9})\.?\s+(\d{4})\b"#
    )
    private static let billingURLDomainRegex = try! NSRegularExpression(
        pattern: #"(?i)\b([a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?\.(?:com|ai|io|app|co|org|net|dev|so|tv|de|fr|it|es|nl|uk|eu))(?:/[^\s]*)?(?:settings|billing|account|invoices|payments|subscriptions|plans?|orders)\b"#
    )
    private static let genericURLDomainRegex = try! NSRegularExpression(
        pattern: #"(?i)\b([a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?\.(?:com|ai|io|app|co|org|net|dev|so|tv|de|fr|it|es|nl|uk|eu))/[^\s]+"#
    )

    /// Parses SaaS / merchant account billing history tables (e.g. ChatGPT, Claude, Stripe Portal,
    /// GitHub, Netflix, Apple billing screens) where rows carry a date anywhere on the line, a
    /// positive billed amount, and explicit payment-status pills (`Paid`, `Refunded`, `Failed`) or
    /// a clear billing-history header. Strips browser sidebars and right-hand action buttons via
    /// token X-coordinate geometry.
    static func parseBillingHistory(
        rows: [PositionedRow],
        fallbackCurrency: String?
    ) -> StatementCSVParser.ParsedStatement? {
        guard rows.count >= 2 else { return nil }

        let periodContext = detectPeriodAndCurrency(in: rows)
        let activeCurrency = periodContext.currency ?? fallbackCurrency?.uppercased()
        let dateOrder = inferEmbeddedNumericDateOrder(in: rows, currency: activeCurrency)
        let portalDomain = detectPortalDomain(in: rows)
        let hasHeader = rows.prefix(25).contains { row in
            let ns = row.text as NSString
            return billingHistoryHeadingRegex.firstMatch(in: row.text, range: NSRange(location: 0, length: ns.length)) != nil
        }

        var candidates: [BillingHistoryCandidate] = []
        candidates.reserveCapacity(rows.count)

        for row in rows {
            guard let dateHit = findEmbeddedDate(in: row, dateOrder: dateOrder) else { continue }
            let moneyHits = extractMoneyTokens(in: row).filter { hit in
                NSIntersectionRange(hit.range, dateHit.range).length == 0
            }
            // Prefer an amount with an explicit currency symbol/code ("$122.00", "€24.40").
            guard let money = moneyHits.first(where: { $0.currency != nil }) ?? moneyHits.first else {
                continue
            }
            let statusHit = findStatusToken(in: row, excluding: [dateHit.range, money.range])
            candidates.append(BillingHistoryCandidate(
                row: row,
                date: dateHit.date,
                dateRange: dateHit.range,
                dateMinX: dateHit.minX,
                dateMaxX: dateHit.maxX,
                money: money,
                status: statusHit?.status,
                statusRange: statusHit?.range,
                statusMaxX: statusHit?.maxX
            ))
        }

        // Fail-closed: require at least 2 rows with an explicit payment-status pill (Paid/Refunded/Failed),
        // OR at least 3 rows with explicit-currency amounts under a clear billing-history heading.
        let statusRows = candidates.filter { $0.status != nil }
        let allCurrencyMarked = !candidates.isEmpty && candidates.allSatisfy { $0.money.currency != nil }
        guard statusRows.count >= 2 || (hasHeader && candidates.count >= 3 && allCurrencyMarked) else {
            return nil
        }

        // If we have >= 2 rows with explicit status, keep only rows with a status (or currency-marked
        // rows aligned with the same date column so stray browser tabs never sneak in).
        let validRows: [BillingHistoryCandidate]
        let medianDateX: Double
        if statusRows.count >= 2 {
            let dateXs = statusRows.map(\.dateMinX).sorted()
            medianDateX = dateXs[dateXs.count / 2]
            validRows = candidates.filter { $0.status != nil || abs($0.dateMinX - medianDateX) <= 35 }
        } else {
            let dateXs = candidates.map(\.dateMinX).sorted()
            medianDateX = dateXs[dateXs.count / 2]
            validRows = candidates
        }

        // Determine whether this table actually has a Description/Plan column to the left of Date,
        // or whether Date is Column 1 (e.g. Claude's "Date | Total | Status | Actions") where any
        // tokens left of Date belong to a browser/settings sidebar.
        let useLeftColumn = billingHistoryHasLeftDescriptionColumn(
            rows: rows,
            validRows: validRows,
            medianDateX: medianDateX
        )

        var transactions: [StatementCSVParser.Transaction] = []
        transactions.reserveCapacity(validRows.count)
        var skippedRows = 0
        var rowCounter = 1
        var seenCurrency: String?

        for candidate in validRows {
            if candidate.status == .skipped {
                skippedRows += 1
                continue
            }
            guard candidate.money.amount > 0 else {
                skippedRows += 1
                continue
            }
            let desc = extractBillingHistoryDescription(
                for: candidate,
                allowLeftColumn: useLeftColumn,
                fallbackDomain: portalDomain
            )
            guard !desc.isEmpty, !isNonTransactionDescription(desc) else {
                skippedRows += 1
                continue
            }

            let direction: StatementCSVParser.Direction = candidate.status == .refunded ? .credit : .debit
            let currency = candidate.money.currency ?? activeCurrency
            if seenCurrency == nil { seenCurrency = currency }

            transactions.append(StatementCSVParser.Transaction(
                rowNumber: rowCounter,
                date: candidate.date,
                rawDescription: desc,
                rawDetails: nil,
                amount: candidate.money.amount,
                currency: currency,
                direction: direction,
                typeLabel: candidate.status == .refunded ? "Refund" : "Paid",
                reference: nil,
                pageNumber: candidate.row.page
            ))
            rowCounter += 1
        }

        guard !transactions.isEmpty else { return nil }
        return StatementCSVParser.ParsedStatement(
            transactions: transactions,
            inferredCurrency: seenCurrency ?? activeCurrency,
            skippedRows: skippedRows
        )
    }

    // MARK: - Column & Sidebar Disambiguation

    /// Returns true only when the billing table genuinely has a description/plan column to the left
    /// of the Date column (e.g. "ChatGPT Pro 100 | 11/25/2026 | Paid | $122.00"), and false when
    /// Date is Column 1 (e.g. "Date | Total | Status | Actions") or left-side tokens are sparse/unaligned
    /// sidebar navigation items.
    private static func billingHistoryHasLeftDescriptionColumn(
        rows: [PositionedRow],
        validRows: [BillingHistoryCandidate],
        medianDateX: Double
    ) -> Bool {
        guard !validRows.isEmpty else { return false }

        let topRowY = validRows.map(\.row.y).max() ?? 0
        let descHeaderWords: Set<String> = [
            "description", "plan", "item", "product", "service", "merchant", "subscription",
            "descrizione", "servizio", "prodotto", "details", "name", "memo",
        ]
        let rightHeaderWords: Set<String> = [
            "total", "amount", "price", "status", "actions", "action", "invoice", "receipt",
            "importo", "totale", "stato", "azioni", "betrag", "montant",
        ]
        for row in rows where row.y > topRowY && row.y - topRowY <= 45 {
            let dateHeader = row.tokens.first { tok in
                let w = tok.text.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
                return (w == "date" || w == "data" || w == "datum" || w == "fecha")
                    && abs(tok.minX - medianDateX) <= 30
            }
            guard let dateHeader else { continue }
            let hasRightHeader = row.tokens.contains { tok in
                guard tok.minX > dateHeader.maxX else { return false }
                let w = tok.text.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
                return rightHeaderWords.contains(w)
            }
            if hasRightHeader {
                return row.tokens.contains { tok in
                    guard tok.maxX < dateHeader.minX - 5 else { return false }
                    let w = tok.text.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
                    return descHeaderWords.contains(w)
                }
            }
        }

        // Without an explicit header, require left-side clusters to be present on >= 75% of rows
        // AND aligned to a single consistent column X (within ±20pt of their median minX).
        var clusterMinXs: [Double] = []
        clusterMinXs.reserveCapacity(validRows.count)
        for candidate in validRows {
            if let cluster = extractLeftTokenCluster(for: candidate) {
                clusterMinXs.append(cluster.minX)
            }
        }
        guard Double(clusterMinXs.count) / Double(validRows.count) >= 0.75 else { return false }
        let sortedXs = clusterMinXs.sorted()
        let medianLeftX = sortedXs[sortedXs.count / 2]
        let alignedCount = clusterMinXs.filter { abs($0 - medianLeftX) <= 20 }.count
        return Double(alignedCount) / Double(clusterMinXs.count) >= 0.75
    }

    private static func extractLeftTokenCluster(for candidate: BillingHistoryCandidate) -> (minX: Double, text: String)? {
        let excluded = [candidate.dateRange, candidate.money.range, candidate.statusRange].compactMap { $0 }
        let leftLimit = min(candidate.dateMinX, candidate.money.minX)
        let leftTokens = candidate.row.tokens.filter { token in
            token.maxX <= leftLimit - 2 && !excluded.contains(where: { NSIntersectionRange($0, token.range).length > 0 })
        }.sorted { $0.minX < $1.minX }
        guard !leftTokens.isEmpty else { return nil }

        var kept: [PositionedToken] = [leftTokens[leftTokens.count - 1]]
        for idx in stride(from: leftTokens.count - 2, through: 0, by: -1) {
            let gap = kept[0].minX - leftTokens[idx].maxX
            if gap > 35.0 { break }
            kept.insert(leftTokens[idx], at: 0)
        }
        let text = stripActionChrome(kept.map(\.text).joined(separator: " "))
        guard !text.isEmpty else { return nil }
        return (kept[0].minX, text)
    }

    // MARK: - Embedded Date, Status, Description & Portal Domain

    private static func inferEmbeddedNumericDateOrder(in rows: [PositionedRow], currency: String?) -> DateOrder {
        var dmyProof = 0
        var mdyProof = 0
        for row in rows {
            let ns = row.text as NSString
            for m in embeddedNumericDateRegex.matches(in: row.text, range: NSRange(location: 0, length: ns.length)) {
                if let a = Int(ns.substring(with: m.range(at: 1))),
                   let b = Int(ns.substring(with: m.range(at: 3))) {
                    if a > 12 && b <= 12 { dmyProof += 1 }
                    if b > 12 && a <= 12 { mdyProof += 1 }
                }
            }
        }
        if dmyProof > mdyProof { return .dmy }
        if mdyProof > dmyProof { return .mdy }
        return currency == "USD" ? .mdy : .dmy
    }

    private static func findEmbeddedDate(
        in row: PositionedRow,
        dateOrder: DateOrder
    ) -> (date: Date, range: NSRange, minX: Double, maxX: Double)? {
        let text = row.text
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        func bounds(for range: NSRange) -> (Double, Double) {
            let overlapping = row.tokens.filter { NSIntersectionRange($0.range, range).length > 0 }
            if let minX = overlapping.map(\.minX).min(), let maxX = overlapping.map(\.maxX).max() {
                return (minX, maxX)
            }
            let (minX, midX) = xPosition(for: range, in: row)
            return (minX, midX)
        }

        // 1. ISO: 2026-11-25
        if let m = embeddedISODateRegex.firstMatch(in: text, range: fullRange),
           let y = Int(ns.substring(with: m.range(at: 1))),
           let mo = Int(ns.substring(with: m.range(at: 2))),
           let d = Int(ns.substring(with: m.range(at: 3))),
           let date = StatementCSVParser.makeDate(year: y, month: mo, day: d) {
            let (minX, maxX) = bounds(for: m.range)
            return (date, m.range, minX, maxX)
        }

        // 2. Numeric with year: 11/25/2026, 25/11/2026, 25.11.2026
        if let m = embeddedNumericDateRegex.firstMatch(in: text, range: fullRange),
           let a = Int(ns.substring(with: m.range(at: 1))),
           let b = Int(ns.substring(with: m.range(at: 3))),
           let rawY = Int(ns.substring(with: m.range(at: 4))) {
            let (d, mo): (Int, Int) = dateOrder == .mdy ? (b, a) : (a, b)
            let y = rawY < 100 ? 2000 + rawY : rawY
            if let date = StatementCSVParser.makeDate(year: y, month: mo, day: d) {
                let (minX, maxX) = bounds(for: m.range)
                return (date, m.range, minX, maxX)
            }
        }

        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let foldedNS = folded as NSString
        let foldedRange = NSRange(location: 0, length: foldedNS.length)

        // 3. Month-first text: "Nov 25, 2026"
        if let m = embeddedMonthFirstDateRegex.firstMatch(in: folded, range: foldedRange),
           let mo = StatementCSVParser.monthLookup[foldedNS.substring(with: m.range(at: 1))],
           let d = Int(foldedNS.substring(with: m.range(at: 2))),
           let y = Int(foldedNS.substring(with: m.range(at: 3))),
           let date = StatementCSVParser.makeDate(year: y, month: mo, day: d) {
            let (minX, maxX) = bounds(for: m.range)
            return (date, m.range, minX, maxX)
        }

        // 4. Day-first text: "25 Nov 2026"
        if let m = embeddedDayFirstDateRegex.firstMatch(in: folded, range: foldedRange),
           let d = Int(foldedNS.substring(with: m.range(at: 1))),
           let mo = StatementCSVParser.monthLookup[foldedNS.substring(with: m.range(at: 2))],
           let y = Int(foldedNS.substring(with: m.range(at: 3))),
           let date = StatementCSVParser.makeDate(year: y, month: mo, day: d) {
            let (minX, maxX) = bounds(for: m.range)
            return (date, m.range, minX, maxX)
        }

        return nil
    }

    private static func findStatusToken(
        in row: PositionedRow,
        excluding ranges: [NSRange]
    ) -> (status: BillingStatus, range: NSRange, maxX: Double)? {
        for token in row.tokens {
            if ranges.contains(where: { NSIntersectionRange($0, token.range).length > 0 }) { continue }
            let word = token.text
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            if paidStatusWords.contains(word) { return (.paid, token.range, token.maxX) }
            if refundedStatusWords.contains(word) { return (.refunded, token.range, token.maxX) }
            if skippedStatusWords.contains(word) { return (.skipped, token.range, token.maxX) }
        }
        return nil
    }

    private static func extractBillingHistoryDescription(
        for candidate: BillingHistoryCandidate,
        allowLeftColumn: Bool,
        fallbackDomain: String?
    ) -> String {
        let excluded = [candidate.dateRange, candidate.money.range, candidate.statusRange].compactMap { $0 }

        // 1. Prefer tokens to the left of the date/money columns only when the table has a real
        // left description column (not a browser/settings sidebar beside a Date-first table).
        if allowLeftColumn, let cluster = extractLeftTokenCluster(for: candidate) {
            return cluster.text
        }

        // 2. Otherwise check tokens to the right of the date/money/status columns (e.g. Stripe Portal:
        // "Nov 25, 2026 | $20.00 | Paid | Cursor Pro"), excluding action chrome ("Expense this", "Download PDF").
        let rightStart = max(candidate.dateMaxX, candidate.money.minX, candidate.statusMaxX ?? 0)
        let rightTokens = candidate.row.tokens.filter { token in
            token.minX >= rightStart + 2 && !excluded.contains(where: { NSIntersectionRange($0, token.range).length > 0 })
        }.sorted { $0.minX < $1.minX }

        if !rightTokens.isEmpty {
            var kept: [PositionedToken] = [rightTokens[0]]
            for idx in 1..<rightTokens.count {
                let gap = rightTokens[idx].minX - kept[kept.count - 1].maxX
                if gap > 45.0 { break }
                kept.append(rightTokens[idx])
            }
            let joined = stripActionChrome(kept.map(\.text).joined(separator: " "))
            if !joined.isEmpty { return joined }
        }

        // 3. Fallback to the browser URL-bar domain when rows carry no plan/merchant label.
        return fallbackDomain ?? ""
    }

    private static func stripActionChrome(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: " >›→•·|"))
        let lower = trimmed.lowercased()
        let exactChrome: Set<String> = [
            "expense this", "view", "view invoice", "view receipt", "download", "download pdf",
            "download invoice", "download receipt", "receipt", "invoice", "pdf", "details",
            "manage", "open", "get receipt", "print",
        ]
        if exactChrome.contains(lower) { return "" }
        let chromePrefixes = [
            "download pdf", "download invoice", "download receipt", "view invoice",
            "view receipt", "expense this", "get receipt", "print invoice",
        ]
        if chromePrefixes.contains(where: { lower.hasPrefix($0) }) { return "" }
        return trimmed
    }

    private static func detectPortalDomain(in rows: [PositionedRow]) -> String? {
        for row in rows.prefix(12) {
            let ns = row.text as NSString
            if let m = billingURLDomainRegex.firstMatch(in: row.text, range: NSRange(location: 0, length: ns.length)) {
                return ns.substring(with: m.range(at: 1)).lowercased()
            }
        }
        for row in rows.prefix(4) {
            let ns = row.text as NSString
            if let m = genericURLDomainRegex.firstMatch(in: row.text, range: NSRange(location: 0, length: ns.length)) {
                return ns.substring(with: m.range(at: 1)).lowercased()
            }
        }
        return nil
    }
}

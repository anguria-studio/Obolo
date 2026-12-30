import Foundation
import OboloCore

/// Parses screenshots and scanned PDFs of subscription-management lists — such as iOS/macOS
/// App Store "Subscriptions" (`Active` / `Inactive` / `Options`) and Google Play "Subscriptions" —
/// into `MailEvidence` items ready for `SubscriptionLedger`.
///
/// Strictly fail-closed:
/// - Requires explicit renewal anchor lines (`Renews <date>`, `Si rinnova il <date>`, etc.)
///   paired with a subscription-list header (or ≥ 2 renewal cards when scrolled past the header).
/// - Stops immediately at `Inactive` / `Expired` / `Canceled` / `Options` sections so expired
///   plans and upsell banners (e.g. Apple One) are never proposed as active subscriptions.
enum SubscriptionListParser {
    struct Item: Sendable, Equatable {
        let index: Int
        let page: Int
        let rawTitle: String
        let merchantName: String
        let product: String?
        let amount: Decimal?
        let currency: String?
        let cycle: BillingCycle?
        let nextChargeDate: Date
        let anchorLine: String
    }

    struct ParsedList: Sendable, Equatable {
        let channel: MailEvidence.Channel
        let items: [Item]
        let referenceDate: Date
    }

    private static let isoRenewalDateRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)(\d{4})-(\d{2})-(\d{2})(?!\d)"#
    )
    private static let dayFirstRenewalDateRegex = try! NSRegularExpression(
        pattern: #"(?<![\d.,])(\d{1,2})(?:st|nd|rd|th)?\.?\s+(?:de\s+)?([a-z]{3,10})\.?(?:\s+(?:de\s+)?(\d{4}))?\b"#
    )
    private static let monthFirstRenewalDateRegex = try! NSRegularExpression(
        pattern: #"\b([a-z]{3,10})\.?\s+(\d{1,2})(?:st|nd|rd|th)?(?:,?\s+(\d{4}))?\b"#
    )
    private static let numericRenewalDateRegex = try! NSRegularExpression(
        pattern: #"(?<![\d./-])(\d{1,2})([./-])(\d{1,2})\2(\d{2,4})(?![\d./-])"#
    )
    private static let byBrandTitleRegex = try! NSRegularExpression(
        pattern: #"(?i)^.+?\s+by\s+([A-Za-z0-9][A-Za-z0-9 .&+-]{1,30})$"#
    )

    // MARK: - Parse Entry Point

    struct ActiveScreen {
        let count: Int
        let complete: Bool
        let lastRowY: Double
        let sectionEndY: Double?

        /// Both readings use the same image coordinates, with Y increasing upward.
        /// A later heading (e.g. Options after a missed Inactive) must not extend
        /// the active section into rows the original reading placed outside it.
        func canReplace(_ original: ActiveScreen) -> Bool {
            guard count >= original.count else { return false }
            guard let endY = original.sectionEndY else { return true }
            return sectionEndY != nil && lastRowY > endY
        }
    }

    /// Only prefer fast OCR over the regular pass on an explicit subscription
    /// screen. A receipt can also mention upcoming renewals. Extra rows or a
    /// missing price warrant a second look before accepting the fast reading.
    static func activeScreen(rows: [StatementPDFParser.PositionedRow]) -> ActiveScreen? {
        guard let active = rows.prefix(8).firstIndex(where: { isActiveSectionHeader($0.text) }),
              rows[..<active].contains(where: { isSubscriptionScreenHeader($0.text) }),
              let list = parse(rows: rows) else { return nil }
        // Match the same normalized section headings used by parse (e.g. ¡nactive).
        let cards = rows.dropFirst(active + 1).prefix { !isStopSectionHeader(normalizeOCRGlyphs($0.text)) }
        guard let last = cards.last else { return nil }
        let sectionEndY = cards.endIndex < rows.endIndex ? rows[cards.endIndex].y : nil
        // Each full card has a title, a plan with its price, and a renewal line.
        let complete = cards.count == 3 * list.items.count && list.items.allSatisfy {
            $0.product != nil && $0.amount != nil && $0.currency != nil
        }
        return ActiveScreen(count: list.items.count, complete: complete, lastRowY: last.y, sectionEndY: sectionEndY)
    }

    /// Parses Vision OCR or PDFKit `PositionedRow`s from a subscription-list screen.
    /// Returns `nil` when the document is not a recognizable subscription list.
    static func parse(
        rows: [StatementPDFParser.PositionedRow],
        referenceDate: Date = Date(),
        fallbackCurrency: String? = nil
    ) -> ParsedList? {
        guard rows.count >= 3 else { return nil }

        let normalizedRows = rows.map { row in
            StatementPDFParser.PositionedRow(
                page: row.page,
                y: row.y,
                minX: row.minX,
                maxX: row.maxX,
                text: normalizeOCRGlyphs(row.text),
                tokens: row.tokens.map { tok in
                    StatementPDFParser.PositionedToken(
                        text: normalizeOCRGlyphs(tok.text),
                        minX: tok.minX,
                        maxX: tok.maxX,
                        range: tok.range
                    )
                }
            )
        }

        let hasScreenHeader = normalizedRows.prefix(8).contains { isSubscriptionScreenHeader($0.text) }
        let activeHeaderIdx = normalizedRows.firstIndex { isActiveSectionHeader($0.text) }
        let stopSectionIdx = normalizedRows.enumerated().first { idx, row in
            if let activeHeaderIdx, idx <= activeHeaderIdx { return false }
            return isStopSectionHeader(row.text)
        }?.offset

        // Slice strictly to the active region: after `Active` (when present) and strictly before
        // `Inactive` / `Expired` / `Options`.
        let startIdx = activeHeaderIdx.map { $0 + 1 } ?? 0
        let endIdx = stopSectionIdx ?? normalizedRows.count
        guard startIdx < endIdx else { return nil }
        let activeRows = Array(normalizedRows[startIdx..<endIdx])

        let refDay = StatementCSVParser.gmtCalendar.startOfDay(for: referenceDate)

        // Find all renewal anchor lines inside the active region.
        var anchors: [(localIdx: Int, date: Date, line: String)] = []
        for (idx, row) in activeRows.enumerated() {
            if let renewalDate = parseRenewalAnchorDate(in: row.text, referenceDay: refDay) {
                anchors.append((idx, renewalDate, row.text))
            }
        }

        // Fail-closed gate: require either a recognizable Subscriptions/Active header with ≥ 1
        // renewal card, OR ≥ 2 renewal cards (for scrolled screenshots where the header is off-screen).
        guard !anchors.isEmpty else { return nil }
        let hasListContext = hasScreenHeader || activeHeaderIdx != nil || stopSectionIdx != nil
        guard hasListContext || anchors.count >= 2 else { return nil }

        let channel = detectChannel(in: normalizedRows, hasAppStoreSections: activeHeaderIdx != nil && stopSectionIdx != nil)

        var items: [Item] = []
        items.reserveCapacity(anchors.count)

        for (anchorPos, anchor) in anchors.enumerated() {
            let lowerBound = anchorPos > 0 ? anchors[anchorPos - 1].localIdx + 1 : 0
            // Walk up to 2 lines above the `Renews …` anchor, staying within the same visual card.
            var cardAbove: [StatementPDFParser.PositionedRow] = []
            var prevY = activeRows[anchor.localIdx].y
            var cursor = anchor.localIdx - 1
            while cursor >= lowerBound && cardAbove.count < 2 {
                let candidate = activeRows[cursor]
                if isSubscriptionScreenHeader(candidate.text) || isActiveSectionHeader(candidate.text) {
                    break
                }
                if isActionChromeLine(candidate.text) {
                    cursor -= 1
                    continue
                }
                let gap = candidate.y - prevY
                // Within one card, lines are tightly spaced (~18–45pt); between cards or headers, gaps jump > 58pt.
                if gap > 58 && !cardAbove.isEmpty { break }
                if gap > 75 { break }
                cardAbove.insert(candidate, at: 0)
                prevY = candidate.y
                cursor -= 1
            }

            guard !cardAbove.isEmpty else { continue }

            // Extract price/currency and explicit cycle from the card lines (middle line first, then anchor, then title).
            var amount: Decimal?
            var currency: String?
            var cycle: BillingCycle?
            var cleanedLines: [String] = []

            for line in cardAbove {
                let extracted = extractMoneyAndStrip(from: line.text)
                if amount == nil, let foundAmount = extracted.amount {
                    amount = foundAmount
                    currency = extracted.currency ?? fallbackCurrency?.uppercased()
                }
                if cycle == nil {
                    cycle = detectExplicitCycle(in: line.text)
                }
                if !extracted.remainder.isEmpty {
                    cleanedLines.append(extracted.remainder)
                }
            }

            // Also check the anchor line itself (Google Play puts price/cycle on the renewal line).
            if amount == nil {
                let fromAnchor = extractMoneyAndStrip(from: anchor.line)
                if let foundAmount = fromAnchor.amount {
                    amount = foundAmount
                    currency = fromAnchor.currency ?? fallbackCurrency?.uppercased()
                }
            }
            if cycle == nil {
                cycle = detectExplicitCycle(in: anchor.line)
            }

            guard let rawTitle = cleanedLines.first, !rawTitle.isEmpty else { continue }
            let rawProduct = cleanedLines.count >= 2 ? cleanedLines[1] : nil
            let merchantName = refineMerchantName(title: rawTitle, product: rawProduct)

            items.append(Item(
                index: items.count + 1,
                page: activeRows[anchor.localIdx].page,
                rawTitle: rawTitle,
                merchantName: merchantName,
                product: rawProduct,
                amount: amount,
                currency: currency,
                cycle: cycle,
                nextChargeDate: anchor.date,
                anchorLine: anchor.line
            ))
        }

        guard !items.isEmpty else { return nil }
        return ParsedList(channel: channel, items: items, referenceDate: refDay)
    }

    // MARK: - MailEvidence Conversion

    /// Converts a parsed subscription list into `MailEvidence` items reconciled against `catalog`.
    static func evidence(
        from list: ParsedList,
        fileKey: String,
        fileName: String,
        fileKind: FileSource.Kind,
        sourceURL: URL?,
        catalog: ServiceCatalog = .bundled
    ) -> [MailEvidence] {
        var output: [MailEvidence] = []
        output.reserveCapacity(list.items.count)

        for item in list.items {
            // Reconcile against catalog using merchant name, product, and raw title.
            let catalogHit = catalog.reconcile(name: item.merchantName, product: item.product)
            let domain = catalogHit.domain ?? catalog.domain(for: item.rawTitle, product: item.product)
            let senderHint = domain.map { "billing@\($0)" } ?? ""

            let canonicalName: String
            if let service = catalogHit.service {
                let rawKey = ServiceCatalog.brandKey(item.merchantName)
                let serviceKey = ServiceCatalog.brandKey(service.name)
                canonicalName = rawKey.hasPrefix(serviceKey) ? service.name : item.merchantName
            } else {
                canonicalName = item.merchantName
            }

            let resolved = MerchantResolver.identity(named: canonicalName, sender: senderHint)
            let readable = MerchantResolver.readable(resolved.name)
            let finalName = readable.isEmpty ? canonicalName : readable
            let merchant = MerchantIdentity(
                name: finalName,
                key: resolved.key,
                domain: resolved.domain ?? domain
            )

            let excerptParts = [item.product, item.anchorLine].compactMap { $0 }.filter { !$0.isEmpty }
            let excerpt = excerptParts.joined(separator: " · ")

            output.append(MailEvidence(
                messageID: "\(fileKey)#sub-\(item.index)",
                date: list.referenceDate,
                channel: list.channel,
                merchant: merchant,
                product: item.product,
                kind: .upcomingCharge,
                certainty: .stated,
                amount: item.amount,
                currency: item.currency,
                statedCycle: item.cycle,
                nextChargeDate: item.nextChargeDate,
                excerpt: excerpt.isEmpty ? item.rawTitle : excerpt,
                subject: item.rawTitle,
                sourceURL: sourceURL,
                file: FileSource(name: fileName, kind: fileKind, page: fileKind == .pdf ? item.page : nil, row: nil)
            ))
        }
        return output
    }

    // MARK: - Headers & Channel Detection

    private static func isSubscriptionScreenHeader(_ text: String) -> Bool {
        let lower = folded(text)
            .trimmingCharacters(in: CharacterSet(charactersIn: " <‹←>›•·"))
        let titles = [
            "subscriptions", "your subscriptions", "manage subscriptions",
            "payments and subscriptions", "payments & subscriptions",
            "abbonamenti", "i tuoi abbonamenti", "pagamenti e abbonamenti",
            "abonnements", "vos abonnements", "paiements et abonnements",
            "abos", "zahlungen und abos", "suscripciones", "tus suscripciones", "pagos y suscripciones",
            "abonnementen", "assinaturas",
        ]
        return titles.contains { lower == $0 || lower.hasSuffix(" " + $0) }
    }

    private static func isActionChromeLine(_ text: String) -> Bool {
        let lower = folded(text)
        let actions: Set<String> = [
            "manage", "gestisci", "gerer", "verwalten", "administrar", "beheren", "gerenciar",
            "resubscribe", "renew", "cancel", "remove", "details", "view",
        ]
        return actions.contains(lower)
    }

    private static func isActiveSectionHeader(_ text: String) -> Bool {
        let words = folded(text).split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first, words.count <= 4 else { return false }
        let activeWords: Set<String> = ["active", "attivi", "attive", "actifs", "actives", "aktiv", "aktive", "activas", "activos", "actief", "ativas"]
        return activeWords.contains(first)
    }

    private static func isStopSectionHeader(_ text: String) -> Bool {
        let words = folded(text).split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first, words.count <= 4 else { return false }
        let stopSingle: Set<String> = [
            "inactive", "inactifs", "inactives", "inaktiv", "inaktive", "inactivas", "inactivos", "inactief", "inativas",
            "expired", "scaduti", "scadute", "expires", "abgelaufen", "caducadas", "verlopen",
            "canceled", "cancelled", "annullati", "annullate", "annules", "gekuendigt", "gekundigt",
            "options", "opzioni", "optionen", "opciones", "opties",
        ]
        if stopSingle.contains(first) { return true }
        let joined = words.joined(separator: " ")
        return joined == "non attivi" || joined == "non attive" || joined == "get more" || joined == "apple one"
    }

    private static func detectChannel(
        in rows: [StatementPDFParser.PositionedRow],
        hasAppStoreSections: Bool
    ) -> MailEvidence.Channel {
        let full = rows.map(\.text).joined(separator: "\n").lowercased()
        if full.contains("google play") || full.contains("play pass") || full.contains("payments & subscriptions") {
            return .googlePlay
        }
        if full.contains("icloud+") || full.contains("apple one") || full.contains("app store")
            || full.contains("share with family") || full.contains("renewal receipts")
            || hasAppStoreSections {
            return .appStore
        }
        return .direct
    }

    // MARK: - Renewal Date Parsing

    private static let renewalPrefixes: [String] = [
        "renews on", "renews", "auto-renews on", "auto-renews", "next billing date", "next billing",
        "next payment on", "next payment", "next charge on", "next charge", "bills on", "billed on",
        "si rinnova il", "rinnovo il", "rinnova il", "prossimo rinnovo", "prossimo addebito", "prossimo pagamento",
        "renouvellement le", "se renouvelle le", "prochain paiement",
        "verlangert sich am", "verlangerung am", "nachste zahlung",
        "se renueva el", "renueva el", "proximo cobro", "proximo pago",
        "verlengt op", "wordt verlengd op", "renova em", "renovacao em",
    ]

    private static func parseRenewalAnchorDate(in text: String, referenceDay: Date) -> Date? {
        let f = folded(text)
        var dateTail: String?
        for prefix in renewalPrefixes {
            if let range = f.range(of: prefix) {
                let before = f[..<range.lowerBound]
                if before.isEmpty || before.last?.isWhitespace == true || before.last == "·" || before.last == "-" || before.last == "•" {
                    let after = String(f[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " :–—-"))
                    if !after.isEmpty {
                        dateTail = after
                        break
                    }
                }
            }
        }
        guard let tail = dateTail else { return nil }

        // 1. ISO: 2027-01-17
        if let m = firstMatch(isoRenewalDateRegex, in: tail),
           let y = Int(m[1]), let mo = Int(m[2]), let d = Int(m[3]) {
            return StatementCSVParser.makeDate(year: y, month: mo, day: d)
        }

        // 2. Day-first named month: "17 january 2027", "€21.99 on 3 jan 2027", "17 december", "17 de enero de 2027"
        for m in allMatches(dayFirstRenewalDateRegex, in: tail) {
            if let d = Int(m[1]), let mo = StatementCSVParser.monthLookup[m[2]] {
                if !m[3].isEmpty, let y = Int(m[3]), let date = StatementCSVParser.makeDate(year: y, month: mo, day: d) {
                    return date
                }
                if let date = inferUpcomingDate(month: mo, day: d, from: referenceDay) {
                    return date
                }
            }
        }

        // 3. Month-first named month: "january 17, 2027", "$9.99 on dec 17", "dec 17, 2026"
        for m in allMatches(monthFirstRenewalDateRegex, in: tail) {
            if let mo = StatementCSVParser.monthLookup[m[1]], let d = Int(m[2]) {
                if !m[3].isEmpty, let y = Int(m[3]), let date = StatementCSVParser.makeDate(year: y, month: mo, day: d) {
                    return date
                }
                if let date = inferUpcomingDate(month: mo, day: d, from: referenceDay) {
                    return date
                }
            }
        }

        // 4. Numeric: "17/01/2027" or "01/17/2027"
        if let m = firstMatch(numericRenewalDateRegex, in: tail),
           let a = Int(m[1]), let b = Int(m[3]), let rawY = Int(m[4]) {
            let y = rawY < 100 ? 2000 + rawY : rawY
            let (d, mo) = a > 12 ? (a, b) : (b > 12 ? (b, a) : (a, b))
            return StatementCSVParser.makeDate(year: y, month: mo, day: d)
        }

        return nil
    }

    /// Infers the upcoming calendar year when Apple/Google omits the year (e.g. "Renews 17 December"
    /// read on 7 Dec 2026 → 17 Dec 2026; "Renews 5 January" read on 7 Dec 2026 → 5 Jan 2027).
    private static func inferUpcomingDate(month: Int, day: Int, from referenceDay: Date) -> Date? {
        let year = StatementCSVParser.gmtCalendar.component(.year, from: referenceDay)
        if let thisYear = StatementCSVParser.makeDate(year: year, month: month, day: day), thisYear >= referenceDay {
            return thisYear
        }
        return StatementCSVParser.makeDate(year: year + 1, month: month, day: day)
    }

    // MARK: - Money, Cycle & Text Cleanup

    private static let priceRegex: NSRegularExpression = {
        let curr = #"(?:US\$|CA\$|A\$|EUR|USD|GBP|CHF|CAD|AUD|JPY|SEK|NOK|DKK|PLN|[€$£¥])"#
        let num = #"(?:\d{1,3}(?:[.,']\d{3})+[.,]\d{2}|\d+[.,]\d{2})"#
        let cycleTail = #"(?:\s*/\s*(?:mo|month|yr|year|wk|week|mese|anno))?"#
        let p1 = #"(?<![A-Za-z0-9])(\#(curr))\s*(\#(num))\#(cycleTail)(?![A-Za-z0-9.,])"#
        let p2 = #"(?<![A-Za-z0-9])(\#(num))\s*(\#(curr))\#(cycleTail)(?![A-Za-z0-9.,])"#
        return try! NSRegularExpression(pattern: "\(p1)|\(p2)", options: .caseInsensitive)
    }()

    private static func extractMoneyAndStrip(from text: String) -> (amount: Decimal?, currency: String?, remainder: String) {
        let ns = text as NSString
        let matches = priceRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard let m = matches.last else {
            return (nil, nil, stripChevrons(text))
        }
        let rawNum: String
        let rawCurr: String
        if m.range(at: 2).location != NSNotFound {
            rawCurr = ns.substring(with: m.range(at: 1))
            rawNum = ns.substring(with: m.range(at: 2))
        } else {
            rawNum = ns.substring(with: m.range(at: 3))
            rawCurr = ns.substring(with: m.range(at: 4))
        }
        let amount = StatementCSVParser.parseMoney(rawNum).map { abs($0.value) }
        let currency = StatementCSVParser.mapCurrencySymbolOrCode(rawCurr)
        let prefix = ns.substring(to: m.range.location)
        let suffix = ns.substring(from: m.range.location + m.range.length)
        let remainder = stripChevrons((prefix + " " + suffix).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression))
        return (amount, currency, remainder)
    }

    private static func detectExplicitCycle(in text: String) -> BillingCycle? {
        let lower = folded(text)
        if lower.range(of: #"(?:/\s*(?:wk|week|sett)\b|\b(?:weekly|settimanale|hebdomadaire|wochentlich|semanal)\b)"#, options: .regularExpression) != nil {
            return .weekly
        }
        if lower.range(of: #"(?:/\s*(?:mo|month|mese)\b|\b(?:monthly|mensile|mensuel|monatlich|mensual|maandelijks)\b)"#, options: .regularExpression) != nil {
            return .monthly
        }
        if lower.range(of: #"\b(?:quarterly|trimestrale|trimestriel|vierteljahrlich|trimestral)\b"#, options: .regularExpression) != nil {
            return .quarterly
        }
        if lower.range(of: #"(?:/\s*(?:yr|year|anno)\b|\b(?:yearly|annual|annually|annuale|annuel|jahrlich|anual|jaarlijks)\b)"#, options: .regularExpression) != nil {
            return .yearly
        }
        return nil
    }

    /// Cleans App Store marketing titles such as "AI Calorie Tracker by Yazio" when the subtitle/plan
    /// ("YAZIO PRO") confirms the brand after "by".
    private static func refineMerchantName(title: String, product: String?) -> String {
        if let m = firstMatch(byBrandTitleRegex, in: title) {
            let brand = m[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if let product,
               folded(product).hasPrefix(folded(brand)) {
                return brand
            }
        }
        return title
    }

    /// Repairs common Apple SF Pro Vision OCR glyph glitches:
    /// - Leading inverted exclamation `¡` before an ASCII letter (`¡Cloud+` → `iCloud+`, `¡Tunes` → `iTunes`).
    /// - Leading `"Al "` before an uppercase word (`Al Calorie Tracker` → `AI Calorie Tracker`).
    static func normalizeOCRGlyphs(_ text: String) -> String {
        var s = text
        if s.contains("¡") {
            s = s.replacingOccurrences(of: #"¡(?=[A-Za-z])"#, with: "i", options: .regularExpression)
        }
        if s.hasPrefix("Al ") || s.contains(" Al ") {
            s = s.replacingOccurrences(of: #"(?<=^|\s)Al(?=\s+[A-Z])"#, with: "AI", options: .regularExpression)
        }
        return s
    }

    private static func stripChevrons(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n>›→•·|"))
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> [String]? {
        allMatches(regex, in: text).first
    }

    private static func allMatches(_ regex: NSRegularExpression, in text: String) -> [[String]] {
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            (0..<match.numberOfRanges).map { idx in
                let range = match.range(at: idx)
                return range.location == NSNotFound ? "" : ns.substring(with: range)
            }
        }
    }
}

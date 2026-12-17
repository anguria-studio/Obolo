import Foundation
import FoundationModels

/// Cleans raw bank/card statement descriptors into `MerchantIdentity` values that align with
/// email and PDF evidence, with a batched on-device FoundationModels fallback for cryptic
/// recurring descriptors (e.g. "MSFT *E0100Q", "AMZN MKTP IT", "DRI*ADOBE").
enum StatementMerchantNormalizer {
    struct CleanedDescriptor: Sendable, Equatable {
        let merchant: MerchantIdentity
        let channel: MailEvidence.Channel
        let product: String?
        /// True when the descriptor still looks cryptic/abbreviated and benefits from LLM cleanup.
        let needsLLM: Bool
    }

    /// One merchant normalization returned by the LLM fallback.
    struct ModelMerchant: Sendable, Equatable {
        /// Cleaned consumer-facing brand name (empty if unknown/non-merchant).
        let name: String
        /// Registrable domain if unmistakable (e.g. "adobe.com"), else nil.
        let domain: String?
        /// True when the bank line is an internal transfer, fee, ATM, or peer-to-peer payment.
        let isNonMerchant: Bool
    }

    /// Batch normalizer closure injected into `ImportFileReader` so tests stay deterministic.
    typealias BatchNormalizer = @Sendable (_ descriptors: [String]) async throws -> [String: ModelMerchant]

    /// Maximum unique cryptic recurring descriptors sent to the on-device model per file.
    static let maxLLMDescriptors = 48
    /// Descriptors normalized per on-device model call (small batches minimize guardrail blast radius).
    static let batchSize = 8

    // MARK: - Deterministic Cleaning

    private static let genericDescriptionPrefixes: [String] = [
        "pagamento pos", "pagamento carta", "acquisto carta", "carta di credito", "carta di debito",
        "addebito diretto sdd", "addebito sdd", "addebito diretto", "sepa direct debit",
        "sepa lastschrift", "lastschrift", "prelevement sepa", "prelevement",
        "debit card purchase", "card purchase", "pos purchase", "recurring payment",
        "online payment", "purchase authorized on", "checkcard", "dbt crd", "card payment",
        "domiciliacion", "incasso", "betaling", "pagamento", "purchase", "pos",
    ]

    private static let trailingCountries: Set<String> = [
        "IE", "LU", "NL", "GB", "UK", "US", "USA", "IT", "DE", "FR", "ES", "CH", "SE", "DK",
        "NO", "BE", "AT", "PT", "PL", "CA", "AU", "SG", "FI", "CZ", "IRL", "LUX", "NLD", "GBR", "ITA",
    ]

    private static let trailingHubCities: Set<String> = [
        "DUBLIN", "LUXEMBOURG", "AMSTERDAM", "STOCKHOLM", "LONDON", "CUPERTINO", "SEATTLE",
        "MILANO", "MILAN", "ROMA", "ROME", "TORINO", "BERLIN", "MUNICH", "MUNCHEN", "PARIS",
        "MADRID", "ZURICH", "SINGAPORE", "CORK", "REDMOND", "SAN FRANCISCO", "SAN JOSE",
        "MOUNTAIN VIEW", "MENLO PARK", "NEW YORK", "LOS GATOS", "PALO ALTO",
    ]

    private static let crypticTokens: Set<String> = [
        "MKTP", "MSFT", "AMZN", "CLD", "SUBS", "SVCS", "SVC", "INTL", "PMT", "PMTS", "PYMT",
        "TECH", "COMM", "DIG", "DGTL", "BILL", "BLG", "CHRG", "DRI", "CBI", "FS", "SP", "SQ",
        "LS", "CRV", "PP", "SDD", "SEPA", "POS", "EFT", "ACH", "WEB", "MOB",
    ]

    /// Deterministically cleans one bank descriptor (and optional secondary detail column),
    /// reconciling against `catalog` so well-known services pick up their website domain and
    /// skip unnecessary LLM calls.
    static func clean(_ raw: String, details: String? = nil, catalog: ServiceCatalog = .bundled) -> CleanedDescriptor {
        let primary = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let secondary = details?.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen: String
        if isBoilerplateOnly(primary), let secondary, !secondary.isEmpty {
            chosen = secondary
        } else {
            chosen = primary
        }

        var text = chosen
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Detect well-known first-party storefront patterns before generic stripping.
        let upper = text.uppercased()
        if upper.contains("APPLE.COM/BILL") || upper.contains("APPLE.COM/ITUNES") || upper.contains("ITUNES.COM/BILL") {
            let merchant = MerchantIdentity(name: "Apple", key: "apple", domain: "apple.com")
            return CleanedDescriptor(merchant: merchant, channel: .appStore, product: nil, needsLLM: false)
        }

        // 2. Detect and strip payment intermediary prefixes.
        var channel: MailEvidence.Channel = .direct
        if let stripped = stripPrefixRegex(text, pattern: #"^(?:PAYPAL\s*\*+|PP\s*\*+|PAYPAL\s+(?:INST\s+XFER\s+)?)"#) {
            channel = .payPal
            text = stripped
        } else if let stripped = stripPrefixRegex(text, pattern: #"^(?:GOOGLE\s*\*+)"#) {
            let lower = stripped.lowercased()
            if lower.hasPrefix("one") || lower.hasPrefix("cloud") || lower.hasPrefix("workspace") || lower.hasPrefix("storage") || lower.hasPrefix("fi") {
                channel = .direct
                text = "Google " + stripped
            } else {
                channel = .googlePlay
                text = stripped
            }
        } else if let stripped = stripPrefixRegex(text, pattern: #"^(?:CRV|CURVE|SQ|SUMUP|ZETTLE[_ ]?|IZ|SP|LS|STRIPE|PADDLE(?:\.NET)?|FS|FASTSPRING|DRI|CBI|CLEVERBRIDGE|2CO|ADYEN)\s*\*+\s*"#) {
            channel = .processor
            text = stripped
        }

        // 3. Strip leading bank movement boilerplate ("PAGAMENTO POS ...", "SEPA DIRECT DEBIT ...").
        text = stripLeadingBoilerplate(text)

        // 4. Extract embedded merchant domain (e.g. "NETFLIX.COM AMSTERDAM NL" → "netflix.com").
        var extractedDomain: String?
        if let domainMatch = extractDomain(from: text) {
            extractedDomain = domainMatch.domain
            // Keep clean brand stem if the text is essentially the domain + location/noise.
            let remainder = text.replacingOccurrences(of: domainMatch.matched, with: " ", options: .caseInsensitive)
            let strippedRemainder = stripTrailingNoise(remainder)
            if strippedRemainder.isEmpty || strippedRemainder.count <= 3 {
                text = domainMatch.label
            } else {
                text = text.replacingOccurrences(of: domainMatch.matched, with: domainMatch.label, options: .caseInsensitive)
            }
        }

        // 5. Strip trailing noise: order suffixes, phone numbers, card masks, dates, city/country.
        text = stripTrailingNoise(text)

        // Collapse whitespace and trim stray punctuation.
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -*#/:;,._|"))

        if text.isEmpty {
            text = primary
        }

        let catalogHit = catalog.reconcile(name: text, existingDomain: extractedDomain)
        let catalogDomain = catalogHit.domain
        let senderHint = catalogDomain.map { "billing@\($0)" } ?? ""
        // When a descriptor matches a catalog service's full brand key (e.g. lowercase domain label
        // "claude" → "Claude") or carries corporate/plan suffixes beyond it ("Basic Fit Ii Sa" →
        // "Basic-Fit", "ChatGPT Pro 100" → "ChatGPT"), promote to the catalog name so casing,
        // logos, Manage URL, and existing library matching all align.
        let canonicalInput: String
        if let service = catalogHit.service {
            let rawKey = ServiceCatalog.brandKey(text)
            let serviceKey = ServiceCatalog.brandKey(service.name)
            canonicalInput = rawKey.hasPrefix(serviceKey) ? service.name : text
        } else {
            canonicalInput = text
        }
        let resolved = MerchantResolver.identity(named: canonicalInput, sender: senderHint)
        let displayName = MerchantResolver.readable(resolved.name)
        let finalName = displayName.isEmpty ? canonicalInput : displayName
        let finalDomain = resolved.domain ?? catalogDomain
        let merchant = MerchantIdentity(name: finalName, key: resolved.key, domain: finalDomain)

        let needsLLM = finalDomain == nil && catalogHit.service == nil && looksCryptic(text: text, original: chosen)
        return CleanedDescriptor(merchant: merchant, channel: channel, product: nil, needsLLM: needsLLM)
    }

    // MARK: - Full Statement → Evidence Pipeline

    /// Normalizes all transactions in `statement` into `MailEvidence` ready for `SubscriptionLedger`.
    /// Calls `batchNormalizer` only for unique cryptic descriptors that recur at least twice.
    static func evidence(
        from statement: StatementCSVParser.ParsedStatement,
        fileKey: String,
        fileName: String,
        fileKind: FileSource.Kind = .csv,
        sourceURL: URL?,
        catalog: ServiceCatalog = .bundled,
        batchNormalizer: BatchNormalizer? = nil
    ) async throws -> [MailEvidence] {
        guard !statement.transactions.isEmpty else { return [] }

        // Step 1: deterministic clean + catalog reconciliation, memoized per unique raw descriptor.
        var cleaned: [(tx: StatementCSVParser.Transaction, result: CleanedDescriptor)] = []
        cleaned.reserveCapacity(statement.transactions.count)
        var cleanCache: [String: CleanedDescriptor] = [:]
        for tx in statement.transactions {
            let cacheKey = tx.rawDetails.map { "\(tx.rawDescription)\u{1F}\($0)" } ?? tx.rawDescription
            let result: CleanedDescriptor
            if let cached = cleanCache[cacheKey] {
                result = cached
            } else {
                result = clean(tx.rawDescription, details: tx.rawDetails, catalog: catalog)
                cleanCache[cacheKey] = result
            }
            cleaned.append((tx, result))
        }

        // Step 2: find recurring cryptic debit keys and normalize them in small batches via LLM.
        // Require debits to span at least 20 days (subscription-like spread) so one-week bursts
        // of retail/bar charges never invoke the model.
        var debitCounts: [String: Int] = [:]
        var debitDateSpan: [String: (min: Date, max: Date)] = [:]
        var sampleByKey: [String: String] = [:]
        var crypticKeys: Set<String> = []

        for entry in cleaned where entry.tx.direction == .debit {
            let key = entry.result.merchant.key
            debitCounts[key, default: 0] += 1
            if let existing = debitDateSpan[key] {
                debitDateSpan[key] = (min(existing.min, entry.tx.date), max(existing.max, entry.tx.date))
            } else {
                debitDateSpan[key] = (entry.tx.date, entry.tx.date)
            }
            if sampleByKey[key] == nil {
                sampleByKey[key] = entry.tx.rawDetails.map { "\(entry.tx.rawDescription) — \($0)" } ?? entry.tx.rawDescription
            }
            if entry.result.needsLLM {
                crypticKeys.insert(key)
            }
        }

        var overrides: [String: ModelMerchant] = [:]
        if let batchNormalizer {
            let candidates = crypticKeys
                .filter { key in
                    guard (debitCounts[key] ?? 0) >= 2, let span = debitDateSpan[key] else { return false }
                    return span.max.timeIntervalSince(span.min) >= 20 * 86_400
                }
                .sorted { (debitCounts[$0] ?? 0, $0) > (debitCounts[$1] ?? 0, $1) }
                .prefix(maxLLMDescriptors)

            let orderedSamples: [(key: String, sample: String)] = candidates.compactMap { key in
                sampleByKey[key].map { (key, $0) }
            }

            var index = 0
            while index < orderedSamples.count {
                try Task.checkCancellation()
                let slice = Array(orderedSamples[index..<min(index + batchSize, orderedSamples.count)])
                index += batchSize
                do {
                    let mapped = try await batchNormalizer(slice.map(\.sample))
                    for item in slice {
                        if let answer = mapped[item.sample] {
                            overrides[item.key] = answer
                        }
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Model failure or refusal: keep deterministic cleaning for this batch.
                    continue
                }
            }
        }

        // Step 3: apply LLM overrides and track which merchants have at least one debit.
        var finalRows: [(tx: StatementCSVParser.Transaction, merchant: MerchantIdentity, channel: MailEvidence.Channel, product: String?)] = []
        finalRows.reserveCapacity(cleaned.count)
        var chargedKeys: Set<String> = []

        for entry in cleaned {
            let key = entry.result.merchant.key
            var merchant = entry.result.merchant
            if let model = overrides[key] {
                if model.isNonMerchant { continue }
                let trimmedName = model.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedName.isEmpty {
                    let validDomain = model.domain.flatMap { cleanDomain($0) }
                        ?? catalog.domain(for: trimmedName)
                    let senderHint = validDomain.map { "billing@\($0)" } ?? ""
                    let resolved = MerchantResolver.identity(named: trimmedName, sender: senderHint)
                    let display = MerchantResolver.readable(resolved.name)
                    merchant = MerchantIdentity(
                        name: display.isEmpty ? trimmedName : display,
                        key: resolved.key,
                        domain: resolved.domain ?? validDomain ?? merchant.domain
                    )
                }
            }
            if entry.tx.direction == .debit {
                chargedKeys.insert(merchant.key)
            }
            finalRows.append((entry.tx, merchant, entry.result.channel, entry.result.product))
        }

        // Step 4: emit MailEvidence. Credits are kept only as refunds for merchants we also charged.
        var items: [MailEvidence] = []
        items.reserveCapacity(finalRows.count)

        for row in finalRows {
            let kind: MailEvidence.Kind
            switch row.tx.direction {
            case .debit:
                kind = .charge
            case .credit:
                guard chargedKeys.contains(row.merchant.key) else { continue }
                kind = .refund
            }

            let excerpt = row.tx.rawDetails.map { "\(row.tx.rawDescription) · \($0)" } ?? row.tx.rawDescription
            items.append(MailEvidence(
                messageID: "\(fileKey)#\(row.tx.rowNumber)",
                date: row.tx.date,
                channel: row.channel,
                merchant: row.merchant,
                product: row.product,
                kind: kind,
                certainty: .stated,
                amount: row.tx.amount,
                currency: row.tx.currency,
                reference: row.tx.reference,
                excerpt: excerpt,
                subject: row.tx.rawDescription,
                sourceURL: sourceURL,
                file: FileSource(name: fileName, kind: fileKind, page: row.tx.pageNumber, row: row.tx.rowNumber)
            ))
        }
        return items
    }

    // MARK: - On-Device FoundationModels Batch Normalizer

    @available(macOS 26.0, iOS 26.0, *)
    @Generable
    struct GeneratedMerchantList {
        @Guide(description: "One entry per numbered bank descriptor, in the same order.")
        var items: [GeneratedMerchant]
    }

    @available(macOS 26.0, iOS 26.0, *)
    @Generable
    struct GeneratedMerchant {
        @Guide(description: "1-based index matching the numbered input line.")
        var index: Int
        @Guide(description: "Clean consumer brand name (e.g. 'Adobe', 'Microsoft', 'Amazon', 'Fastweb'). Empty if not a merchant.")
        var merchantName: String
        @Guide(description: "Registrable brand domain only if unmistakable (e.g. 'adobe.com'), otherwise empty.")
        var domain: String
        @Guide(description: "True only if this line is an internal transfer, bank fee, ATM cash withdrawal, or person-to-person transfer.")
        var isNonMerchant: Bool
    }

    private static let modelInstructions = """
    Clean abbreviated merchant names from billing lines into recognizable consumer brand names.
    Remove processor prefixes, store codes, and city/country suffixes.
    Only set domain when unmistakable (e.g. adobe.com, microsoft.com); otherwise leave empty.
    Set isNonMerchant=true only for ATM cash, bank fees, internal transfers, or person-to-person transfers.
    """

    /// On-device batch normalizer using Apple's FoundationModels. Returns empty dictionary when
    /// Apple Intelligence is unavailable so deterministic cleaning stands in seamlessly.
    static let onDeviceNormalizer: BatchNormalizer = { descriptors in
        guard !descriptors.isEmpty else { return [:] }
        guard #available(macOS 26.0, iOS 26.0, *) else { return [:] }
        let model = MailExtraction.sharedModel
        guard case .available = model.availability else { return [:] }

        let numbered = descriptors.enumerated().map { index, raw in
            let safe = String(raw.replacingOccurrences(of: "\n", with: " ").prefix(140))
            return "\(index + 1). \(safe)"
        }.joined(separator: "\n")

        let prompt = "Normalize these bank statement descriptors:\n\(numbered)"
        let session = LanguageModelSession(model: model, instructions: modelInstructions)
        let response = try await session.respond(
            to: prompt,
            generating: GeneratedMerchantList.self,
            options: GenerationOptions(sampling: .greedy, maximumResponseTokens: 700)
        )

        var output: [String: ModelMerchant] = [:]
        for item in response.content.items {
            let idx = item.index - 1
            guard descriptors.indices.contains(idx) else { continue }
            let trimmedDomain = item.domain.trimmingCharacters(in: .whitespacesAndNewlines)
            output[descriptors[idx]] = ModelMerchant(
                name: item.merchantName.trimmingCharacters(in: .whitespacesAndNewlines),
                domain: trimmedDomain.isEmpty ? nil : trimmedDomain,
                isNonMerchant: item.isNonMerchant
            )
        }
        return output
    }

    // MARK: - String Helpers

    private static func isBoilerplateOnly(_ raw: String) -> Bool {
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return folded.isEmpty || genericDescriptionPrefixes.contains(folded)
    }

    private static func stripLeadingBoilerplate(_ text: String) -> String {
        var current = text
        for _ in 0..<2 {
            let folded = current.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            var matched = false
            for prefix in genericDescriptionPrefixes {
                if folded.hasPrefix(prefix + " ") || folded.hasPrefix(prefix + ":") || folded.hasPrefix(prefix + "-") {
                    let dropCount = min(current.count, prefix.count + 1)
                    let rest = String(current.dropFirst(dropCount)).trimmingCharacters(in: CharacterSet(charactersIn: " :-–—"))
                    if !rest.isEmpty {
                        current = rest
                        matched = true
                        break
                    }
                }
            }
            if !matched { break }
        }
        return current
    }

    private static func stripPrefixRegex(_ text: String, pattern: String) -> String? {
        guard let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let rest = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : rest
    }

    private static func extractDomain(from text: String) -> (matched: String, domain: String, label: String)? {
        let pattern = #"(?i)\b([a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?\.(?:com|net|org|io|ai|app|co|me|so|tv|de|fr|it|es|nl|uk|eu|ch|se))\b(?:/\S*)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches {
            let matched = ns.substring(with: match.range)
            let host = ns.substring(with: match.range(at: 1)).lowercased()
            if let domain = cleanDomain(host) {
                let label = String(domain.split(separator: ".").first ?? Substring(domain))
                return (matched, domain, label)
            }
        }
        return nil
    }

    private static func cleanDomain(_ raw: String) -> String? {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("https://") { host = String(host.dropFirst(8)) }
        if host.hasPrefix("http://") { host = String(host.dropFirst(7)) }
        if let slash = host.firstIndex(of: "/") { host = String(host[..<slash]) }
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        let labels = host.split(separator: ".")
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }) else {
            return nil
        }
        // Never attribute intermediary domains as the merchant's own domain.
        let blocked: Set<String> = ["paypal.com", "stripe.com", "paddle.com", "paddle.net", "fastspring.com", "adyen.com", "squareup.com", "curve.com"]
        if blocked.contains(host) { return nil }
        return host
    }

    private static func stripTrailingNoise(_ input: String) -> String {
        var text = input
        // Strip asterisk order/auth tokens ("AMZN MKTP IT*2X3Y4Z" → "AMZN MKTP IT").
        text = text.replacingOccurrences(of: #"\*[A-Za-z0-9]{3,}\b"#, with: "", options: .regularExpression)
        // Strip explicit reference/mandate/card tails.
        text = text.replacingOccurrences(of: #"(?i)\b(?:ref|id|aut|auth|mandat[oe]?|carta|card|trns?|order|ord)\s*[:.#*]?\s*[A-Za-z0-9-]{3,}.*$"#, with: "", options: .regularExpression)
        // Strip card masks ("****1234", "XXXX1234").
        text = text.replacingOccurrences(of: #"(?:\*{2,4}|[Xx]{4})\d{4}\b"#, with: "", options: .regularExpression)
        // Strip phone numbers ("800-275-2273", "35314369001").
        text = text.replacingOccurrences(of: #"(?:\+?\d[\d-]{6,}\d)"#, with: "", options: .regularExpression)
        // Strip embedded dates ("09/17", "17.09.2026", "2026-09-17").
        text = text.replacingOccurrences(of: #"\b(?:\d{4}-\d{2}-\d{2}|\d{1,2}[./-]\d{1,2}(?:[./-]\d{2,4})?)\b"#, with: "", options: .regularExpression)
        // Strip hash numbers ("#12345").
        text = text.replacingOccurrences(of: #"#\s*[A-Za-z0-9-]+"#, with: "", options: .regularExpression)

        // Strip trailing country code and known billing hub city tokens.
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        while words.count > 1, let last = words.last {
            let cleanLast = last.trimmingCharacters(in: CharacterSet(charactersIn: ",.-()")).uppercased()
            if trailingCountries.contains(cleanLast) {
                words.removeLast()
                continue
            }
            // Check 2-word hub city (e.g. "SAN FRANCISCO", "NEW YORK").
            if words.count > 2 {
                let lastTwo = (words[words.count - 2] + " " + cleanLast).uppercased()
                if trailingHubCities.contains(lastTwo) {
                    words.removeLast(2)
                    continue
                }
            }
            if trailingHubCities.contains(cleanLast) {
                words.removeLast()
                continue
            }
            // Strip pure trailing store/terminal numbers ("STARBUCKS 04281" → "STARBUCKS").
            if cleanLast.allSatisfy(\.isNumber) && cleanLast.count >= 2 {
                words.removeLast()
                continue
            }
            break
        }
        return words.joined(separator: " ")
    }

    /// Only true when the cleaned descriptor still carries a genuinely cryptic card-network
    /// signal (billing abbreviations, punctuation codes, or alphanumeric reference tokens).
    /// Clean multi-word merchant names (e.g. from Revolut/N26) stay deterministic and never
    /// invoke the on-device model.
    private static func looksCryptic(text: String, original: String) -> Bool {
        if text.contains("*") || text.contains("/") || text.contains("_") { return true }
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.isEmpty { return true }
        for word in words {
            // Alphanumeric reference token mixing letters and digits (e.g. "E0100Q", "MKTP24").
            if word.contains(where: \.isLetter) && word.contains(where: \.isNumber) { return true }
            let up = word.uppercased()
            if crypticTokens.contains(up) { return true }
            // All-uppercase consonant-only 3–5 letter abbreviation (e.g. "MSFT", "AMZN", "NYTM").
            let letters = word.filter(\.isLetter)
            if letters.count >= 3 && letters.count <= 5 && letters == letters.uppercased() {
                let vowels = Set("AEIOUY")
                if !letters.contains(where: { vowels.contains($0) }) { return true }
            }
        }
        if original.contains("*") && words.count == 1 && words[0].count <= 4 { return true }
        return false
    }
}

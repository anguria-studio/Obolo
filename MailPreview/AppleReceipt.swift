import Foundation
import OboloCore

/// Deterministic parser for Apple App Store and Apple Services (`email.apple.com`) receipts
/// and subscription notices across EN, IT, FR, DE, ES, NL and PT. Handles multi-item invoices
/// where Apple bundles several subscriptions into a single receipt email.
struct AppleReceipt: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case payment, renewalReminder, started, cancelled, billingProblem
    }

    let merchant: String
    let plan: String?
    let amount: Decimal?
    let currency: String?
    let date: Date
    let renewalDate: Date?
    let accessEndDate: Date?
    let orderID: String?
    let cycle: BillingCycle?
    let kind: Kind
    let excerpt: String

    private static let excludedSubject = #"(?i)\b(?:privacy (?:notice|policy|update)|terms (?:of service|and conditions)|termini di servizio|norme sulla privacy|confidentialité|datenschutz|privacidad|privacidade|two-factor|verification code|codice di verifica|sign[- ]in|new sign[- ]in|your apple id was used|apple account was used|order has shipped|has shipped|shipment|newsletter|introducing|what['’]s new|discover)\b"#
    private static let receiptCue = #"(?i)\b(?:your receipt from apple|your invoice from apple|la tua ricevuta da apple|la tua fattura da apple|votre (?:facture|reçu) (?:d['’])?apple|ihre rechnung von apple|tu (?:recibo|factura) de apple|je (?:factuur|ontvangstbewijs) van apple|(?:o )?seu recibo da apple|sua fatura da apple)\b"#
    private static let orderPattern = #"(?i)\b(?:order id|id ordine|n[°º]?\s*de commande|bestellnummer|id del pedido|bestelnummer|id do pedido)\s*[:#]?\s*([A-Z0-9]{6,20})\b"#
    private static let documentPattern = #"(?i)\b(?:document no\.?|n\.?\s*documento|n[°º]?\s*de document|dokumentnummer|n[°º]?\s*de documento|documentnummer)\s*[:#]?\s*(\d{8,20})\b"#
    private static let renewalLine = #"(?i)\b(?:renews?(?: on)?|next billing date|si rinnova(?: il)?|data di rinnovo|renouvellement(?: le)?|se renouvelle(?: le)?|verlängert sich(?: am)?|verlangerung(?: am)?|se renueva(?: el)?|fecha de renovaci[oó]n|wordt verlengd(?: op)?|verlengingsdatum|renova(?:-se)?(?: em)?|data de renova[cç][aã]o)\b\s*[:\-]?\s*(.+)$"#
    private static let appleService = #"(?i)\b(?:icloud\+?|apple one|apple music|apple tv\+?|apple arcade|apple fitness\+?|apple news\+?|applecare\+?)\b"#
    private static let itemNoise = #"(?i)^(?:in-app purchase|acquisto in-app|achat int[eé]gr[eé]|in-app-kauf|compra dentro de la app|in-app aankoop|compra no app|report a problem|segnala un problema|signaler un probl[eè]me|ein problem melden|informar de un problema|een probleem melden|relatar um problema|write a review|scrivi una recensione|r[eé]diger un avis|rezension schreiben|escribir una rese[nñ]a|schrijf een beoordeling|escrever uma avalia[cç][aã]o|app store|apple media services|services m[eé]dia apple|servizi multimediali apple|iphone|ipad|mac|apple tv|apple watch|free|gratis|gratuit|kostenlos|incl\.? vat|iva inclusa|tva incluse|inkl\.? mwst\.?|iva incluido|incl\.? btw)$"#
    private static let summaryBoundary = #"(?i)^(?:subtotal|total|totale|sous-total|zwischensumme|gesamt|subtotaal|totaal|billing and payment|fatturazione e pagamento|facturation et paiement|rechnungs- und zahlungsdaten|facturaci[oó]n y pago|facturering en betaling|faturamento e pagamento|vat|iva|tva|mwst|btw|tax|store credit|apple account balance|credito)\b"#
    private static let sectionHeader = #"(?i)^(?:order id|id ordine|n[°º]?\s*de commande|bestellnummer|id del pedido|bestelnummer|id do pedido|document no|date|data|datum|fecha|apple id|apple account|billed to|fatturato a|factur[eé] [àa]|rechnungsadresse|facturado a|gefactureerd aan|faturado a|sequence|sequenza|app store|apple services|servizi apple|icloud\+?)\b[: ]*$"#

    private static let statusPatterns: [(Kind, String)] = [
        (.cancelled, #"(?i)\b(?:subscription.{0,80}?(?:has been|was|is now) cancell?ed|will not renew|abbonamento.{0,80}?(?:[eè] stato|[eè]) annullat[oa]|non si rinnover[aà]|abonnement.{0,80}?(?:a [eé]t[eé]|est) annul[eé]|ne sera pas renouvel[eé]|abonnement.{0,80}?wurde gek[uü]ndigt|wird nicht verl[aä]ngert|suscripci[oó]n.{0,80}?(?:se ha|ha sido) cancelad[oa]|no se renovar[aà]|abonnement.{0,80}?is geannuleerd|wordt niet verlengd|assinatura.{0,80}?foi cancelad[oa]|n[aã]o ser[aá] renovad[oa])\b"#),
        (.billingProblem, #"(?i)\b(?:billing problem|payment (?:failed|declined|was unsuccessful)|could not (?:process|charge)|problema di fatturazione|pagamento non (?:[eè] )?riuscito|probl[eè]me de facturation|paiement (?:refus[eé]|[eé]chou[eé])|abrechnungsproblem|zahlung fehlgeschlagen|problema de facturaci[oó]n|pago rechazado|factureringsprobleem|betaling mislukt|problema de cobran[cç]a|pagamento recusado)\b"#),
        (.started, #"(?i)\b(?:subscription confirmation|conferma dell['’]abbonamento|confirmation d['’]abonnement|abobest[aä]tigung|confirmaci[oó]n de suscripci[oó]n|abonnementsbevestiging|confirma[cç][aã]o de assinatura)\b"#),
        (.renewalReminder, #"(?i)\b(?:subscription.{0,80}?(?:will renew|is about to renew|renews soon)|abbonamento.{0,80}?(?:si rinnover[aà]|sta per rinnovarsi)|abonnement.{0,80}?(?:va [eê]tre renouvel[eé]|sera renouvel[eé])|abonnement.{0,80}?wird.{0,20}verl[aä]ngert|suscripci[oó]n.{0,80}?se renovar[aà]|abonnement.{0,80}?wordt.{0,20}verlengd|assinatura.{0,80}?ser[aá] renovad[oa])\b"#),
    ]

    static func isAppleSender(_ sender: String) -> Bool {
        MerchantResolver.channel(forSender: sender) == .appStore
    }

    static func isExcludedSubject(_ subject: String) -> Bool {
        subject.matchesRegex(excludedSubject)
    }

    static func parse(_ message: BillingMessage, date: Date) -> [AppleReceipt] {
        guard isAppleSender(message.sender), !isExcludedSubject(message.subject) else { return [] }
        let sections = ([message.body] + (message.receiptSections ?? [])).filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let lines = MailExtraction.uniqueLines(of: sections)
        guard !lines.isEmpty else { return [] }
        let fullText = ([message.subject] + lines).joined(separator: "\n")
        let language = MailExtraction.Document(message, date: date, messageID: "", channel: .appStore).language
        let orderID = MailRegex.firstMatch(orderPattern, in: fullText)?[1]
            ?? MailRegex.firstMatch(documentPattern, in: fullText)?[1]

        let isReceipt = message.subject.matchesRegex(receiptCue) || orderID != nil
        if isReceipt {
            let items = parseInvoiceItems(lines: lines, subject: message.subject, date: date, language: language, orderID: orderID)
            if !items.isEmpty { return items }
        }
        if let notice = parseStatusNotice(lines: lines, subject: message.subject, date: date, language: language, orderID: orderID) {
            return [notice]
        }
        return []
    }

    private static func parseInvoiceItems(lines: [String], subject: String, date: Date,
                                          language: String, orderID: String?) -> [AppleReceipt] {
        var results = [AppleReceipt]()
        var seen = Set<String>()
        var blockStart = 0

        for index in lines.indices {
            let line = lines[index]
            if line.matchesRegex(summaryBoundary) {
                blockStart = index + 1
                continue
            }
            let marked = MailExtraction.moneyTokens(in: line, allowBare: false).filter(\.hasMarker)
            guard marked.count == 1, let price = marked.first, price.value > 0 else { continue }
            guard !MailExtraction.isSecondaryLine(line), !MailExtraction.isTotalLine(line) else {
                blockStart = index + 1
                continue
            }

            // Collect item lines from `blockStart` up to and including `index` (at most 6 preceding lines).
            let lower = max(blockStart, index - 6)
            var block = Array(lines[lower...index])
            blockStart = index + 1

            // Also include an immediately following renewal line if Apple printed it below the price.
            if index + 1 < lines.count, lines[index + 1].matchesRegex(renewalLine) {
                block.append(lines[index + 1])
                blockStart = index + 2
            }

            // Strip any leading metadata lines (ORDER ID, DATE, APPLE ID, section headers).
            while let first = block.first,
                  first.matchesRegex(orderPattern) || first.matchesRegex(documentPattern) || first.matchesRegex(sectionHeader) {
                block.removeFirst()
            }

            // Determine whether this item is a subscription (renewal line, explicit cycle, or Apple first-party service).
            let blockText = block.joined(separator: "\n")
            let renewalMatch = block.compactMap { MailRegex.firstMatch(renewalLine, in: $0)?[1] }.first
            let renewalDate = renewalMatch.flatMap {
                MailExtraction.parseDate($0, language: language, monthFirst: language == "en", near: date, future: true)
            }
            let cues = MailExtraction.cycleCues(in: blockText)
            let isFirstParty = blockText.matchesRegex(appleService)
            guard renewalMatch != nil || !cues.isEmpty || isFirstParty else { continue }

            // Extract merchant and optional plan from substantive non-noise, non-renewal lines.
            let nameLines = block.compactMap { raw -> String? in
                guard !raw.matchesRegex(renewalLine), !raw.matchesRegex(itemNoise), !raw.matchesRegex(sectionHeader) else { return nil }
                // Strip the trailing price if it sits on the same line as the item name.
                var cleaned = raw
                if cleaned == line {
                    cleaned = cleaned.replacingRegex(#"(?:[€£$¥₹]\s*\d[\d.,]*|\d[\d.,]*\s*(?:[€£$¥₹]|EUR|USD|GBP|CHF|CAD|AUD))\s*$"#, with: "", options: .caseInsensitive)
                        .trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "–—|·:-")))
                }
                guard cleaned.count >= 2, cleaned.contains(where: \.isLetter), !cleaned.matchesRegex(itemNoise) else { return nil }
                return cleaned
            }
            guard let rawMerchant = nameLines.first else { continue }
            let merchant = cleanMerchant(rawMerchant)
            let rawPlan = nameLines.dropFirst().first
            let plan = rawPlan.flatMap { candidate -> String? in
                let stripped = candidate.replacingRegex(#"\s*\([^()]{1,25}\)\s*$"#, with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !stripped.isEmpty, stripped.caseInsensitiveCompare(merchant) != .orderedSame else { return nil }
                return MailExtraction.productName(stripped) ?? stripped
            }

            let cycle: BillingCycle? = cues.count == 1 ? cues.first : cycleFromRenewal(renewalDate, near: date)
            let dedupeKey = "\(merchant.lowercased())|\(price.value)|\(price.currency ?? "")"
            guard seen.insert(dedupeKey).inserted else { continue }
            let excerpt = String(([merchant, plan, "\(price.value) \(price.currency ?? "")", renewalMatch.map { "Renews \($0)" }]
                .compactMap { $0 }.joined(separator: " · ")).prefix(280))

            results.append(AppleReceipt(merchant: merchant, plan: plan, amount: price.value,
                                        currency: resolveCurrency(price.currency, language: language),
                                        date: date, renewalDate: renewalDate, accessEndDate: nil,
                                        orderID: orderID, cycle: cycle, kind: .payment, excerpt: excerpt))
        }
        return results
    }

    private static func parseStatusNotice(lines: [String], subject: String, date: Date,
                                          language: String, orderID: String?) -> AppleReceipt? {
        let text = ([subject] + lines.prefix(30)).joined(separator: "\n")
        guard let (kind, _) = statusPatterns.first(where: { text.matchesRegex($0.1) }) else { return nil }

        let fieldPattern = #"(?i)^(?:app|subscription|service|abbonamento|servizio|abonnement|abo|suscripci[oó]n|assinatura)\s*[:\-]\s*(.+)$"#
        let planFieldPattern = #"(?i)^(?:plan|tier|piano|forfait|tarif|plano)\s*[:\-]\s*(.+)$"#
        let priceFieldPattern = #"(?i)^(?:price|cost|prezzo|prix|preis|precio|prijs|pre[cç]o)\s*[:\-]\s*(.+)$"#
        let endFieldPattern = #"(?i)\b(?:expires?(?: on)?|ends(?: on)?|access (?:until|ends)|scade(?: il)?|termina(?: il)?|expire(?: le)?|endet(?: am)?|vence(?: el)?|verloopt(?: op)?|expira(?: em)?)\b\s*[:\-]?\s*(.+)$"#

        let namedMerchant = lines.prefix(30).compactMap { MailRegex.firstMatch(fieldPattern, in: $0)?[1] }.first
            ?? MailRegex.firstMatch(appleService, in: text)?[0]
        guard let rawMerchant = namedMerchant else { return nil }
        let merchant = cleanMerchant(rawMerchant)
        let plan = lines.prefix(30).compactMap { MailRegex.firstMatch(planFieldPattern, in: $0)?[1] }.first
            .flatMap { MailExtraction.productName($0) ?? $0 }

        let priceLine = lines.prefix(30).compactMap { MailRegex.firstMatch(priceFieldPattern, in: $0)?[1] }.first
        let priceToken = (priceLine.map { MailExtraction.moneyTokens(in: $0, allowBare: false) } ?? [])
            .first(where: \.hasMarker)
            ?? lines.prefix(20).flatMap { MailExtraction.moneyTokens(in: $0, allowBare: false) }.first(where: { $0.hasMarker && $0.value > 0 })
        let renewalText = lines.prefix(30).compactMap { MailRegex.firstMatch(renewalLine, in: $0)?[1] }.first
        let renewalDate = renewalText.flatMap {
            MailExtraction.parseDate($0, language: language, monthFirst: language == "en", near: date, future: true)
        }
        let endText = kind == .cancelled ? lines.prefix(30).compactMap { MailRegex.firstMatch(endFieldPattern, in: $0)?[1] }.first : nil
        let accessEnd = endText.flatMap {
            MailExtraction.parseDate($0, language: language, monthFirst: language == "en", near: date, future: true)
        }
        let cues = MailExtraction.cycleCues(in: text)
        let cycle = cues.count == 1 ? cues.first : cycleFromRenewal(renewalDate, near: date)

        return AppleReceipt(merchant: merchant, plan: plan,
                            amount: kind == .cancelled ? nil : priceToken?.value,
                            currency: kind == .cancelled ? nil : priceToken.flatMap { resolveCurrency($0.currency, language: language) },
                            date: date, renewalDate: kind == .cancelled ? nil : renewalDate,
                            accessEndDate: accessEnd, orderID: orderID, cycle: cycle, kind: kind,
                            excerpt: String(([subject, merchant].joined(separator: " · ")).prefix(280)))
    }

    private static func cleanMerchant(_ raw: String) -> String {
        raw.replacingRegex(#"\s*\([^()]{1,25}\)\s*$"#, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "–—|·:-")))
    }

    private static func cycleFromRenewal(_ renewalDate: Date?, near date: Date) -> BillingCycle? {
        guard let renewalDate else { return nil }
        let days = Int((renewalDate.timeIntervalSince(date) / 86_400).rounded())
        switch days {
        case 6...8: return .weekly
        case 26...33: return .monthly
        case 85...96: return .quarterly
        case 335...396: return .yearly
        default: return nil
        }
    }

    private static func resolveCurrency(_ marker: String?, language: String) -> String? {
        guard let marker else { return nil }
        if marker == "$" { return "USD" }
        if marker == "KR" {
            return ["sv": "SEK", "nb": "NOK", "no": "NOK", "da": "DKK"][language]
        }
        return marker
    }
}

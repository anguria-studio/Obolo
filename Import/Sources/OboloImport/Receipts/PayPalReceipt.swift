import Foundation
import OboloCore

struct PayPalReceipt {
    enum Kind: Equatable {
        case payment, authorization, cancelled
    }

    static let senderDomains: Set<String> = [
        "paypal.com", "intl.paypal.com", "paypal.it", "paypal.fr", "paypal.co.uk",
        "paypal.de", "paypal.es", "paypal.nl", "paypal.pt", "paypal.com.br",
    ]

    let merchant: String
    let amount: Decimal?
    let currency: String?
    let date: Date
    let transactionID: String?
    let kind: Kind
    let excerpt: String
    let merchantIdentifier: String?
    let agreementID: String?
    let cycle: BillingCycle?

    private struct Amount: Equatable {
        let value: Decimal
        let currency: String?
    }

    private struct Evidence {
        let merchant: String
        let identifier: String?
        let amount: Amount?
        let excerpt: String
    }

    private static let address = #"[a-z0-9.!#$%&'*+/=?^_`{|}~-]+@([a-z0-9.-]+)"#

    static func isPayPalSender(_ sender: String) -> Bool {
        let addressOnly = #"(?i)^\#(address)$"#
        let named = #"(?i)^[^<>]*<\s*\#(address)\s*>$"#
        let sender = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        let domain = first(addressOnly, in: sender)?[1] ?? first(named, in: sender)?[1]
        return domain.map { senderDomains.contains($0.lowercased()) } == true
    }

    private static let sent = #"(?i)\b(?:you (?:sent|paid|made)|you['’]ve (?:sent|paid|made)|hai (?:inviato|effettuato|pagato)|vous avez (?:envoyé|effectué|payé)|sie haben|du hast|has (?:enviado|pagado|realizado)|usted ha (?:enviado|pagado)|je hebt|u heeft|você (?:enviou|pagou|fez))\s+"#
    private static let paymentOf = #"(?i)^(?:(?:an? )?(?:automatic )?payment(?: of)?|un pagamento(?: automatico)?(?: di)?|un paiement(?: automatique)?(?: de)?|eine (?:automatische )?zahlung(?: (?:über|von|in höhe von))?|un pago(?: automático)?(?: de)?|een (?:automatische )?betaling(?: van)?|um pagamento(?: automático)?(?: de)?)\b\s*"#
    private static let outgoingSeparator = #"(?i)\s+(?:to|a|ad|à|an|aan|para)\s+"#
    private static let authorization = #"(?i)\b(?:(?:you (?:have )?|you['’]ve )(?:set up|authorized|authorised|approved) (?:an? |your )?(?:automatic payments?|payments?|billing agreement)(?: [^!?]{1,55}?)? (?:with|to)|hai (?:autorizzato|attivato|configurato) (?:un |il |i )?(?:pagament[oi](?: automatic[oi])?|addebiti automatici|un accordo di addebito) (?:a|ad|con|per)|vous avez (?:autorisé|configuré|activé) (?:un |les )?paiements?(?: automatiques?)? (?:à|avec|pour)|sie haben (?:automatische zahlungen|eine abbuchungsvereinbarung) (?:für|mit|an)|has (?:autorizado|configurado) (?:pagos automáticos|un acuerdo de facturación) (?:con|a|para)|(?:je hebt|u heeft) (?:automatische betalingen|een factureringsovereenkomst) (?:ingesteld|goedgekeurd) (?:voor|met)|você (?:autorizou|configurou) (?:pagamentos automáticos|um acordo de cobrança) (?:com|para))\s+"#
    private static let authorizationAmount = #"(?i)\b(?:(?:you (?:have )?|you['’]ve )(?:authorized|authorised) (?:an? )?(?:automatic )?payment of|hai autorizzato (?:un |il )?pagamento(?: automatico)? di|vous avez autorisé (?:un |le )?paiement(?: automatique)? de|sie haben eine (?:automatische )?zahlung (?:über|von)(?=.{1,160}\b(?:autorisiert|genehmigt)\b)|has autorizado un pago(?: automático)? de|(?:je hebt|u heeft) een betaling geautoriseerd van|você autorizou um pagamento(?: automático)? de)\s+(\#(money))\#(outgoingSeparator)(.+)$"#
    private static let cancellation = #"(?i)\b(?:(?:you (?:have )?|you['’]ve )cancell?ed (?:your |an? )?(?:automatic payments?|billing agreement) (?:to|with|for)|hai annullato (?:il |i |un )?(?:pagament[oi] automatic[oi]|addebito automatico|accordo di addebito) (?:a|ad|con|per)|vous avez annulé (?:le |les |un )?paiements? automatiques? (?:à|avec|pour)|has cancelado (?:tus |los )?(?:pagos automáticos|acuerdo de facturación) (?:con|a|para)|você cancelou (?:seus |os )?pagamentos automáticos (?:para|com))\s+"#
    private static let passiveCancellation = #"(?i)\b(?:your (?:automatic payment|billing agreement) (?:to|with|for)|(?:il tuo )?pagamento automatico (?:a|ad|con|per)|(?:votre )?paiement automatique (?:à|avec|pour)|(?:(?:sie haben|du hast) (?:die |ihre |deine )?|(?:ihre |deine )?)(?:automatische zahlung|zahlung im einzugsverfahren|abbuchungsvereinbarung) (?:an|für|mit)|(?:tu )?pago automático (?:a|con|para)|(?:(?:je hebt|u heeft) (?:je |uw )?|(?:je |uw )?)automatische betaling(?:en)? (?:aan|voor|met)|(?:seu )?pagamento automático (?:para|com))\s+([^\n!?]{1,120}?)\s+(?:(?:has been|was|is) cancell?ed|(?:è stato|è) annullato|(?:a été|est) annulé|(?:wurde )?(?:storniert|gekündigt|abgebrochen)|(?:ha sido|fue|está) cancelad[oa]|(?:is )?geannuleerd|foi cancelad[oa])\b"#
    private static let negative = #"(?i)\b(?:refund(?:ed| issued)?|rimborso|rimborsat[oa]|remboursement|remboursé|rückzahlung|erstattung|erstattet|reembolso|reembolsad[oa]|terugbetaling|terugbetaald|estorno|reversal|chargeback|payment (?:request|failed|declined|pending|received)|money (?:received|request)|received (?:a |an? )?payment|hai ricevuto (?:un pagamento|denaro)|pagamento (?:ricevuto|rifiutato|non riuscito|in sospeso|non riscosso)|richiesta di (?:denaro|pagamento)|vous avez reçu (?:un paiement|de l['’]argent)|paiement (?:reçu|refusé|en attente)|demande de paiement|sie haben (?:eine zahlung|geld) erhalten|zahlungsanforderung|zahlung (?:abgelehnt|fehlgeschlagen|offen)|has recibido (?:un pago|dinero)|solicitud de (?:dinero|pago)|pago (?:recibido|rechazado|pendiente)|(?:je hebt|u heeft) (?:een betaling|geld) ontvangen|betaalverzoek|betaling (?:ontvangen|geweigerd|in behandeling)|você recebeu (?:um pagamento|dinheiro)|solicitação de pagamento|pagamento (?:recebido|recusado|pendente)|(?:account |monthly )?statement|estratto conto|relevé de compte|kontoauszug|estado de cuenta|rekeningoverzicht|extrato da conta|newsletter|no payment (?:was |has been )?(?:made|sent|taken))\b"#
    private static let eventStatus = #"(?i)\b(?:status|stato|statut|estado)\s*:\s*(?:pending|unclaimed|failed|declined|cancell?ed|refunded|in sospeso|non riscosso|rifiutato|annullato|rimborsato|en attente|refusé|annulé|remboursé|offen|abgelehnt|storniert|erstattet|pendiente|rechazado|cancelado|reembolsado|in behandeling|geweigerd|geannuleerd|terugbetaald|pendente|recusado|cancelado)\b"#
    private static let paymentAmount = #"(?i)\b(?:transaction amount|amount paid|payment amount|importo (?:della transazione|pagato|del pagamento)|montant (?:de la transaction|payé|du paiement)|transaktionsbetrag|gezahlter betrag|zahlungsbetrag|importe (?:de la transacción|pagado|del pago)|transactiebedrag|betaald bedrag|valor (?:da transação|pago|do pagamento))\s*[:\-]?\s*(\#(money))(?=$|[\s.;,)])"#
    private static let merchantField = #"(?im)(?:^|\n)(?:merchant(?: name)?|paid to|recipient|venditore|commerciante|destinatario|marchand|bénéficiaire|händler|empfänger|vendedor|comercio|verkoper|ontvanger|comerciante)(?:[ \t]*[:\-][ \t]*|[ \t]*\n[ \t]*)([^\n]{2,130})"#
    private static let transactionField = #"(?i)\b(?:transaction id|transaction number|(?:id|codice) (?:della )?transazione|(?:nº|numéro|identifiant|id) (?:de (?:la )?)?transaction|transaktionscode|id\.? de transacción|transactiereferentie|id da transação)\s*[:#]?\s*([a-z0-9]{10,25})\b"#
    private static let agreementField = #"(?i)\b(?:billing agreement id|automatic payment id|(?:id|codice) (?:dell['’]accordo di addebito|del pagamento automatico)|(?:numéro|identifiant) (?:de l['’]accord|du paiement automatique)|id der abbuchungsvereinbarung|id del acuerdo de facturación|factureringsovereenkomst-id|id do acordo de cobrança)\s*[:#]?\s*([a-z0-9][a-z0-9-]{5,39})\b"#

    static func parse(_ message: BillingMessage, date: Date) -> PayPalReceipt? {
        guard isPayPalSender(message.sender) else { return nil }
        let subject = readable(message.subject)
        let sections = ([message.body] + (message.receiptSections ?? [])).prefix(10).map(readable)
        let body = sections.joined(separator: "\n")
        guard first(negative, in: subject) == nil,
              first(eventStatus, in: body) == nil else { return nil }
        let lineGroups = sections.map(normalizedLines)
        let lines = Array(lineGroups.joined().prefix(120))
        let candidates = lineGroups.flatMap(candidateLines) + [subject]
        let flat = (lines + [subject]).joined(separator: " ")
        let statusExclusion = #"(?i)^.{0,30}\b(?:refund|rimborso|remboursement|statement|estratto conto|relevé de compte|(?:you|hai|vous avez) received|hai ricevuto|vous avez reçu|payment request|richiesta di pagamento)\b"#
        guard !lines.prefix(6).contains(where: { first(statusExclusion, in: $0) != nil }) else { return nil }

        let kind: Kind
        let evidence: Evidence
        var conflictingEvidence = [Amount]()
        if let source = candidates.lazy.compactMap({ cancellationEvidence(in: $0) }).first {
            kind = .cancelled
            evidence = source
        } else if let source = candidates.lazy.compactMap({ authorizationEvidence(in: $0) }).first(where: { $0.amount != nil }) ??
                    candidates.lazy.compactMap({ authorizationEvidence(in: $0) }).first {
            kind = .authorization
            evidence = source
            conflictingEvidence = candidates.compactMap { authorizationEvidence(in: $0)?.amount }
        } else {
            let payments = candidates.compactMap { paymentEvidence(in: $0) }
            guard let source = payments.first else { return nil }
            let settled = payments.filter { $0.amount != nil }
            let paidMerchants = Set(settled.map { $0.merchant.lowercased() })
            let paidIdentifiers = Set(settled.compactMap(\.identifier))
            guard paidMerchants.count < 2, paidIdentifiers.count < 2 else { return nil }
            kind = .payment
            evidence = source
            conflictingEvidence = payments.compactMap(\.amount)
        }
        let labelledAmounts = kind == .payment ? matches(paymentAmount, in: flat).compactMap { parseAmount($0[1]) } : []
        let settlement = equivalentAmount(conflictingEvidence + labelledAmounts)
        let merchant = displayMerchant(first(merchantField, in: body)?[1] ?? "")
        let identifier = evidence.identifier ??
            first(#"(?i)\b(?:merchant (?:id|email)|recipient email|(?:id|email) (?:del venditore|del destinatario)|(?:id|e-mail) du marchand)\s*[:#]\s*([a-z0-9][a-z0-9._+@-]{4,79})"#, in: flat)?[1]
        return PayPalReceipt(merchant: merchant?.name ?? evidence.merchant,
                             amount: settlement?.value, currency: settlement?.currency,
                             date: transactionDate(in: flat, fallback: date),
                             transactionID: uniqueField(transactionField, in: flat),
                             kind: kind, excerpt: evidence.excerpt,
                             merchantIdentifier: identifier?.lowercased() ?? merchant?.identifier,
                             agreementID: uniqueField(agreementField, in: flat),
                             cycle: explicitCycle(in: evidence.excerpt))
    }

    private static func paymentEvidence(in line: String) -> Evidence? {
        guard line.count < 1500, first(negative, in: line) == nil,
              let verb = line.regexRange(sent) else { return nil }
        let rest = String(line[verb.upperBound...])
        let content = rest.replacingRegex(paymentOf, with: "")
        let match = first(#"(?i)^(\#(money))\#(outgoingSeparator)(.+)$"#, in: content)
        let withoutAmount = first(#"(?i)^(?:to|a|ad|à|an|aan|para)\s+(.+)$"#, in: content)
        guard let merchantText = match?[2] ?? withoutAmount?[1],
              let merchant = displayMerchant(merchantText) else { return nil }
        let amount = match.flatMap { parseAmount($0[1]) }
        if match != nil && amount == nil { return nil }
        let proof = line[verb.lowerBound...].prefix(250).trimmingCharacters(in: .whitespaces)
        return Evidence(merchant: merchant.name, identifier: merchant.identifier, amount: amount, excerpt: proof)
    }

    private static func authorizationEvidence(in line: String) -> Evidence? {
        if let match = first(authorizationAmount, in: line),
           let amount = parseAmount(match[1]), let merchant = displayMerchant(match[2]) {
            return Evidence(merchant: merchant.name, identifier: merchant.identifier, amount: amount,
                            excerpt: String(match[0].prefix(250)))
        }
        return statusEvidence(authorization, in: line)
    }

    private static func cancellationEvidence(in line: String) -> Evidence? {
        if let evidence = statusEvidence(cancellation, in: line) { return evidence }
        guard let match = first(passiveCancellation, in: line),
              let merchant = displayMerchant(match[1]) else { return nil }
        return Evidence(merchant: merchant.name, identifier: merchant.identifier, amount: nil, excerpt: match[0])
    }

    private static func statusEvidence(_ pattern: String, in line: String) -> Evidence? {
        guard let verb = line.regexRange(pattern),
              let merchant = displayMerchant(String(line[verb.upperBound...])) else { return nil }
        return Evidence(merchant: merchant.name, identifier: merchant.identifier, amount: nil,
                        excerpt: String(line[verb.lowerBound...].prefix(250)))
    }

    /// "… a Rideco il giorno 2 dicembre 2026 10:49:18 CET", "… to Rideco on Dec 2, 2026",
    /// "… à Rideco le 2 déc. 2026", "… an Rideco am 02.12.2026": the date phrase in every
    /// supported language, or a bare date or clock time.
    private static let datePhrase = #"(?i),?\s+(?:(?:il giorno|in data|on|le|am|el(?: d[ií]a)?|op|em|no dia)\s+(?:\d{1,2}(?:\.?\s+(?:de\s+)?\p{L}{3}|[./-]\d)|\d{4}-\d|(?:\#(dateWords))\p{L}*\.?,?\s+\d)|\d{1,4}[./-]\d{1,2}[./-]\d{1,4}\b|\d{1,2}:\d{2}\b)"#
    private static let dateWords = "gen|feb|mar|apr|mag|giu|lug|ago|set|ott|nov|dic|jan|may|jun|jul|aug|sep|oct|dec|janv|f[eé]v|avr|mai|juin|juil|ao[uû]|d[eé]c|m[aä]r|okt|dez|ene|abr|mei|out|lun|mer|gio|ven|sab|dom|mon|tue|wed|thu|fri|sat|sun|mitt|don|frei|sam|son|dien|mié|jue|vie|s[aá]b|seg|ter|qua|qui|sex|maan|woe|vrij|zat|zon"

    private static func displayMerchant(_ raw: String) -> (name: String, identifier: String?)? {
        let end = #"(?i)\s+(?:view (?:your )?(?:transaction|payment)|transaction (?:id|date|details|amount)|date (?:of transaction|paid)|\bid transazione|data (?:della )?transazione|dettagli (?:del pagamento|della transazione)|visualizza|vedi (?:i dettagli|la transazione)|afficher|date de la transaction|détails de la transaction|transaktionsdetails|transaktionscode|gesendet|bezahlt|detalles de la transacción|transactiedetails|detalhes da transação|(?:thank you|grazie|merci|danke|gracias|bedankt|obrigado)\b|(?:this|your|il|per|ce|diese|este|deze) (?:payment|pagamento|paiement|zahlung|pago|betaling|transaction)\b|\d[\d.,]*\s*(?:€|EUR|USD|GBP))|[!?…]"#
        var text = raw.components(separatedBy: .newlines).first ?? raw
        // The name ends at the first of: a closing phrase, a bracketed address, or the date phrase.
        let mailbox = first(#"(?i)\s*(?:\(|<)\s*([a-z0-9._+%-]+@[a-z0-9.-]+\.[a-z]{2,})\s*(?:\)|>)"#, in: text)
        for pattern in [end, #"(?i)\s*(?:\(|<)\s*[a-z0-9._+%-]+@[a-z0-9.-]+\.[a-z]{2,}\s*(?:\)|>)"#, datePhrase] {
            if let range = text.regexRange(pattern) { text = String(text[..<range.lowerBound]) }
        }
        let name = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".:,;–—-(<[")))
        guard (2...100).contains(name.count), name.contains(where: \.isLetter),
              first(#"(?i)^(?:paypal|your (?:PayPal )?(?:account|balance)|il tuo conto|votre compte|someone|a merchant)$"#, in: name) == nil,
              first(#"(?i)\b(?:click here|clicca qui|cliquez ici|learn more|terms and conditions)\b"#, in: name) == nil
        else { return nil }
        let identifier = mailbox?[1].lowercased() ??
            first(#"(?i)^([a-z0-9._+%-]+@[a-z0-9.-]+\.[a-z]{2,})$"#, in: name)?[1].lowercased()
        return (name, identifier)
    }

    private static let codes = #"AUD|BRL|CAD|CHF|CNY|CZK|DKK|EUR|GBP|HKD|HUF|ILS|JPY|MXN|MYR|NOK|NZD|PHP|PLN|SEK|SGD|THB|TWD|USD"#
    private static let symbol = #"(?:US\$|CA\$|AU\$|NZ\$|A\$|C\$|R\$|[€£$¥])"#
    private static let number = #"(?:[0-9]{1,3}(?:[., ][0-9]{3})+|[0-9]+)(?:[.,][0-9]{1,2})?"#
    private static let money = #"(?:(?:\#(codes))\s*)?(?:\#(symbol)\s*)?\#(number)(?:\s*\#(symbol))?(?:\s*(?:\#(codes)))?"#

    private static func parseAmount(_ value: String) -> Amount? {
        let format = #"(?i)^(?:(\#(codes))\s*)?(?:(\#(symbol))\s*)?(\#(number))(?:\s*(\#(symbol)))?(?:\s*(\#(codes)))?$"#
        guard let match = first(format, in: value.trimmingCharacters(in: .whitespaces)),
              ![match[1], match[2], match[4], match[5]].allSatisfy(\.isEmpty) else { return nil }
        let symbolCodes = ["€": "EUR", "£": "GBP", "US$": "USD", "CA$": "CAD", "C$": "CAD", "AU$": "AUD",
                           "A$": "AUD", "NZ$": "NZD", "R$": "BRL"]
        let marks = [match[2], match[4]].filter { !$0.isEmpty }.map { $0.uppercased() }
        let currencies = Set([match[1], match[5]].filter { !$0.isEmpty }.map { $0.uppercased() } + marks.compactMap { symbolCodes[$0] })
        guard currencies.count < 2 else { return nil }
        if let currency = currencies.first {
            let dollarCodes: Set<String> = ["USD", "CAD", "AUD", "NZD", "HKD", "MXN", "SGD", "TWD"]
            if marks.contains("$") && !dollarCodes.contains(currency) { return nil }
            if marks.contains("¥") && currency != "JPY" && currency != "CNY" { return nil }
        }
        let raw = match[3].replacingOccurrences(of: " ", with: "")
        let normalized: String
        if let separator = raw.lastIndex(where: { $0 == "." || $0 == "," }),
           raw.distance(from: raw.index(after: separator), to: raw.endIndex) <= 2 {
            normalized = raw[..<separator].filter(\.isNumber) + "." + raw[raw.index(after: separator)...]
        } else {
            normalized = raw.filter(\.isNumber)
        }
        guard let amount = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")), amount > 0 else { return nil }
        return Amount(value: amount, currency: currencies.first)
    }

    private static func equivalentAmount(_ values: [Amount]) -> Amount? {
        guard let first = values.first, values.allSatisfy({ $0.value == first.value }) else { return nil }
        let currencies = Set(values.compactMap(\.currency))
        guard currencies.count < 2 else { return nil }
        return Amount(value: first.value, currency: currencies.first)
    }

    private static func explicitCycle(in text: String) -> BillingCycle? {
        let signals: [(BillingCycle, String)] = [
            (.weekly, #"weekly|every week|settimanale|ogni settimana|hebdomadaire|chaque semaine|wöchentlich|semanal|wekelijks"#),
            (.monthly, #"monthly|every month|mensile|ogni mese|mensuel(?:le)?|chaque mois|monatlich|mensual|maandelijks|mensal"#),
            (.quarterly, #"quarterly|every quarter|trimestrale|ogni trimestre|trimestriel(?:le)?|vierteljährlich|trimestral|per kwartaal"#),
            (.yearly, #"yearly|annually|every year|annuale|ogni anno|annuel(?:le)?|chaque année|jährlich|anual|jaarlijks"#)
        ]
        let cycles = signals.compactMap { cycle, pattern in first("(?i)\\b(?:" + pattern + ")\\b", in: text) == nil ? nil : cycle }
        return cycles.count == 1 ? cycles.first : nil
    }

    private static func transactionDate(in text: String, fallback: Date) -> Date {
        let label = #"(?i)\b(?:transaction date|date of transaction|data (?:della )?transazione|date de (?:la )?transaction)\s*:?\s*"#
        let value = #"(\d{4}-\d{2}-\d{2}|\d{1,2}[/.-]\d{1,2}[/.-]\d{4}|\d{1,2} [\p{L}.]+,? \d{4}|[\p{L}.]+ \d{1,2},? \d{4})\b"#
        let matches = matches(label + value, in: text)
        let dates = Set(matches.compactMap { match -> Date? in
            let raw = match[1]
            let locale = match[0].lowercased().hasPrefix("data") ? "it_IT" :
                (match[0].lowercased().hasPrefix("date de") ? "fr_FR" : "en_US_POSIX")
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: locale)
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.isLenient = false
            let numeric = locale == "en_US_POSIX" ? ["M/d/yyyy", "M-d-yyyy", "M.d.yyyy"] : ["d/M/yyyy", "d-M-yyyy", "d.M.yyyy"]
            for format in ["yyyy-MM-dd", "d MMM yyyy", "d MMMM yyyy", "MMM d, yyyy", "MMMM d, yyyy", "MMM d yyyy", "MMMM d yyyy"] + numeric {
                formatter.dateFormat = format
                if let date = formatter.date(from: raw) { return date }
            }
            return nil
        })
        return dates.count == 1 ? dates.first ?? fallback : fallback
    }

    private static func uniqueField(_ pattern: String, in text: String) -> String? {
        let values = Set(matches(pattern, in: text).map { $0[1].uppercased() })
        return values.count == 1 ? values.first : nil
    }

    private static func readable(_ text: String) -> String {
        let stripped = MailRegex.replacing(#"(?is)<(script|style|head)\b[^>]*>.*?</\1\s*>"#, in: text, with: "")
        let blocks = MailRegex.replacing(#"(?i)</?(?:br|div|p|tr|li|h[1-6])\b[^>]*>"#, in: stripped, with: "\n")
        let tags = MailRegex.replacing(#"(?i)</?[a-z][a-z0-9:-]*(?:\s+[^>]*|\s*/)?\s*>"#, in: blocks, with: " ")
        let noLinks = MailRegex.replacing(#"(?i)\(?https?://[^\s<>)]*\)?"#, in: tags, with: "")
        return MailHTML.decodeEntities(noLinks)
    }

    private static func normalizedLines(_ text: String) -> [String] {
        Array(text.components(separatedBy: .newlines).map {
            MailRegex.replacing(#"\s+"#, in: $0, with: " ").trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }.prefix(100))
    }

    private static func candidateLines(from lines: [String]) -> [String] {
        // A formatted amount, verb, and recipient can arrive in separate HTML rows.
        lines.indices.flatMap { index -> [String] in
            let current = lines[index]
            let partialAuthorization = #"(?i)\b(?:authori[zs]ed|hai autorizzato|vous avez autorisé)\b"#
            guard paymentEvidence(in: current)?.amount == nil, authorizationEvidence(in: current) == nil,
                  cancellationEvidence(in: current) == nil,
                  first(sent, in: current + " ") != nil ||
                      first(partialAuthorization, in: current) != nil ||
                      first(authorization, in: current + " ") != nil ||
                      first(cancellation, in: current + " ") != nil else { return [current] }
            let continuation = lines.dropFirst(index + 1).prefix(2).prefix {
                first(#"(?i)^(?:transaction|date|data |importo|amount|total|totale|merchant|from|pagato con|payment method)"#, in: $0) == nil
            }
            return continuation.isEmpty ? [current] : [current, ([current] + continuation).joined(separator: " ")]
        }
    }

    private static func first(_ pattern: String, in text: String) -> [String]? {
        MailRegex.firstMatch(pattern, in: text)
    }

    private static func matches(_ pattern: String, in text: String) -> [[String]] {
        MailRegex.matches(pattern, in: text)
    }
}

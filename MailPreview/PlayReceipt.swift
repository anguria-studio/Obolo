import Foundation
import OboloCore

struct PlayReceipt {
    enum Kind: Equatable {
        case payment, renewalReminder, cancelled, billingProblem, introPriceEnding, reactivated, expired, suspended
    }

    let plan: String
    let amount: Decimal?
    let currency: String?
    let date: Date
    let renewalDate: Date?
    let accessEndDate: Date?
    let orderID: String?
    let orderBase: String?
    let cycle: BillingCycle?
    let paymentMethod: String?
    let kind: Kind
    let excerpt: String
    var accountIdentifier: String? = nil
    var sku: String? = nil
    var introEndDate: Date? = nil

    private struct Money: Equatable {
        let amount: Decimal
        let currency: String?
    }

    private static let order = #"(?i)\b(?:order (?:number|id)|(?:numero|n\.?|id) (?:dell['’])?ordine)\s*[:#]?\s*((?:GPA|SOP)[. ]\d{4}-\d{4}-\d{4}-\d{5})(\.\.\d{1,8})?(?![\w.-])"#
    private static let terms = #"(?i)\b(?:terms (?:of service|update)|termini di servizio|newsletter|privacy (?:notice|update)|norme sulla privacy|refund(?:ed| issued)?|rimborso|rimborsat[oa]|one[- ]time purchase|acquisto una tantum)\b"#
    private static let receiptSubject = #"(?i)\b(?:google play order receipt|ricevuta (?:dell['’])?ordine (?:di |su )?google play|google play.{0,8}ricevuta|ricevuta.{0,12}google play)\b"#
    private static let paid = #"(?i)\b(?:you(?:['’]ve| have) made a subscription purchase|subscription .{0,95}?(?:continues and you(?:['’]ve| have) been charged|has renewed|has been renewed)|you(?:['’]ve| have) been charged for (?:your )?subscription|hai (?:effettuato|acquistato|sottoscritto) (?:l['’]acquisto di |un |l['’])?abbonamento|abbonamento .{0,95}?(?:è stato rinnovato|è stato addebitato|continua e (?:ti|l['’]importo) è stato addebitato)|ti (?:è stato|abbiamo) addebitato.{0,50}abbonamento)\b"#
    private static let recurring = #"(?i)\b(?:auto[- ]renewing subscription|subscription renews automatically|abbonamento con rinnovo automatico|abbonamento a rinnovo automatico|si rinnova automaticamente)\b"#
    private static let renewal = #"(?i)\b(?:subscription .{0,120}?(?:will (?:automatically )?renew|renews (?:soon|on)|is (?:about|scheduled) to renew)|(?:renewal|renewing) reminder|abbonamento .{0,120}?(?:si rinnover[aà]|sta per rinnovarsi|verr[aà] rinnovat[oa]|si rinnova il)|promemoria (?:del|di) rinnovo)\b"#
    private static let cancelled = #"(?i)\b(?:you(?:['’]ve| have)? cancell?ed (?:your |the )?subscription|(?:your|the)(?: [^.!?]{1,70}?)? subscription.{0,105}?(?:(?:has been|was|is now|is) cancell?ed|will not renew|won['’]t renew)|hai annullato (?:l['’]|il tuo |un )?abbonamento|(?:l['’]|il tuo )?abbonamento.{0,105}?(?:(?:è stato|è) annullat[oa]|non si rinnover[aà]))\b"#
    // A notice that a cancelled plan stops at the end of the period. Conditional threats
    // ("will be cancelled unless you update your payment") are billing problems, not cancellations.
    private static let scheduledCancellation = #"(?i)^(?!.*\b(?:unless|if|until you|se|a meno che|qualora|finché non)\b).*?\b(?:(?:your|the)(?: [^.!?]{1,70}?)? subscription.{0,105}?will be cancell?ed|(?:l['’]|il tuo )?abbonamento.{0,105}?(?:verr[aà]|sar[aà]) (?:annullat[oa]|cancellat[oa]|disdett[oa]))\b"#
    private static let billingProblem = #"(?i)\b(?:payment (?:for .{1,80}? )?(?:has failed|failed|was declined|was unsuccessful)|couldn['’]t (?:process|charge)|unable to (?:process (?:your )?payment|charge)|(?:pagamento|addebito).{0,70}?(?:non [eè] (?:riuscito|andato a buon fine)|[eè] stato rifiutato)|non (?:è stato possibile|siamo riusciti a) (?:elaborare|effettuare|addebitare))\b"#
    private static let suspended = #"(?i)\b(?:subscription.{0,90}?(?:(?:is|was|has been) (?:suspended|on hold)|is paused)|abbonamento.{0,90}?(?:(?:è|è stato) sospeso|in sospeso))\b"#
    private static let reactivated = #"(?i)\b(?:you(?:['’]ve| have)? resubscribed|subscription.{0,90}?(?:has been|was|is now) reactivated|hai riattivato (?:l['’]|il tuo )?abbonamento|abbonamento.{0,90}?è stato riattivato)\b"#
    private static let expired = #"(?i)\b(?:subscription.{0,90}?(?:has expired|has ended|is now expired)|abbonamento.{0,90}?(?:è scaduto|è terminato))\b"#
    private static let intro = #"(?i)\b(?:introductory (?:offer|price|pricing)|intro offer|offerta introduttiva|prezzo introduttivo|prezzo promozionale).{0,110}?(?:will end|ends|is ending|terminer[aà]|sta per terminare|scadr[aà]|termina)\b"#

    static func isPlaySender(_ sender: String) -> Bool {
        let address = #"googleplay-noreply@google\.com"#
        return first(#"(?i)^(?:\#(address)|[^<>]*<\s*\#(address)\s*>)$"#,
                     in: sender.trimmingCharacters(in: .whitespacesAndNewlines)) != nil
    }

    static func isExcludedSubject(_ subject: String) -> Bool {
        first(terms, in: subject) != nil
    }

    /// Each alternative of the mail (plain text, rendered HTML) is read on its own; the receipt stands when every
    /// alternative that yields one agrees on kind, order, amount and item. Without alternatives, the body alone.
    static func parse(_ message: BillingMessage, date: Date) -> PlayReceipt? {
        guard isPlaySender(message.sender), first(terms, in: message.subject) == nil else { return nil }
        let sections = (message.receiptSections ?? []).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !sections.isEmpty else { return parseSingle(message, date: date) }
        var seen = Set<String>()
        let readings = sections.filter { seen.insert($0.trimmingCharacters(in: .whitespacesAndNewlines)).inserted }.compactMap { text -> PlayReceipt? in
            var single = BillingMessage(subject: message.subject, sender: message.sender, body: text, source: message.source)
            single.playSKU = message.playSKU
            return parseSingle(single, date: date)
        }
        guard let reading = readings.first else { return parseSingle(message, date: date) }
        func key(_ receipt: PlayReceipt) -> String {
            let plan = receipt.plan.lowercased().replacingRegex(#"\s*\((?:by|di) [^()]{1,100}\)\s*$"#, with: "")
                .replacingRegex(#"\s+"#, with: " ").trimmingCharacters(in: .whitespaces)
            return [String(describing: receipt.kind), receipt.orderID ?? "", receipt.amount.map { "\($0)" } ?? "", receipt.currency ?? "", plan]
                .joined(separator: "|")
        }
        guard readings.allSatisfy({ key($0) == key(reading) }) else { return nil }
        // What one alternative states and another leaves out (a renewal date, the payment method) is kept.
        func merged<T>(_ value: (PlayReceipt) -> T?) -> T? { readings.lazy.compactMap(value).first }
        return PlayReceipt(plan: reading.plan, amount: reading.amount, currency: reading.currency, date: reading.date,
                           renewalDate: merged(\.renewalDate), accessEndDate: merged(\.accessEndDate), orderID: reading.orderID,
                           orderBase: merged(\.orderBase), cycle: merged(\.cycle), paymentMethod: merged(\.paymentMethod), kind: reading.kind,
                           excerpt: reading.excerpt, accountIdentifier: merged(\.accountIdentifier),
                           sku: merged(\.sku) ?? message.playSKU ?? productSKU(in: message.source), introEndDate: merged(\.introEndDate))
    }

    private static func parseSingle(_ message: BillingMessage, date: Date) -> PlayReceipt? {
        let rawSections = ([message.body] + (message.receiptSections ?? [])).prefix(10)
        let subject = readable(message.subject)
        let sections = [subject] + rawSections.map(readable)
        let text = sections.joined(separator: "\n")
        let rows = sections.flatMap(receiptRows)
        let clauses = rows.flatMap(sentences)
        let beforeFooter = clauses.prefix(100)
        let orders = matches(order, in: text).map { match in
            let base = match[1].uppercased().replacingOccurrences(of: " ", with: ".")
            return (base, base + match[2])
        }
        // The same order printed with and without its renewal suffix ("SOP.…" in a link, "SOP.…..3" in the body) is one order.
        let suffixed = Set(orders.map { $0.1 }.filter { $0.contains("..") })
        let orderIDs = suffixed.isEmpty ? Set(orders.map { $0.1 }) : suffixed
        guard orderIDs.count <= 1, Set(orders.map { $0.0 }).count <= 1 else { return nil }

        let statuses: [(Kind, String)] = [
            (.cancelled, cancelled), (.cancelled, scheduledCancellation), (.expired, expired), (.suspended, suspended),
            (.reactivated, reactivated), (.billingProblem, billingProblem)
        ]
        let conditional = #"(?i)^(?:if|when|once|to cancel|learn how|how to|se|quando|per annullare|scopri come)\b|\b(?:unless|until|if|finché|a meno che) .{0,55}?(?:cancell?ed|annullat[oa])\b"#
        let status = statuses.lazy.compactMap { kind, pattern -> (Kind, String)? in
            beforeFooter.first { first(conditional, in: $0) == nil && first(pattern, in: $0) != nil }.map { (kind, $0) }
        }.first
        let payment = beforeFooter.first { first(paid, in: $0) != nil }
        let orderProof = !orders.isEmpty && first(receiptSubject, in: subject) != nil ?
            beforeFooter.first { first(recurring, in: $0) != nil } : nil
        let introductory = beforeFooter.first { first(intro, in: $0) != nil }
        let reminder = beforeFooter.first { first(renewal, in: $0) != nil }
        let classification: (Kind, String)?
        if let status {
            classification = status
        } else if let proof = payment ?? orderProof {
            classification = (.payment, proof)
        } else if let introductory {
            classification = (.introPriceEnding, introductory)
        } else {
            classification = reminder.map { (.renewalReminder, $0) }
        }
        guard let (kind, proof) = classification else { return nil }

        let items = itemEvidence(in: rows)
        let distinctItems = Set(items.map { $0.name.lowercased() })
        guard distinctItems.count <= 1, kind != .payment || !hasOtherItems(in: rows) else { return nil }
        let orderBase = unique(orders.map { $0.0 })
        let explicitStatus = kind == .cancelled || kind == .expired || kind == .suspended || kind == .billingProblem
        let inferred = items.first?.name ?? planLabel(in: rows) ?? inferredPlan(in: [proof, subject] + Array(beforeFooter))
        guard let plan = inferred ?? (explicitStatus && orderBase != nil ? "" : nil) else { return nil }

        let renewalSignals = #"(?i)\b(?:next (?:billing|renewal|payment) date|renewal date|renews (?:on|from)|renew (?:on|from)|(?:renew|charged|rinnova|rinnover[aà]|addebitat[oa]).{0,55}?(?:on|il|dal)|starting|effective (?:on|from)|prossima data di rinnovo|data di rinnovo|(?:si rinnover[aà]|rinnovo) (?:il|dal)|a partire dal|decorrere dal)\s*:?[ ]*"#
        let endSignals = #"(?i)\b(?:access (?:until|through|ends on)|(?:have|retain) access.{0,75}?(?:until|through)|continue (?:to (?:use|access)|using).{0,75}?(?:until|through)|(?:(?:access|subscription) end date|end date|will (?:end|expire)|will be cancell?ed|ends|expires|expire|ended)\s*(?:on )?|(?:verr[aà]|sar[aà]) (?:annullat[oa]|cancellat[oa]|disdett[oa]) (?:il|dal)|(?:continuerai|potrai continuare).{0,85}?fino (?:al|alla)|(?:scadr[aà]|scade|terminer[aà]|termina) il|accesso fino (?:al|alla)|data (?:di (?:fine|scadenza)|del termine)(?: (?:dell['’]abbonamento|dell['’]accesso))?)\s*:?[ ]*"#
        let orderDate = #"(?i)\b(?:order date|date of order|data (?:dell['’])?ordine|payment date|data (?:del )?pagamento)\s*:?\s*"#
        let dates = rows + Array(beforeFooter)
        let introEnd = #"(?i)\b(?:introductory (?:offer|price|pricing) end date|(?:data di (?:fine|scadenza)) (?:dell['’]offerta|del prezzo) introduttiv[oa]|(?:introductory (?:offer|price|pricing)|intro offer|offerta introduttiva|prezzo introduttivo|prezzo promozionale).{0,110}?(?:will end|ends|terminer[aà]|scadr[aà]|termina))\s*:?[ ]*(?:(?:on|il) )?"#
        let introEndDate = kind == .introPriceEnding ? dateFollowing(introEnd, in: dates, relativeTo: date) : nil
        let renewalDate = dateFollowing(renewalSignals, in: dates, relativeTo: date)
        let ended = kind == .cancelled || kind == .expired || kind == .suspended
        let accessEndDate = ended ? dateFollowing(endSignals, in: dates, relativeTo: date) : nil
        let reminderPrice = #"(?i)^(?:price|prezzo|renewal price|prezzo del rinnovo)\s*:\s*"#
        let priceRows = kind == .renewalReminder ? rows.indices.compactMap { index -> String? in
            let row = rows[index]
            guard let match = first(reminderPrice, in: row) else { return nil }
            let tail = String(row.dropFirst(match[0].count))
            if !tail.isEmpty { return row }
            guard rows.indices.contains(index + 1), let range = rows[index + 1].regexRange(moneyToken),
                  range.lowerBound == rows[index + 1].startIndex else { return nil }
            return row + " " + rows[index + 1]
        } : []
        let charges = beforeFooter.filter { first(nextCharge, in: $0) != nil }
        let nextAmount = unambiguous(charges.compactMap { line in
            guard let match = first(nextCharge, in: line) else { return nil }
            return unambiguous(money(in: String(line.dropFirst(match[0].count))))
        } + priceRows.compactMap { unambiguous(money(in: $0)) })
        let actual: Money?
        if kind == .payment {
            let totalLabel = #"(?i)^(?:amount paid|total charged|total|totale|importo (?:pagato|addebitato))\s*[: ]"#
            let totals = rows.indices.filter { first(totalLabel, in: rows[$0]) != nil }
            let amounts = totals.compactMap { index -> Money? in
                let current = rows[index]
                let found = money(in: current)
                if !found.isEmpty { return unambiguous(found) }
                guard rows.indices.contains(index + 1), let range = rows[index + 1].regexRange(moneyToken),
                      range.lowerBound == rows[index + 1].startIndex else { return nil }
                return unambiguous(money(in: rows[index + 1]))
            }
            actual = !totals.isEmpty && totals.count == amounts.count ?
                unambiguous(amounts) : (totals.isEmpty ? unambiguous(items.compactMap(\.amount)) : nil)
            guard let actual, actual.amount > 0 else { return nil }
        } else if kind == .introPriceEnding || kind == .renewalReminder {
            actual = nextAmount
            if kind == .introPriceEnding, introEndDate == nil,
               (nextAmount?.amount ?? 0) <= 0 || renewalDate == nil { return nil }
        } else {
            actual = nil
        }
        let cycle = explicitCycle(in: [plan] + items.map(\.proof) + [proof] + Array(charges) + priceRows)
        let account = unique(matches(#"(?i)\b(?:your (?:google )?account|il tuo account|account google)\s*:\s*([a-z0-9._+%-]+@[a-z0-9.-]+\.[a-z]{2,})"#, in: text)
            .map { $0[1].lowercased() })
        let occurrence = kind == .payment ? dateFollowing(orderDate, in: dates, relativeTo: date) ?? date : date
        let evidencePieces = [proof, items.first?.proof, charges.first ?? priceRows.first].compactMap { $0 }
        var seen = Set<String>()
        let evidence = evidencePieces.filter { seen.insert($0).inserted }.joined(separator: " … ")
            .replacingRegex(#"(?i)[a-z0-9._+%-]+@[a-z0-9.-]+\.[a-z]{2,}"#, with: "[account]")
            .replacingRegex(#"(?i)(?:[•*x]{2,}|ending in|finale)\s*\d{4}\b"#, with: "[card]")
        return PlayReceipt(plan: plan, amount: actual?.amount, currency: actual?.currency,
                           date: occurrence, renewalDate: renewalDate, accessEndDate: accessEndDate,
                           orderID: orderIDs.first, orderBase: orderBase, cycle: cycle,
                           paymentMethod: paymentMethod(in: rows), kind: kind, excerpt: String(evidence.prefix(400)),
                           accountIdentifier: account,
                           sku: unique([message.playSKU].compactMap { $0 } + productSKUs(in: rawSections.joined(separator: "\n"))
                                       + productSKUs(in: message.source)),
                           introEndDate: introEndDate)
    }

    private static let nextCharge = #"(?i)^.*?\b(?:will be (?:automatically )?charged|will (?:automatically )?renew (?:at|for)|renews (?:at|for)|price (?:will be|of)|subsequent (?:price|charge)|next (?:price|charge)|ti (?:verr[aà]|sar[aà]) addebitat[oa]|si rinnover[aà] (?:a|al costo di)|(?:nuovo |successivo )prezzo(?: di| sarà)?|pagherai|(?:verr[aà]|sar[aà]) addebitat[oa])\s*[: ]*"#

    private static let itemEnd = #"(?i)^(?:tax|iva|total|totale|amount paid|payment method|metodo di pagamento|order|ordine|your account|il tuo account|questions|domande|by subscribing|abbonandoti)\b"#

    private static func hasOtherItems(in rows: [String]) -> Bool {
        let header = #"(?i)^(?:item|articolo|prodotto)(?: (?:price|prezzo))?(?:\s*:\s*|\s+|$)"#
        let end = itemEnd
        for index in rows.indices {
            let row = rows[index]
            guard let match = first(header, in: row) else { continue }
            let tail = String(row.dropFirst(match[0].count))
            let trail = rows.dropFirst(index + 1).prefix(while: {
                first(end, in: $0) == nil && first(recurring, in: $0) == nil && first(header, in: $0) == nil
            })
            let cells = ([tail] + trail).filter { !$0.isEmpty }.filter {
                first(#"(?i)^(?:price|prezzo)$"#, in: $0) == nil
            }
            // A name split over adjacent cells ("100 GB (App)" / "(by Developer)") is one item.
            var positions = [String]()
            for cell in cells {
                if let last = positions.last, money(in: last).isEmpty, money(in: cell).isEmpty {
                    positions[positions.count - 1] = last + " " + cell
                } else {
                    positions.append(cell)
                }
            }
            let chargeRows = positions.filter { !money(in: $0).isEmpty }
            if chargeRows.count > 1 || chargeRows.contains(where: { unambiguous(money(in: $0)) == nil }) { return true }
            if positions.count > 2 && positions.dropFirst().filter({ money(in: $0).isEmpty }).count > 0 { return true }
        }
        return false
    }

    private static func itemEvidence(in rows: [String]) -> [(name: String, amount: Money?, proof: String)] {
        let header = #"(?i)^(?:item|articolo|prodotto)(?: (?:price|prezzo))?(?:\s*:\s*|\s+|$)"#
        return rows.indices.compactMap { index in
            let row = rows[index]
            guard let heading = first(header, in: row) else { return nil }
            let tail = String(row.dropFirst(heading[0].count))
            let following = rows.dropFirst(index + 1).prefix(3).drop(while: {
                first(#"(?i)^(?:price|prezzo)$"#, in: $0) != nil
            })
            var content = tail.isEmpty ? following.first ?? "" : tail
            var priceCell: String? = nil
            if tail.isEmpty {
                // Rendered tables put every cell on its own line: the name (perhaps over several cells), then its price.
                var parts = [String]()
                for line in rows.dropFirst(index + 1).drop(while: { first(#"(?i)^(?:price|prezzo)$"#, in: $0) != nil }).prefix(4) {
                    if first(itemEnd, in: line) != nil || first(recurring, in: line) != nil { break }
                    if !money(in: line).isEmpty {
                        if parts.isEmpty { parts.append(line) } else { priceCell = line }
                        break
                    }
                    parts.append(line)
                }
                if !parts.isEmpty { content = parts.joined(separator: " ") }
            }
            let pieces = money(in: content)
            let rawPlan: String
            if let range = content.regexRange(moneyToken),
               let currency = unambiguous(pieces), currency.amount >= 0 {
                rawPlan = String(content[..<range.lowerBound])
            } else {
                rawPlan = content
            }
            guard let name = cleanPlan(rawPlan), !content.isEmpty else { return nil }
            let extraPrice = (priceCell ?? following.dropFirst().first).flatMap { line in
                first(#"(?i)^\s*(?:[$€£]|[A-Z]{3}\s*\d|\d)"#, in: line) == nil ? nil : unambiguous(money(in: line))
            }
            return (name, unambiguous(pieces) ?? extraPrice, content)
        }
    }

    private static func planLabel(in rows: [String]) -> String? {
        let names = rows.compactMap { row -> String? in
            guard let match = first(#"(?i)^(?:subscription(?: name)?|plan|abbonamento|piano(?: di abbonamento)?)\s*[:–-]\s*(.+)$"#, in: row)
            else { return nil }
            return cleanPlan(match[1])
        }
        return unique(names)
    }

    private static func inferredPlan(in rows: [String]) -> String? {
        let transition = #"(?: on Google Play| su Google Play| will | is | has | was | renews | ends | è | si rinnover[aà]| si rinnova| sta per | verr[aà]| non si| del tuo account|$)"#
        let active = #"(?i)\b(?:subscription to|subscription for|abbonamento (?:a|ad|per)|resubscribed to|payment for)\s+(.{2,110}?)(?=\#(transition))"#
        let promo = #"(?i)\b(?:introductory (?:offer|price|pricing) for|(?:offerta|prezzo) introduttiv[oa] (?:di|per))\s+(.{2,110}?)(?=\#(transition))"#
        let short = #"(?i)^(?:(?:your|il tuo) )?(.{2,85}?)\s+(?:subscription|abbonamento)(?: from .{1,100}? on Google Play)?\s+(?:(?:will|has|was|is) |(?:si|è|sta) )"#
        return rows.lazy.compactMap { row in
            (first(active, in: row)?[1] ?? first(promo, in: row)?[1] ?? first(short, in: row)?[1]).flatMap(cleanPlan)
        }.first
    }

    private static func cleanPlan(_ raw: String) -> String? {
        let withoutVendor = raw.replacingRegex(#"(?i)\s*\((?:by|di) [^()]{1,100}\)\s*$"#, with: "")
        let trimmed = withoutVendor.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”'.:,;–—")))
        guard (2...100).contains(trimmed.count), trimmed.contains(where: \.isLetter),
              first(#"(?i)^(?:google play|your|your google play|the|price|prezzo|item|articolo|subscription|abbonamento|due to\b|on Google Play\b|auto[- ]renewing\b|thank you\b|total\b|totale\b|order\b|ordine\b|tax\b)"#, in: trimmed) == nil,
              first(#"(?i)\b(?:manage subscriptions|learn how|manage your|gestisci (?:i tuoi )?abbonamenti|privacy policy)\b"#, in: trimmed) == nil,
              money(in: trimmed).isEmpty else { return nil }
        return trimmed
    }

    private static func paymentMethod(in rows: [String]) -> String? {
        let label = #"(?i)^(?:payment method|form of payment|metodo di pagamento|forma di pagamento)\s*:?[ ]*"#
        let supported = #"(?i)\b(?:Revolut|PayPal|Mastercard|Visa|American Express|Amex|Google Play balance|saldo (?:di )?Google Play|Google Pay|Discover|JCB|N26|Wise|Klarna|Satispay)\b"#
        let results = rows.indices.compactMap { index -> String? in
            let row = rows[index]
            guard let found = first(label, in: row) else { return nil }
            let tail = String(row.dropFirst(found[0].count))
            let method = tail.isEmpty && index + 1 < rows.count ? rows[index + 1] : tail
            let candidates = matches(supported, in: method).map { $0[0] }
            if let wallet = candidates.first(where: { ["revolut", "paypal", "n26", "wise"].contains($0.lowercased()) }) {
                return wallet
            }
            return candidates.first.map { $0.lowercased() == "amex" ? "American Express" : $0 }
        }
        return unique(results)
    }

    private static let currencyCodes = #"EUR|USD|GBP|CAD|AUD|NZD|CHF|JPY|INR|BRL|SEK|NOK|DKK|PLN|CZK|HUF"#
    private static let currencySymbol = #"US\$|CA\$|AU\$|NZ\$|R\$|[€£$¥₹]"#
    private static let moneyNumber = #"(?:\d{1,3}(?:[., ]\d{3})+|\d+)(?:[.,]\d{1,2})?"#
    private static let moneyToken = #"(?i)(?<![\p{L}\d.,])(?:[−-]?\s*(?:(?:\#(currencyCodes))\s*)?(?:\#(currencySymbol))\s*\#(moneyNumber)(?:\s*(?:\#(currencyCodes)))?|[−-]?\s*(?:\#(currencyCodes))\s*\#(moneyNumber)(?:\s*(?:\#(currencySymbol)))?|[−-]?\s*\#(moneyNumber)\s*(?:\#(currencySymbol))(?:\s*(?:\#(currencyCodes)))?|[−-]?\s*\#(moneyNumber)\s*(?:\#(currencyCodes)))(?![\p{L}\d]|[.,]\d)"#

    private static func money(in text: String) -> [Money] {
        let format = #"(?i)^([−-]?)\s*(?:(\#(currencyCodes))\s*)?(?:(\#(currencySymbol))\s*)?(\#(moneyNumber))(?:\s*(\#(currencySymbol)))?(?:\s*(\#(currencyCodes)))?$"#
        let mapped = ["€": "EUR", "£": "GBP", "US$": "USD", "CA$": "CAD", "AU$": "AUD", "NZ$": "NZD", "₹": "INR", "R$": "BRL"]
        return matches(moneyToken, in: text).compactMap { token in
            guard let match = first(format, in: token[0].trimmingCharacters(in: .whitespaces)) else { return nil }
            let codes = [match[2], match[6]].filter { !$0.isEmpty }.map { $0.uppercased() }
            let marks = [match[3], match[5]].map { $0.uppercased() }
            let units = Set(codes + marks.compactMap { mapped[$0] })
            guard units.count <= 1 else { return nil }
            let raw = match[4].replacingOccurrences(of: " ", with: "")
            let normalized: String
            if let separator = raw.lastIndex(where: { $0 == "." || $0 == "," }),
               raw.distance(from: raw.index(after: separator), to: raw.endIndex) <= 2 {
                normalized = raw[..<separator].filter(\.isNumber) + "." + raw[raw.index(after: separator)...]
            } else {
                normalized = raw.filter(\.isNumber)
            }
            guard let value = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
            return Money(amount: match[1].isEmpty ? value : -value, currency: units.first)
        }
    }

    private static func unambiguous(_ amounts: [Money]) -> Money? {
        guard let first = amounts.first, amounts.allSatisfy({ $0.amount == first.amount }) else { return nil }
        let units = Set(amounts.compactMap(\.currency))
        guard units.count <= 1 else { return nil }
        return Money(amount: first.amount, currency: units.first)
    }

    private static func explicitCycle(in lines: [String]) -> BillingCycle? {
        let patterns: [(BillingCycle, String)] = [
            (.weekly, #"weekly|per week|every week|settimanale|alla settimana|ogni settimana|/\s*(?:week|wk|settimana|semaine|woche|semana|week)"#),
            (.monthly, #"monthly|per month|every month|mensile|al mese|ogni mese|/\s*(?:month|mo|mese|mois|monat|mes|maand|m[eê]s)"#),
            (.quarterly, #"quarterly|every three months|every 3 months|trimestrale|ogni 3 mesi"#),
            (.yearly, #"annually|annual|yearly|per year|every year|annuale|ogni anno|all['’]anno|/\s*(?:year|yr|anno|an|jahr|a[ñn]o|jaar)"#)
        ]
        // "5,49 €/month": the slash form follows the currency sign directly.
        let cycles = patterns.compactMap { cycle, pattern in
            lines.contains { first("(?i)(?:^|\\b|\\s|(?=/))(?:" + pattern + ")\\b", in: $0) != nil } ? cycle : nil
        }
        return cycles.count == 1 ? cycles.first : nil
    }

    private static func dateFollowing(_ label: String, in lines: [String], relativeTo messageDate: Date) -> Date? {
        let months = #"(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?|gen(?:naio)?|febbraio|marzo|aprile|mag(?:gio)?|giu(?:gno)?|lug(?:lio)?|ago(?:sto)?|set(?:tembre)?|ott(?:obre)?|novembre|dic(?:embre)?)"#
        let value = #"(\d{4}-\d{1,2}-\d{1,2}|\d{1,2}[/.-]\d{1,2}[/.-]\d{4}|\d{1,2} \#(months)\.?(?:,? \d{4})?|\#(months)\.? \d{1,2}(?:,? \d{4})?)\b"#
        let dates = lines.flatMap { line in
            matches(label + value, in: line).compactMap { parsedDate($0[1], context: $0[0], relativeTo: messageDate) }
        }
        return unique(dates)
    }

    private static func parsedDate(_ text: String, context: String, relativeTo messageDate: Date) -> Date? {
        let italian = first(#"(?i)\b(?:data|rinnovo|dal|il|fino|scade|scadrà|ordine|pagamento|termina|terminerà)\b"#, in: context) != nil
        let locale = Locale(identifier: italian ? "it_IT" : "en_US_POSIX")
        let formatter = DateFormatter()
        formatter.locale = locale
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        formatter.calendar = utc
        formatter.timeZone = utc.timeZone
        formatter.isLenient = false
        let hasYear = first(#"\b\d{4}\b"#, in: text) != nil
        let normalized = text.replacingRegex(#"(\p{L})\."#, with: "$1")
        let numeric = italian ? ["d/M/yyyy", "d-M-yyyy", "d.M.yyyy"] : ["M/d/yyyy", "M-d-yyyy", "M.d.yyyy"]
        let formats = ["yyyy-MM-dd", "MMM d, yyyy", "MMMM d, yyyy", "MMM d yyyy", "MMMM d yyyy", "d MMM yyyy", "d MMMM yyyy"] + numeric
        for year in hasYear ? [0] : [utc.component(.year, from: messageDate), utc.component(.year, from: messageDate) + 1] {
            for format in formats {
                formatter.dateFormat = format
                if let date = formatter.date(from: hasYear ? normalized : normalized + " " + String(year)),
                   hasYear || date >= utc.startOfDay(for: messageDate) { return date }
            }
        }
        return nil
    }

    static func productSKU(in source: String) -> String? {
        unique(productSKUs(in: source))
    }

    private static func productSKUs(in source: String) -> [String] {
        matches(#"(?i)https://play\.google\.com/store/account/subscriptions\?[^\s\"'<>]+"#, in: source).compactMap { hit -> String? in
            guard let url = URLComponents(string: hit[0].replacingOccurrences(of: "&amp;", with: "&")),
                  let package = url.queryItems?.first(where: { $0.name == "package" })?.value,
                  let sku = url.queryItems?.first(where: { $0.name == "sku" })?.value,
                  first(#"^[a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+){1,9}$"#, in: package) != nil,
                  first(#"^[a-zA-Z0-9_.-]{1,100}$"#, in: sku) != nil else { return nil }
            return package + ":" + sku
        }
    }

    private static func readable(_ text: String) -> String {
        let stripped = MailRegex.replacing(#"(?is)<(script|style|head)\b[^>]*>.*?</\1\s*>"#, in: text, with: "")
        let blocks = MailRegex.replacing(#"(?i)</?(?:br|div|p|tr|li|h[1-6])\b[^>]*>"#, in: stripped, with: "\n")
        let tags = MailRegex.replacing(#"(?i)</?[a-z][a-z0-9:-]*(?:\s+[^>]*|\s*/)?\s*>"#, in: blocks, with: " ")
        let noLinks = MailRegex.replacing(#"(?i)\(?https?://[^\s<>)]*\)?"#, in: tags, with: "")
        let decoded = MailHTML.decodeEntities(noLinks)
        return MailRegex.replacing(#"[^\S\n\r]+"#, in: decoded, with: " ")
    }

    private static func receiptRows(_ text: String) -> [String] {
        let fields = #"(?:order (?:number|id|date)|(?:numero|data|id) (?:dell['’])?ordine|your account|il tuo account|item price|articolo prezzo|auto[- ]renewing subscription|abbonamento (?:con|a) rinnovo automatico|(?:tax|total|totale|iva|amount paid|importo pagato|price|prezzo|renewal price|prezzo del rinnovo)\s*:|(?:payment method|metodo di pagamento)\s*:|(?:by subscribing|abbonandoti|questions\?|domande\?))"#
        return MailRegex.replacing(#"(?i)[ \t]+(?=\#(fields))"#, in: text, with: "\n")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func sentences(_ text: String) -> [String] {
        let boundary = #"(?<=[.!?])\s+(?=\p{Lu})|[\r\n]+"#
        return MailRegex.replacing(boundary, in: text, with: "\n")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func unique<T: Hashable>(_ values: [T]) -> T? {
        let set = Set(values)
        return set.count == 1 ? set.first : nil
    }

    private static func first(_ pattern: String, in text: String) -> [String]? {
        MailRegex.firstMatch(pattern, in: text)
    }

    private static func matches(_ pattern: String, in text: String) -> [[String]] {
        MailRegex.matches(pattern, in: text)
    }
}

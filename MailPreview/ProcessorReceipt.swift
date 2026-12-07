import Foundation
import OboloCore

/// Fail-closed deterministic parser for Stripe, Paddle, and Lemon Squeezy billing emails
/// (receipts, upcoming/issued invoices, refunds, failed payments, and cancellations).
///
/// Returns `nil` whenever a message looks custom, ambiguous, or lacks clear processor
/// structure—handing it back to `MailExtraction.extract` (gate + on-device model) so
/// nothing is ever dropped or guessed.
struct ProcessorReceipt: Sendable, Equatable {
    enum Processor: String, Sendable, Equatable {
        case stripe
        case paddle
        case lemonSqueezy
    }

    let processor: Processor
    let merchant: String
    let product: String?
    let kind: MailEvidence.Kind
    let amount: Decimal?
    let currency: String?
    let date: Date
    let cycle: BillingCycle?
    let nextChargeDate: Date?
    let accessEnds: Date?
    let reference: String?
    let paymentMethod: String?
    let excerpt: String

    // MARK: - Dispatch

    static func parse(_ message: BillingMessage, date: Date) -> ProcessorReceipt? {
        let parsedSender = MerchantResolver.parseSender(message.sender)
        let domain = parsedSender?.domain.lowercased() ?? ""
        let address = parsedSender?.address.lowercased() ?? ""

        if domain == "paddle.com" || domain == "paddle.net" {
            return parsePaddle(message, date: date, displayName: parsedSender?.name)
        }
        if domain == "lemonsqueezy.com" {
            return parseLemonSqueezy(message, date: date, displayName: parsedSender?.name)
        }
        let isStripeSender = domain == "stripe.com" || address.hasPrefix("invoice+statements")
        if isStripeSender || looksLikeStripeEmail(message) {
            return parseStripe(message, date: date, senderDomain: domain, displayName: parsedSender?.name, isStripeSender: isStripeSender)
        }
        return nil
    }

    // MARK: - Stripe

    private static let stripeRefPattern = #"(?i)\b(?:receipt|invoice)\s*(?:number|no\.?|#)\s*[:#]?\s*([A-Z0-9]{4,12}-\d{3,6})\b"#
    private static let stripePaidLabel = #"(?i)^(?:amount paid|total paid|importo pagato|totale pagato|montant pay[ée]|bezahlter betrag|importe pagado)\b[: ]*"#
    private static let stripePaidInline = #"(?i)\b(?:amount paid|total paid|importo pagato|totale pagato|montant pay[ée]|bezahlter betrag|importe pagado)\b[: ]*"#
    private static let stripeDueLabel = #"(?i)^(?:amount due|total due|balance due|amount to be charged|importo dovuto|montant d[uû]|f[äa]lliger betrag)\b[: ]*"#
    private static let stripeDueInline = #"(?i)\b(?:amount due|total due|balance due|amount to be charged|importo dovuto|montant d[uû]|f[äa]lliger betrag)\b[: ]*"#
    private static let stripeRefundLabel = #"(?i)^(?:amount refunded|refunded amount|total refunded|refund amount|importo rimborsato|montant rembours[ée])\b[: ]*"#
    private static let stripeRefundInline = #"(?i)\b(?:amount refunded|refunded amount|total refunded|refund amount|importo rimborsato|montant rembours[ée])\b[: ]*"#
    private static let stripeDatePaidLabel = #"(?i)^(?:date paid|paid on|data di pagamento|date de paiement)\b[: ]*"#
    private static let stripeDateDueLabel = #"(?i)^(?:date due|due date|payment due|will be charged on|next billing date|scadenza|date d['’][ée]ch[ée]ance)\b[: ]*"#
    private static let stripePaymentMethodLabel = #"(?i)^(?:payment method|metodo di pagamento|moyen de paiement|zahlungsmethode)\b[: ]*"#

    private static func looksLikeStripeEmail(_ message: BillingMessage) -> Bool {
        let combined = message.subject + "\n" + message.body
        var signals = 0
        if firstMatch(stripeRefPattern, in: combined) != nil { signals += 1 }
        if combined.range(of: #"(?i)\b(?:amount paid|amount due|amount refunded)\b"#, options: .regularExpression) != nil { signals += 1 }
        if combined.range(of: #"(?i)\b(?:date paid|payment method)\b"#, options: .regularExpression) != nil { signals += 1 }
        if combined.range(of: #"(?i)\bpowered by stripe\b|stripe\.com"#, options: .regularExpression) != nil { signals += 1 }
        if combined.range(of: #"(?i)\b(?:view invoice|download invoice|download receipt)\b"#, options: .regularExpression) != nil { signals += 1 }
        return signals >= 3
    }

    private static func parseStripe(
        _ message: BillingMessage,
        date: Date,
        senderDomain: String,
        displayName: String?,
        isStripeSender: Bool
    ) -> ProcessorReceipt? {
        let subject = readable(message.subject).replacingOccurrences(of: "\n", with: " ")
        // Price-change or trial-ending notices should go through full extraction.
        if subject.range(of: #"(?i)\b(?:price change|new price|pricing update|trial ending|free trial)\b"#, options: .regularExpression) != nil {
            return nil
        }

        let lines = readableLines(in: message)
        guard !lines.isEmpty else { return nil }
        let body = lines.joined(separator: "\n")

        // Require clear Stripe template markers even for stripe.com senders (so marketing/security
        // emails from Stripe itself never become billing evidence).
        let ref = firstMatch(stripeRefPattern, in: subject + "\n" + body)?[1]
        let hasStripeField = lines.contains {
            firstMatch(stripePaidInline, in: $0) != nil
                || firstMatch(stripeDueInline, in: $0) != nil
                || firstMatch(stripeRefundInline, in: $0) != nil
                || firstMatch(stripeDatePaidLabel, in: $0) != nil
                || firstMatch(stripePaymentMethodLabel, in: $0) != nil
        }
        let isStatusMail = subject.range(of: #"(?i)\b(?:payment.{0,40}(?:failed|unsuccessful|declined)|failed payment|refund|cancell?ed)\b"#, options: .regularExpression) != nil
        guard ref != nil || hasStripeField || (isStripeSender && isStatusMail) else { return nil }

        // Classify kind.
        let kind: MailEvidence.Kind
        let amount: Money?
        var nextChargeDate: Date?
        var accessEnds: Date?

        let isRefund = subject.range(of: #"(?i)\b(?:refund(?:ed)?|credit note|rimborso|remboursement)\b"#, options: .regularExpression) != nil
            || lines.contains { firstMatch(stripeRefundInline, in: $0) != nil }
        let isFailed = subject.range(of: #"(?i)\b(?:payment\b.{0,40}\b(?:failed|unsuccessful|declined)|failed payment|unable to (?:charge|process)|action required.{0,40}payment|pagamento (?:non riuscito|rifiutato))\b"#, options: .regularExpression) != nil
        let isCancelled = subject.range(of: #"(?i)\b(?:subscription\b.{0,40}\b(?:has been |was )?cancell?ed|cancell?ation confirmed|abbonamento annullato)\b"#, options: .regularExpression) != nil
        let hasPaid = lines.contains { firstMatch(stripePaidInline, in: $0) != nil }
            || subject.range(of: #"(?i)\b(?:receipt from|your receipt|invoice .{0,30}paid|ricevuta da)\b"#, options: .regularExpression) != nil
        let isUpcoming = !hasPaid && (
            subject.range(of: #"(?i)\b(?:upcoming invoice|upcoming renewal|invoice from|payment due|renewal reminder)\b"#, options: .regularExpression) != nil
            || lines.contains { firstMatch(stripeDueInline, in: $0) != nil }
        )

        if isRefund {
            kind = .refund
            amount = labeledMoney(in: lines, labelPattern: stripeRefundLabel, inlinePattern: stripeRefundInline)
                ?? labeledMoney(in: lines, labelPattern: stripePaidLabel, inlinePattern: stripePaidInline)
                ?? labeledMoney(in: lines, labelPattern: totalLabel)
        } else if isFailed {
            kind = .paymentFailed
            amount = labeledMoney(in: lines, labelPattern: stripeDueLabel, inlinePattern: stripeDueInline)
                ?? labeledMoney(in: lines, labelPattern: totalLabel)
        } else if isCancelled {
            kind = .cancelled
            amount = nil
            accessEnds = extractAccessEndDate(in: lines, reference: date)
        } else if isUpcoming {
            kind = .upcomingCharge
            amount = labeledMoney(in: lines, labelPattern: stripeDueLabel, inlinePattern: stripeDueInline)
                ?? labeledMoney(in: lines, labelPattern: totalLabel)
            nextChargeDate = labeledDate(in: lines, labelPattern: stripeDateDueLabel, reference: date)
            guard amount != nil else { return nil }
        } else if hasPaid {
            kind = .charge
            amount = labeledMoney(in: lines, labelPattern: stripePaidLabel, inlinePattern: stripePaidInline)
                ?? labeledMoney(in: lines, labelPattern: totalLabel)
            guard let money = amount, money.amount > 0 else { return nil }
        } else {
            return nil
        }

        // Resolve merchant (never "Stripe").
        guard let merchant = extractStripeMerchant(
            subject: subject,
            lines: lines,
            senderDomain: senderDomain,
            displayName: displayName,
            isStripeSender: isStripeSender
        ) else { return nil }

        let product = extractStripeProduct(in: lines, merchant: merchant)
        let cycle = extractCycle(in: lines, reference: date)
        let paymentMethod = labeledValue(in: lines, labelPattern: stripePaymentMethodLabel).flatMap(cleanPaymentMethod)
            ?? extractStripeInlinePaymentMethod(in: lines)
        let proof = buildExcerpt(kind: kind, merchant: merchant, product: product, amount: amount, ref: ref)

        return ProcessorReceipt(
            processor: .stripe,
            merchant: merchant,
            product: product,
            kind: kind,
            amount: amount?.amount,
            currency: amount?.currency,
            date: date,
            cycle: cycle,
            nextChargeDate: nextChargeDate,
            accessEnds: accessEnds,
            reference: ref,
            paymentMethod: paymentMethod,
            excerpt: proof
        )
    }

    private static func extractStripeMerchant(
        subject: String,
        lines: [String],
        senderDomain: String,
        displayName: String?,
        isStripeSender: Bool
    ) -> String? {
        let subjectPatterns = [
            #"(?i)\b(?:your )?(?:receipt|invoice|refund|upcoming invoice|payment receipt) from ([^#\(\[\n]{2,60})"#,
            #"(?i)\byour payment to ([^#\(\[\n]{2,60}?)(?:\s+(?:failed|was|has|is)\b|$)"#,
            #"(?i)\byour subscription (?:with|to) ([^#\(\[\n]{2,60}?)(?:\s+(?:has|was|is|will)\b|$)"#,
            #"(?i)\b(?:ricevuta|fattura|rimborso) da ([^#\(\[\n]{2,60})"#,
        ]
        for pattern in subjectPatterns {
            if let match = firstMatch(pattern, in: subject), let clean = cleanMerchantName(match[1], excluding: ["stripe"]) {
                return clean
            }
        }
        // Sender display name (e.g. "Anthropic, PBC <invoice+statements@mail.anthropic.com>").
        if let displayName, let clean = cleanMerchantName(displayName, excluding: ["stripe"]) {
            return clean
        }
        // Body heading: "Receipt from <Merchant>" / "Invoice from <Merchant>".
        for line in lines.prefix(15) {
            for pattern in subjectPatterns {
                if let match = firstMatch(pattern, in: line), let clean = cleanMerchantName(match[1], excluding: ["stripe"]) {
                    return clean
                }
            }
        }
        // Direct sender domain fallback when the merchant sent Stripe-templated mail from its own domain.
        if !isStripeSender, !senderDomain.isEmpty, senderDomain != "stripe.com" {
            let resolved = MerchantResolver.identity(named: nil, sender: "billing@\(senderDomain)")
            if !MerchantResolver.isUnknown(resolved), !resolved.name.isEmpty {
                return resolved.name
            }
        }
        return nil
    }

    private static func extractStripeProduct(in lines: [String], merchant: String) -> String? {
        guard let summaryIdx = lines.firstIndex(where: { $0.caseInsensitiveCompare("Summary") == .orderedSame }) else {
            return nil
        }
        let window = lines.dropFirst(summaryIdx + 1).prefix(8)
        for line in window {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.range(of: #"(?i)^(?:subtotal|total|amount paid|amount due|tax|vat|discount|credit|unused time|remaining time|qty)\b"#, options: .regularExpression) != nil {
                continue
            }
            if isStandaloneMoney(trimmed) || trimmed.count < 3 || trimmed.count > 90 { continue }
            // Strip trailing quantity/price from flattened table rows ("ChatGPT Plus × 1 $20.00").
            var name = trimmed
                .replacingOccurrences(of: #"\s*[×x]\s*\d+.*$"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s+(?:[$€£¥]|US\$|EUR|USD|GBP|CHF)\s*[\d.,]+.*$"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s+[\d.,]+\s*(?:€|\$|£|EUR|USD|GBP|CHF)\s*$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " -–—·:"))
            guard name.count >= 2, name.caseInsensitiveCompare(merchant) != .orderedSame else { continue }
            // Skip pure date ranges like "Sep 17 – Oct 17, 2026".
            if name.range(of: #"^(?:[A-Z][a-z]{2,8}\s+\d{1,2}|\d{1,2}\s+[A-Z][a-z]{2,8}).*[–—-]"#, options: .regularExpression) != nil {
                continue
            }
            if name.count > 60 { name = String(name.prefix(60)).trimmingCharacters(in: .whitespaces) }
            return name
        }
        return nil
    }

    /// Newer Stripe receipts render payment method inline with the date:
    /// `"Paid on 3 November 2026 with <card-icon> - 4242"`.
    private static func extractStripeInlinePaymentMethod(in lines: [String]) -> String? {
        for line in lines.prefix(15) {
            if let m = firstMatch(#"(?i)\bpaid on\b.{0,40}\bwith\b.{0,25}[-–—•*]\s*(\d{4})\b"#, in: line) {
                return "Card •••• \(m[1])"
            }
        }
        return nil
    }

    // MARK: - Paddle

    private static let paddleRefPattern = #"(?i)\b(?:order|invoice|receipt|transaction)\s*(?:number|no\.?|id|#)\s*[:#]?\s*([A-Z0-9-]{5,32})\b"#
    private static let paddleNextBillingLabel = #"(?i)^(?:next billing date|next payment date|renews on|next renewal|prossimo addebito|prochain pr[ée]l[èe]vement)\b[: ]*"#

    private static func parsePaddle(_ message: BillingMessage, date: Date, displayName: String?) -> ProcessorReceipt? {
        let subject = readable(message.subject).replacingOccurrences(of: "\n", with: " ")
        if subject.range(of: #"(?i)\b(?:price change|verification code|sign in|login|password|support ticket)\b"#, options: .regularExpression) != nil {
            return nil
        }
        let lines = readableLines(in: message)
        guard !lines.isEmpty else { return nil }
        let body = lines.joined(separator: "\n")

        let excluded = ["paddle", "paddle.com", "paddle.com market", "paddle.com market limited", "paddle.com inc"]
        guard let (merchant, product) = extractMerchantOfRecord(
            subject: subject,
            lines: lines,
            displayName: displayName,
            processorNames: excluded
        ) else { return nil }

        let ref = firstMatch(paddleRefPattern, in: subject + "\n" + body)?[1]
        let isRefund = subject.range(of: #"(?i)\b(?:refund(?:ed)?|credit note|rimborso)\b"#, options: .regularExpression) != nil
            || lines.prefix(12).contains { $0.range(of: #"(?i)\b(?:has been refunded|refund (?:issued|processed|confirmation))\b"#, options: .regularExpression) != nil }
        let isFailed = subject.range(of: #"(?i)\b(?:payment\b.{0,40}\b(?:failed|unsuccessful|declined)|unable to process)\b"#, options: .regularExpression) != nil
            || lines.prefix(12).contains { $0.range(of: #"(?i)\b(?:payment (?:failed|was declined|was unsuccessful)|couldn['’]t process your payment)\b"#, options: .regularExpression) != nil }
        let isCancelled = subject.range(of: #"(?i)\b(?:subscription\b.{0,40}\b(?:has been |was )?cancell?ed|cancell?ation)\b"#, options: .regularExpression) != nil
            || lines.prefix(12).contains { $0.range(of: #"(?i)\b(?:your subscription (?:has been |is now )?cancell?ed|will not renew)\b"#, options: .regularExpression) != nil }
        let isUpcoming = subject.range(of: #"(?i)\b(?:upcoming (?:payment|renewal|charge)|renewal reminder|will renew)\b"#, options: .regularExpression) != nil
        let isReceipt = subject.range(of: #"(?i)\b(?:receipt|invoice|order confirmation|payment received|thank you for your (?:purchase|payment|order)|ricevuta|fattura)\b"#, options: .regularExpression) != nil
            || lines.contains { firstMatch(totalLabel, in: $0) != nil || firstMatch(stripePaidLabel, in: $0) != nil }

        let kind: MailEvidence.Kind
        let amount: Money?
        var nextChargeDate = labeledDate(in: lines, labelPattern: paddleNextBillingLabel, reference: date)
        var accessEnds: Date?

        if isRefund {
            kind = .refund
            amount = labeledMoney(in: lines, labelPattern: stripeRefundLabel)
                ?? labeledMoney(in: lines, labelPattern: totalLabel)
        } else if isFailed {
            kind = .paymentFailed
            amount = labeledMoney(in: lines, labelPattern: stripeDueLabel)
                ?? labeledMoney(in: lines, labelPattern: totalLabel)
        } else if isCancelled {
            kind = .cancelled
            amount = nil
            accessEnds = extractAccessEndDate(in: lines, reference: date)
            nextChargeDate = nil
        } else if isUpcoming {
            kind = .upcomingCharge
            amount = labeledMoney(in: lines, labelPattern: stripeDueLabel)
                ?? labeledMoney(in: lines, labelPattern: totalLabel)
            guard amount != nil || nextChargeDate != nil else { return nil }
        } else if isReceipt {
            kind = .charge
            amount = labeledMoney(in: lines, labelPattern: stripePaidLabel)
                ?? labeledMoney(in: lines, labelPattern: totalLabel)
            guard let money = amount, money.amount > 0 else { return nil }
        } else {
            return nil
        }

        let cycle = extractCycle(in: lines, reference: date)
        let paymentMethod = labeledValue(in: lines, labelPattern: stripePaymentMethodLabel).flatMap(cleanPaymentMethod)
        let proof = buildExcerpt(kind: kind, merchant: merchant, product: product, amount: amount, ref: ref)

        return ProcessorReceipt(
            processor: .paddle,
            merchant: merchant,
            product: product,
            kind: kind,
            amount: amount?.amount,
            currency: amount?.currency,
            date: date,
            cycle: cycle,
            nextChargeDate: nextChargeDate,
            accessEnds: accessEnds,
            reference: ref,
            paymentMethod: paymentMethod,
            excerpt: proof
        )
    }

    // MARK: - Lemon Squeezy

    private static func parseLemonSqueezy(_ message: BillingMessage, date: Date, displayName: String?) -> ProcessorReceipt? {
        let subject = readable(message.subject).replacingOccurrences(of: "\n", with: " ")
        if subject.range(of: #"(?i)\b(?:price change|verification code|sign in|login|password|magic link)\b"#, options: .regularExpression) != nil {
            return nil
        }
        let lines = readableLines(in: message)
        guard !lines.isEmpty else { return nil }
        let body = lines.joined(separator: "\n")

        let excluded = ["lemon squeezy", "lemonsqueezy", "lemon squeezy llc"]
        guard let (merchant, product) = extractMerchantOfRecord(
            subject: subject,
            lines: lines,
            displayName: displayName,
            processorNames: excluded
        ) else { return nil }

        let ref = firstMatch(paddleRefPattern, in: subject + "\n" + body)?[1]
        let isRefund = subject.range(of: #"(?i)\b(?:refund(?:ed)?)\b"#, options: .regularExpression) != nil
            || lines.prefix(12).contains { $0.range(of: #"(?i)\b(?:order .{0,30}refunded|has been refunded)\b"#, options: .regularExpression) != nil }
        let isFailed = subject.range(of: #"(?i)\b(?:payment\b.{0,40}\b(?:failed|unsuccessful|declined)|failed payment)\b"#, options: .regularExpression) != nil
        let isCancelled = subject.range(of: #"(?i)\b(?:subscription\b.{0,40}\b(?:has been |was )?cancell?ed|cancell?ed)\b"#, options: .regularExpression) != nil
        let isUpcoming = subject.range(of: #"(?i)\b(?:upcoming (?:payment|renewal)|renews soon|renewal reminder)\b"#, options: .regularExpression) != nil
        let isReceipt = subject.range(of: #"(?i)\b(?:receipt|invoice|order confirmation|thanks for your order|thank you for your order|subscription renewed)\b"#, options: .regularExpression) != nil
            || lines.contains { firstMatch(totalLabel, in: $0) != nil || firstMatch(stripePaidLabel, in: $0) != nil }

        let kind: MailEvidence.Kind
        let amount: Money?
        var nextChargeDate = labeledDate(in: lines, labelPattern: paddleNextBillingLabel, reference: date)
        var accessEnds: Date?

        if isRefund {
            kind = .refund
            amount = labeledMoney(in: lines, labelPattern: stripeRefundLabel)
                ?? labeledMoney(in: lines, labelPattern: totalLabel)
        } else if isFailed {
            kind = .paymentFailed
            amount = labeledMoney(in: lines, labelPattern: stripeDueLabel)
                ?? labeledMoney(in: lines, labelPattern: totalLabel)
        } else if isCancelled {
            kind = .cancelled
            amount = nil
            accessEnds = extractAccessEndDate(in: lines, reference: date)
            nextChargeDate = nil
        } else if isUpcoming {
            kind = .upcomingCharge
            amount = labeledMoney(in: lines, labelPattern: stripeDueLabel)
                ?? labeledMoney(in: lines, labelPattern: totalLabel)
            guard amount != nil || nextChargeDate != nil else { return nil }
        } else if isReceipt {
            kind = .charge
            amount = labeledMoney(in: lines, labelPattern: stripePaidLabel)
                ?? labeledMoney(in: lines, labelPattern: totalLabel)
            guard let money = amount, money.amount > 0 else { return nil }
        } else {
            return nil
        }

        let cycle = extractCycle(in: lines, reference: date)
        let paymentMethod = labeledValue(in: lines, labelPattern: stripePaymentMethodLabel).flatMap(cleanPaymentMethod)
        let proof = buildExcerpt(kind: kind, merchant: merchant, product: product, amount: amount, ref: ref)

        return ProcessorReceipt(
            processor: .lemonSqueezy,
            merchant: merchant,
            product: product,
            kind: kind,
            amount: amount?.amount,
            currency: amount?.currency,
            date: date,
            cycle: cycle,
            nextChargeDate: nextChargeDate,
            accessEnds: accessEnds,
            reference: ref,
            paymentMethod: paymentMethod,
            excerpt: proof
        )
    }

    // MARK: - Merchant-of-Record Extraction (Paddle / Lemon Squeezy)

    private static func extractMerchantOfRecord(
        subject: String,
        lines: [String],
        displayName: String?,
        processorNames: [String]
    ) -> (merchant: String, product: String?)? {
        var merchant: String?
        var product: String?

        // 1. Sender display name ("Setapp via Paddle", "Screen Studio").
        if let displayName, let clean = cleanMerchantName(displayName, excluding: processorNames) {
            merchant = clean
        }

        // 2. Subject patterns ("Your Setapp receipt", "Receipt from Screen Studio", "Your Setapp subscription has been cancelled").
        let subjectPatterns = [
            #"(?i)\b(?:your )?(?:receipt|invoice|order confirmation|refund) (?:from|for) ([^#\(\[\n]{2,60})"#,
            #"(?i)^(?:your )?([^#\(\[\n:]{2,50}?)\s+(?:receipt|invoice|order receipt|subscription|renewal|payment failed)\b"#,
        ]
        if merchant == nil {
            for pattern in subjectPatterns {
                if let match = firstMatch(pattern, in: subject),
                   let clean = cleanMerchantName(match[1], excluding: processorNames) {
                    merchant = clean
                    break
                }
            }
        }

        // 3. Explicit body labels ("Seller: ...", "Merchant: ...", "Store: ...", "Vendor: ...", "Product: ...").
        let merchantBodyPatterns = [
            #"(?i)^(?:merchant|seller|vendor|store|sold by .{0,30} on behalf of|billed by)\s*[:–-]?\s*(.{2,60})$"#,
            #"(?i)\bon behalf of ([^.,;\n]{2,60})"#,
            #"(?i)\b(?:your payment to|thank you for your (?:purchase|order) (?:from|with)|your subscription (?:to|with)) ([^.,;!\n]{2,60})"#,
        ]
        for line in lines.prefix(35) {
            if merchant == nil {
                for pattern in merchantBodyPatterns {
                    if let match = firstMatch(pattern, in: line),
                       let clean = cleanMerchantName(match[1], excluding: processorNames) {
                        merchant = clean
                        break
                    }
                }
            }
            if product == nil, let match = firstMatch(#"(?i)^(?:product|plan|item|subscription)\s*[:–-]\s*(.{2,70})$"#, in: line) {
                let candidate = match[1].trimmingCharacters(in: CharacterSet(charactersIn: " .,:;"))
                if candidate.count >= 2 && !isProcessorName(candidate, excluding: processorNames) {
                    product = candidate
                }
            }
        }

        // 4. If Paddle/Lemon Squeezy only printed a Product line (common on single-product indie apps),
        // use the product as the merchant when no separate seller name appeared.
        if merchant == nil, let productName = product,
           let clean = cleanMerchantName(productName, excluding: processorNames) {
            merchant = clean
            product = nil
        }

        guard let finalMerchant = merchant else { return nil }
        if let p = product, p.caseInsensitiveCompare(finalMerchant) == .orderedSame {
            product = nil
        }
        return (finalMerchant, product)
    }

    // MARK: - Shared Helpers

    private struct Money: Equatable {
        let amount: Decimal
        let currency: String
    }

    private static let totalLabel = #"(?i)^(?:total|total paid|amount|grand total|totale|montant total|gesamtbetrag)\b[: ]*"#

    private static let gmtCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        return cal
    }()

    private static func readable(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{FFFC}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func readableLines(in message: BillingMessage) -> [String] {
        var seenParts = Set<String>()
        var result: [String] = []
        let parts = [message.body] + (message.receiptSections ?? []) + (message.pdfTexts ?? [])
        for part in parts {
            let cleaned = readable(part)
            guard !cleaned.isEmpty, seenParts.insert(cleaned).inserted else { continue }
            for raw in cleaned.split(separator: "\n") {
                let line = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !line.isEmpty {
                    result.append(line)
                }
            }
        }
        return result
    }

    private static func isProcessorName(_ text: String, excluding: [String]) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return true }
        return excluding.contains { lower == $0 || lower.hasPrefix($0 + " ") }
    }

    private static func cleanMerchantName(_ raw: String, excluding: [String]) -> String? {
        var text = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \"'.,:;–—-#()[]"))
        // Strip trailing "(via Paddle.com)" / "via Stripe" / "via Paddle" / "via Lemon Squeezy" / "Billing" / "Receipts".
        text = text.replacingOccurrences(of: #"(?i)\s*\(?\s*via\s+(?:stripe|paddle(?:\.com)?|lemon\s*squeezy)\b[^)]*\)?.*$"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)\s+(?:billing|receipts?|invoices?|payments?|team|support)\s*$"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s+#[A-Z0-9-]+\s*$"#, with: "", options: .regularExpression)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " \"'.,:;–—-#()[]"))
        guard text.count >= 2, text.count <= 60 else { return nil }
        guard !isProcessorName(text, excluding: excluding) else { return nil }
        let generic: Set<String> = ["your", "order", "receipt", "invoice", "payment", "subscription", "monthly", "annual", "yearly", "team", "billing"]
        if generic.contains(text.lowercased()) { return nil }
        return text
    }

    private static func cleanPaymentMethod(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: " :–—-"))
        guard trimmed.count >= 3, trimmed.count <= 45 else { return nil }
        // Guard against image-only Payment Method cells where the next line is a product or heading.
        let looksLikeMethod = trimmed.range(
            of: #"(?i)\b(?:visa|mastercard|amex|american express|discover|diners|jcb|maestro|paypal|apple pay|google pay|sepa|direct debit|link|bank|card|klarna|ideal|bancontact|wire|ach)\b|(?:[-•*]{1,4}\s*\d{4}\b)"#,
            options: .regularExpression
        ) != nil
        guard looksLikeMethod else { return nil }
        return trimmed
    }

    private static func labeledValue(in lines: [String], labelPattern: String) -> String? {
        for (index, line) in lines.enumerated() {
            guard let match = firstMatch(labelPattern, in: line) else { continue }
            let tail = String(line.dropFirst(match[0].count)).trimmingCharacters(in: CharacterSet(charactersIn: " :–—"))
            if !tail.isEmpty { return tail }
            if index + 1 < lines.count {
                let next = lines[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                if !next.isEmpty { return next }
            }
        }
        return nil
    }

    private static func labeledMoney(in lines: [String], labelPattern: String, inlinePattern: String? = nil) -> Money? {
        let fallbackCurrency = declaredCurrency(in: lines)
        for (index, line) in lines.enumerated() {
            guard let match = firstMatch(labelPattern, in: line) else { continue }
            let tail = String(line.dropFirst(match[0].count)).trimmingCharacters(in: .whitespaces)
            if !tail.isEmpty, let money = parseMoney(in: tail, fallbackCurrency: fallbackCurrency) {
                return money
            }
            if index + 1 < lines.count,
               let money = parseMoney(in: lines[index + 1], fallbackCurrency: fallbackCurrency) {
                return money
            }
        }
        if let inlinePattern {
            for line in lines {
                guard let regex = try? NSRegularExpression(pattern: inlinePattern) else { continue }
                let ns = line as NSString
                guard let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
                let after = ns.substring(from: match.range.upperBound).trimmingCharacters(in: .whitespaces)
                if !after.isEmpty, let money = parseMoney(in: String(after.prefix(40)), fallbackCurrency: fallbackCurrency) {
                    return money
                }
            }
        }
        return nil
    }

    private static func labeledDate(in lines: [String], labelPattern: String, reference: Date) -> Date? {
        guard let value = labeledValue(in: lines, labelPattern: labelPattern) else { return nil }
        return parseDate(in: value, reference: reference)
    }

    private static func extractAccessEndDate(in lines: [String], reference: Date) -> Date? {
        let pattern = #"(?i)\b(?:access until|active until|ends on|effective|valid until|fino al|jusqu['’]au)\s+([A-Za-z0-9,./ -]{6,25})"#
        for line in lines.prefix(30) {
            if let match = firstMatch(pattern, in: line), let parsed = parseDate(in: match[1], reference: reference) {
                return parsed
            }
        }
        return nil
    }

    private static func extractCycle(in lines: [String], reference: Date) -> BillingCycle? {
        let text = lines.prefix(40).joined(separator: "\n")
        // 1. Explicit service period ("Sep 17 – Oct 17, 2026" or "Sep 17, 2026 – Sep 17, 2027").
        if let range = firstMatch(#"(?i)([A-Z][a-z]{2,8}\s+\d{1,2}(?:,?\s+\d{4})?|\d{1,2}\s+[A-Z][a-z]{2,8}(?:\s+\d{4})?)\s*[–—-]\s*([A-Z][a-z]{2,8}\s+\d{1,2},?\s+\d{4}|\d{1,2}\s+[A-Z][a-z]{2,8}\s+\d{4})"#, in: text) {
            if let end = parseDate(in: range[2], reference: reference),
               let start = parseDate(in: range[1], reference: end) {
                let days = abs(end.timeIntervalSince(start) / 86_400)
                if (26...35).contains(days) { return .monthly }
                if (84...98).contains(days) { return .quarterly }
                if (355...376).contains(days) { return .yearly }
            }
        }
        // 2. Explicit cycle wording.
        var found = Set<BillingCycle>()
        if text.range(of: #"(?i)\b(?:per month|/\s*mo(?:nth)?|monthly|billed monthly|mensile|mensuel|monatlich)\b"#, options: .regularExpression) != nil {
            found.insert(.monthly)
        }
        if text.range(of: #"(?i)\b(?:per year|/\s*yr|/\s*year|yearly|annual(?:ly)?|billed annually|annuale|annuel|j[äa]hrlich)\b"#, options: .regularExpression) != nil {
            found.insert(.yearly)
        }
        if text.range(of: #"(?i)\b(?:quarterly|every 3 months|trimestrale)\b"#, options: .regularExpression) != nil {
            found.insert(.quarterly)
        }
        if text.range(of: #"(?i)\b(?:weekly|per week|/\s*week)\b"#, options: .regularExpression) != nil {
            found.insert(.weekly)
        }
        return found.count == 1 ? found.first : nil
    }

    private static func isStandaloneMoney(_ text: String) -> Bool {
        text.range(of: #"^(?:[−+-]?\s*(?:US\$|CA\$|A\$|[$€£¥]|EUR|USD|GBP|CHF)\s*\d[\d.,\s]*|\d[\d.,\s]*\s*(?:€|\$|£|EUR|USD|GBP|CHF))$"#, options: .regularExpression) != nil
    }

    private static func declaredCurrency(in lines: [String]) -> String? {
        for line in lines.prefix(30) {
            if let match = firstMatch(#"(?i)\b(?:currency|valuta|divisa)\s*[:–-]?\s*(EUR|USD|GBP|CHF|CAD|AUD|JPY|SEK|NOK|DKK|PLN)\b"#, in: line) {
                return match[1].uppercased()
            }
        }
        return nil
    }

    private static func parseMoney(in text: String, fallbackCurrency: String?) -> Money? {
        let patterns: [(String, Int, Int)] = [
            // Symbol or code before number: "US$20.00", "$20.00", "€13,99", "EUR 29.95"
            (#"(US\$|CA\$|A\$|EUR|USD|GBP|CHF|CAD|AUD|JPY|SEK|NOK|DKK|PLN|[€$£¥])\s*(\d{1,3}(?:[.,\s']\d{3})*(?:[.,]\d{1,2})?|\d+(?:[.,]\d{1,2})?)"#, 1, 2),
            // Number before symbol or code: "13,99 €", "29.95 EUR"
            (#"(\d{1,3}(?:[.,\s']\d{3})*(?:[.,]\d{1,2})?|\d+(?:[.,]\d{1,2})?)\s*(EUR|USD|GBP|CHF|CAD|AUD|JPY|SEK|NOK|DKK|PLN|[€$£¥])"#, 2, 1),
        ]
        for (pattern, currGroup, numGroup) in patterns {
            guard let match = firstMatch(pattern, in: text) else { continue }
            guard let parsed = StatementCSVParser.parseMoney(match[numGroup]) else { continue }
            let currency = mapCurrency(match[currGroup]) ?? fallbackCurrency
            guard let currency else { continue }
            return Money(amount: abs(parsed.value), currency: currency)
        }
        if let fallbackCurrency,
           let match = firstMatch(#"(\d{1,3}(?:[.,\s']\d{3})*[.,]\d{2}|\d+[.,]\d{2})"#, in: text),
           let parsed = StatementCSVParser.parseMoney(match[1]) {
            return Money(amount: abs(parsed.value), currency: fallbackCurrency)
        }
        return nil
    }

    private static func mapCurrency(_ raw: String) -> String? {
        switch raw.uppercased() {
        case "€", "EUR": "EUR"
        case "$", "US$", "USD": "USD"
        case "£", "GBP": "GBP"
        case "¥", "JPY": "JPY"
        case "CA$", "CAD": "CAD"
        case "A$", "AUD": "AUD"
        case "CHF", "SEK", "NOK", "DKK", "PLN": raw.uppercased()
        default: nil
        }
    }

    private static let monthMap: [String: Int] = [
        "jan": 1, "january": 1, "gen": 1, "gennaio": 1, "janv": 1, "janvier": 1, "januar": 1,
        "feb": 2, "february": 2, "febbraio": 2, "fev": 2, "fevrier": 2, "februar": 2,
        "mar": 3, "march": 3, "marzo": 3, "mars": 3, "marz": 3,
        "apr": 4, "april": 4, "aprile": 4, "avr": 4, "avril": 4,
        "may": 5, "mag": 5, "maggio": 5, "mai": 5,
        "jun": 6, "june": 6, "giu": 6, "giugno": 6, "juin": 6, "juni": 6,
        "jul": 7, "july": 7, "lug": 7, "luglio": 7, "juil": 7, "juillet": 7, "juli": 7,
        "aug": 8, "august": 8, "ago": 8, "agosto": 8, "aout": 8,
        "sep": 9, "sept": 9, "september": 9, "set": 9, "settembre": 9, "septembre": 9,
        "oct": 10, "october": 10, "ott": 10, "ottobre": 10, "octobre": 10, "okt": 10, "oktober": 10,
        "nov": 11, "november": 11, "novembre": 11,
        "dec": 12, "december": 12, "dic": 12, "dicembre": 12, "decembre": 12, "dez": 12, "dezember": 12,
    ]

    private static func parseDate(in raw: String, reference: Date) -> Date? {
        let refYear = gmtCalendar.component(.year, from: reference)
        // ISO YYYY-MM-DD
        if let m = firstMatch(#"\b(\d{4})-(\d{2})-(\d{2})\b"#, in: raw),
           let y = Int(m[1]), let mo = Int(m[2]), let d = Int(m[3]) {
            return makeDate(year: y, month: mo, day: d)
        }
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        // "Sep 17, 2026" or "Sep 17th, 2026" or "Sep 17"
        if let m = firstMatch(#"\b([a-z]{3,9})\.?\s+(\d{1,2})(?:st|nd|rd|th)?(?:,?\s+(\d{4}))?\b"#, in: folded),
           let mo = monthMap[m[1]], let d = Int(m[2]) {
            let y = Int(m[3]) ?? refYear
            return makeDate(year: y, month: mo, day: d)
        }
        // "17 Sep 2026" or "4th December 2022" or "17 Sep"
        if let m = firstMatch(#"\b(\d{1,2})(?:st|nd|rd|th)?\s+([a-z]{3,9})\.?(?:\s+(\d{4}))?\b"#, in: folded),
           let d = Int(m[1]), let mo = monthMap[m[2]] {
            let y = Int(m[3]) ?? refYear
            return makeDate(year: y, month: mo, day: d)
        }
        return nil
    }

    private static func makeDate(year: Int, month: Int, day: Int) -> Date? {
        guard (2000...2100).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        guard let d = DateComponents(calendar: gmtCalendar, timeZone: .gmt, year: year, month: month, day: day).date else { return nil }
        let check = gmtCalendar.dateComponents([.year, .month, .day], from: d)
        guard check.year == year && check.month == month && check.day == day else { return nil }
        return d
    }

    private static func buildExcerpt(kind: MailEvidence.Kind, merchant: String, product: String?, amount: Money?, ref: String?) -> String {
        var parts: [String] = []
        if let product { parts.append(product) } else { parts.append(merchant) }
        if let amount {
            parts.append("\(amount.amount) \(amount.currency)")
        } else if kind == .cancelled {
            parts.append("Cancelled")
        } else if kind == .paymentFailed {
            parts.append("Payment failed")
        }
        if let ref { parts.append("#\(ref)") }
        return parts.joined(separator: " · ")
    }

    private static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<match.numberOfRanges).map { idx in
            let range = match.range(at: idx)
            return range.location == NSNotFound ? "" : ns.substring(with: range)
        }
    }
}

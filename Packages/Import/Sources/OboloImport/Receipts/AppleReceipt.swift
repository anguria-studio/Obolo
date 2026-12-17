import Foundation
import OboloCore

/// Deterministic reader for mail from Apple's billing sender (`email.apple.com`): App Store and
/// iCloud+ invoices, and the subscription notices (renewal, expiring, confirmation, iCloud+ charge
/// reminder).
///
/// The reader never guesses. `parse` returns nil ("not recognised", the general reader takes over)
/// whenever the structure does not check out, an empty array when the mail was recognised but
/// records nothing (an invoice of one-off purchases only), and items otherwise.
///
/// Invoices are read by structure rather than by label words. Both layouts Apple sends are handled:
/// the older one (labels in capitals on their own line, the value on the next) and the newer one
/// (`Label:Value` glued on one line). After the header come item blocks, each one ending in a line
/// that is only a price and an optional VAT part; then the totals, whose last price-only line must
/// equal the sum of the items. U+FFFC (the inline image Mail shows before each item) delimits the
/// blocks when present. Within a block the first line is the title, the second the plan, and a
/// subscription has its renewal date (a date after the mail's date) on the third line.
///
/// Notices are recognised only from wording observed in English and Italian mail.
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

    static func isAppleSender(_ sender: String) -> Bool {
        MerchantResolver.channel(forSender: sender) == .appStore
    }

    static func isExcludedSubject(_ subject: String) -> Bool {
        subject.matchesRegex(excludedSubject)
    }

    /// nil when the message is not recognised; an empty array when it is recognised and records nothing.
    static func parse(_ message: BillingMessage, date: Date) -> [AppleReceipt]? {
        guard isAppleSender(message.sender), !isExcludedSubject(message.subject) else { return nil }
        let reader = Reader(subject: message.subject, date: date)
        for text in [message.body] + (message.receiptSections ?? []) {
            let lines = Line.split(text)
            guard !lines.isEmpty else { continue }
            switch reader.invoice(lines) {
            case .found(let items): return items
            case .unclear: continue
            case .absent:
                if case .found(let items) = reader.notice(lines) { return items }
            }
        }
        return nil
    }

    // MARK: - Lines

    struct Line: Equatable {
        let text: String
        let isMarker: Bool

        /// Splits on line feeds and U+2028, turns no-break spaces into spaces, trims, drops blank lines,
        /// and turns each U+FFFC into a marker line of its own.
        static func split(_ text: String) -> [Line] {
            var lines = [Line]()
            let pieces = text.split(omittingEmptySubsequences: false) {
                $0 == "\n" || $0 == "\r\n" || $0 == "\r" || $0 == "\u{2028}" || $0 == "\u{2029}"
            }
            for piece in pieces {
                var value = String(piece)
                for space in ["\u{00A0}", "\u{202F}", "\u{2007}", "\u{2009}", "\t"] {
                    value = value.replacingOccurrences(of: space, with: " ")
                }
                for invisible in ["\u{200B}", "\u{200C}", "\u{200D}", "\u{FEFF}"] {
                    value = value.replacingOccurrences(of: invisible, with: "")
                }
                let markerFirst = value.firstIndex(of: "\u{FFFC}").map {
                    value[..<$0].trimmingCharacters(in: .whitespaces).isEmpty
                }
                value = value.replacingOccurrences(of: "\u{FFFC}", with: " ")
                    .replacingRegex(#" {2,}"#, with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if markerFirst == true { lines.append(Line(text: "", isMarker: true)) }
                if !value.isEmpty { lines.append(Line(text: value, isMarker: false)) }
                if markerFirst == false { lines.append(Line(text: "", isMarker: true)) }
            }
            return lines
        }
    }

    enum Reading: Equatable {
        /// The layout is not there at all.
        case absent
        /// The layout is there but does not check out.
        case unclear
        case found([AppleReceipt])
    }

    // MARK: - Reader

    struct Reader {
        let subject: String
        let date: Date
        /// The mail's calendar day (UTC midnight), the reference for every date read.
        let day: Date

        init(subject: String, date: Date) {
            self.subject = subject
            self.date = date
            self.day = AppleReceipt.utc.startOfDay(for: date)
        }

        // MARK: Invoices

        private enum Layout { case older, newer }

        private struct Block {
            let lines: [String]
            let price: MailExtraction.Money
        }

        private struct Header {
            let end: Int
            let layout: Layout
            let orderID: String?
        }

        func invoice(_ lines: [Line]) -> Reading {
            guard let found = invoiceHeader(lines) else { return .absent }
            guard let header = found else { return .unclear }
            guard let (blocks, end) = itemBlocks(lines, from: header.end, layout: header.layout), !blocks.isEmpty else {
                return .unclear
            }

            // Every item shares one currency and the invoice total is their sum.
            let currencies = Set(blocks.map { $0.price.currency ?? "" })
            guard currencies.count == 1, let currency = currencies.first, !currency.isEmpty else { return .unclear }
            let totals = lines[end...].filter { !$0.isMarker }.compactMap { AppleReceipt.priceOnly($0.text) }
            let sum = blocks.reduce(Decimal(0)) { $0 + $1.price.value }
            guard let total = totals.last, total.value == sum, total.currency == currency else { return .unclear }

            var items = [AppleReceipt]()
            for block in blocks {
                switch item(block, orderID: header.orderID) {
                case .unclear: return .unclear
                case .oneOff: continue
                case .subscription(let receipt): items.append(receipt)
                }
            }
            return .found(items)
        }

        /// nil: no invoice header. `.some(nil)`: a header that does not check out.
        private func invoiceHeader(_ lines: [Line]) -> Header?? {
            // Newer layout: a run of at least three `Label:Value` lines carrying an order or document number.
            var runs = [Range<Int>]()
            var index = 0
            while index < lines.count {
                guard AppleReceipt.isGluedField(lines[index]) else { index += 1; continue }
                var end = index
                while end < lines.count, AppleReceipt.isGluedField(lines[end]) { end += 1 }
                if end - index >= 3 { runs.append(index..<end) }
                index = end
            }
            let headed = runs.filter { run in
                run.contains { AppleReceipt.isIdentifier(AppleReceipt.gluedValue(lines[$0].text)) }
            }
            if !headed.isEmpty {
                guard headed.count == 1, let run = headed.first else { return .some(nil) }
                let orders = run.map { AppleReceipt.gluedValue(lines[$0].text) }.filter(AppleReceipt.isOrderID)
                return .some(Header(end: run.upperBound, layout: .newer, orderID: orders.count == 1 ? orders[0] : nil))
            }

            // Older layout: capital labels, each followed by its value, from the order or document number on.
            guard let start = lines.indices.first(where: { index in
                AppleReceipt.isCapitalLabel(lines[index]) && index + 1 < lines.count
                    && !lines[index + 1].isMarker && AppleReceipt.isIdentifier(lines[index + 1].text)
            }) else { return nil }
            // Back over the label/value pairs before it; a label there whose value is missing ("ORDER ID"
            // followed by "SEQUENCE NO.") leaves the header unclear.
            var first = start
            while first >= 2, AppleReceipt.isCapitalLabel(lines[first - 2]), !lines[first - 1].isMarker,
                  !AppleReceipt.isCapitalLabel(lines[first - 1]) {
                first -= 2
            }
            if first > 0, AppleReceipt.isCapitalLabel(lines[first - 1]) { return .some(nil) }
            var orders = [String]()
            var cursor = start
            while cursor < lines.count, AppleReceipt.isCapitalLabel(lines[cursor]) {
                guard cursor + 1 < lines.count, !lines[cursor + 1].isMarker,
                      !AppleReceipt.isCapitalLabel(lines[cursor + 1]) else { return .some(nil) }
                if AppleReceipt.isOrderID(lines[cursor + 1].text) { orders.append(lines[cursor + 1].text) }
                cursor += 2
            }
            return .some(Header(end: cursor, layout: .older, orderID: orders.count == 1 ? orders[0] : nil))
        }

        /// Item blocks from the end of the header to the start of the totals, or nil when any line
        /// in between is not accounted for.
        private func itemBlocks(_ lines: [Line], from start: Int, layout: Layout) -> ([Block], Int)? {
            let count = lines.count
            let firstPrice = (start..<count).first { !lines[$0].isMarker && AppleReceipt.priceOnly(lines[$0].text) != nil } ?? count
            let markers = (start..<firstPrice).contains { lines[$0].isMarker }
            var index = start
            if markers {
                guard let first = (start..<count).first(where: { lines[$0].isMarker }), first - start <= 1,
                      (start..<first).allSatisfy({ AppleReceipt.isHeading(lines[$0].text) }),
                      layout == .older || first == start else { return nil }
                index = first
            } else if layout == .older, index < count, AppleReceipt.isKnownHeading(lines[index].text) {
                index += 1
            }

            var blocks = [Block]()
            while true {
                if markers {
                    guard index < count, lines[index].isMarker else { return nil }
                    index += 1
                }
                guard let priceIndex = (index..<count).first(where: {
                    lines[$0].isMarker || AppleReceipt.priceOnly(lines[$0].text) != nil
                }), !lines[priceIndex].isMarker, priceIndex > index,
                    let price = AppleReceipt.priceOnly(lines[priceIndex].text) else { return nil }
                let body = lines[index..<priceIndex].map(\.text)
                index = priceIndex + 1

                // VAT: a label with its amount glued on, or a label line followed by a price-only line.
                if index < count, !lines[index].isMarker, lines[index].text.contains(where: \.isLetter) {
                    let text = lines[index].text
                    let money = MailExtraction.moneyTokens(in: text).filter(\.hasMarker)
                    if money.count == 1, AppleReceipt.endsWithAmount(text) {
                        guard money[0].value < price.value else { return nil }
                        index += 1
                    } else if money.isEmpty, index + 1 < count, !lines[index + 1].isMarker,
                              let tax = AppleReceipt.priceOnly(lines[index + 1].text) {
                        guard tax.value < price.value else { return nil }
                        index += 2
                    }
                }
                blocks.append(Block(lines: body, price: price))

                guard index < count else { break }
                if markers {
                    if lines[index].isMarker { continue }
                    if layout == .older, index + 1 < count, lines[index + 1].isMarker, AppleReceipt.isHeading(lines[index].text) {
                        index += 1
                        continue
                    }
                    break
                }
                if AppleReceipt.isTotalsStart(lines[index].text) { break }
                if layout == .older, AppleReceipt.isKnownHeading(lines[index].text) { index += 1 }
            }
            return (blocks, index)
        }

        private enum Item {
            case subscription(AppleReceipt)
            case oneOff
            case unclear
        }

        private func item(_ block: Block, orderID: String?) -> Item {
            let lines = block.lines
            guard let title = lines.first, AppleReceipt.isNameLine(title) else { return .unclear }
            for line in lines {
                // A price, a VAT rate or an address inside an item: the block is not what it seems.
                if !MailExtraction.moneyTokens(in: line).filter(\.hasMarker).isEmpty || line.contains("%") || line.contains("@") {
                    return .unclear
                }
            }
            let dated = lines.indices.filter { !AppleReceipt.dates(in: lines[$0], day: day).isEmpty }
            if dated.isEmpty {
                // A one-off purchase: no renewal date, no renewal wording and no stated period.
                if lines.contains(where: { $0.matchesRegex(AppleReceipt.renewalWord) }) { return .unclear }
                if lines.count >= 2, !AppleReceipt.plan(lines[1]).cycles.isEmpty { return .unclear }
                return .oneOff
            }
            guard dated == [2], lines.count <= 5 else { return .unclear }
            let expressions = AppleReceipt.dates(in: lines[2], day: day)
            guard expressions.count == 1, let renewalExpression = expressions.first, renewalExpression.hasYear else { return .unclear }
            guard block.price.value > 0 else { return .unclear }

            let planLine = lines[1]
            guard AppleReceipt.isNameLine(planLine) else { return .unclear }
            let plan = AppleReceipt.plan(planLine)
            guard Set(plan.cycles).count <= 1 else { return .unclear }
            let stated = plan.cycles.first
            guard let renewal = AppleReceipt.pick(renewalExpression.readings, after: day, strictly: true, cycle: stated) else {
                return .unclear
            }
            let cycle = stated ?? AppleReceipt.cycle(from: day, to: renewal)

            let merchant: String
            let product: String?
            if AppleReceipt.isICloud(title) {
                guard let size = AppleReceipt.storageSize(in: [title, planLine]) else { return .unclear }
                merchant = AppleReceipt.iCloudName
                product = size
            } else {
                merchant = AppleReceipt.merchantName(title)
                product = plan.name.isEmpty ? nil : plan.name
            }
            return .subscription(AppleReceipt.make(merchant: merchant, product: product, price: block.price, date: date,
                                                   renewal: renewal, accessEnd: nil, orderID: orderID, cycle: cycle,
                                                   kind: .payment, subject: subject))
        }

        // MARK: Notices

        func notice(_ lines: [Line]) -> Reading {
            if subject.matchesRegex(AppleReceipt.iCloudChargeSubject) { return iCloudChargeReminder(lines) }
            guard let titleIndex = lines.firstIndex(where: { !$0.isMarker }),
                  let kind = AppleReceipt.noticeKinds[MailExtraction.fold(lines[titleIndex].text)] else { return .absent }
            guard titleIndex + 1 < lines.count, lines[titleIndex + 1].isMarker else { return .unclear }
            // A price change is the general reader's job.
            if lines.contains(where: { $0.text.matchesRegex(AppleReceipt.increaseWord) }) { return .unclear }
            let start = titleIndex + 2
            let header = noticeHeader(lines, from: start)
                ?? (kind == .started ? confirmationFields(lines, from: start) : nil)
            guard let header else { return .unclear }
            let letter = lines[header.end...].filter { !$0.isMarker }.map(\.text)

            // The letter's own "App" field, when there is one, must name the same app.
            if let field = AppleReceipt.field(after: AppleReceipt.appLabel, in: letter),
               header.merchant != AppleReceipt.iCloudName, AppleReceipt.merchantName(field) != header.merchant {
                return .unclear
            }

            let expressions = letter.flatMap { AppleReceipt.dates(in: $0, day: day) }
            switch kind {
            case .cancelled:
                let ahead = expressions.filter { expression in expression.readings.contains { $0 >= day } }
                guard ahead.count == 1, let end = AppleReceipt.pick(ahead[0].readings, after: day, strictly: false, cycle: header.cycle),
                      end.timeIntervalSince(day) <= 400 * 86_400 else { return .unclear }
                return .found([AppleReceipt.make(merchant: header.merchant, product: header.product, price: nil, date: date,
                                                 renewal: nil, accessEnd: end, orderID: nil, cycle: header.cycle,
                                                 kind: .cancelled, subject: subject)])
            default:
                let ahead = expressions.filter { expression in expression.hasYear && expression.readings.contains { $0 > day } }
                // The date on the price line when it has one (a trial starts earlier), else the letter's only
                // future date; any other future date in the letter must be that same one.
                let stated = header.priceDates.isEmpty ? Array(ahead.prefix(1)) : header.priceDates
                guard stated.count == 1, stated[0].hasYear, !ahead.isEmpty,
                      Set(ahead.map(\.readings)) == [stated[0].readings],
                      let renewal = AppleReceipt.pick(stated[0].readings, after: day, strictly: true, cycle: header.cycle),
                      let price = header.price, price.value > 0 else { return .unclear }
                return .found([AppleReceipt.make(merchant: header.merchant, product: header.product, price: price, date: date,
                                                 renewal: renewal, accessEnd: nil, orderID: nil, cycle: header.cycle,
                                                 kind: kind, subject: subject)])
            }
        }

        private struct NoticeHeader {
            let merchant: String
            let product: String?
            let price: MailExtraction.Money?
            let cycle: BillingCycle?
            /// The first line after the header.
            let end: Int
            /// Dates on the line that carries the price ("35,00 €/month, starting 24 November 2026").
            var priceDates: [DateExpression] = []
        }

        /// The block under the notice title: app title, group name, plan with its period, price per period;
        /// or for iCloud+: plan with its storage, period, renewal price.
        private func noticeHeader(_ lines: [Line], from start: Int) -> NoticeHeader? {
            guard start <= lines.count else { return nil }
            let texts = Array(lines[start...].prefix { !$0.isMarker }.prefix(4).map(\.text))
            guard texts.count >= 3 else { return nil }

            if AppleReceipt.isICloud(texts[0]) {
                guard let size = AppleReceipt.storageSize(in: [texts[0]]),
                      let period = AppleReceipt.period(texts[1]) else { return nil }
                let money = MailExtraction.moneyTokens(in: texts[2]).filter(\.hasMarker)
                let cues = MailExtraction.cycleCues(in: texts[2])
                guard money.count == 1, cues.isSubset(of: [period]) else { return nil }
                return NoticeHeader(merchant: AppleReceipt.iCloudName, product: size, price: money[0], cycle: period, end: start + 3)
            }

            guard texts.count == 4, AppleReceipt.isNameLine(texts[0]), AppleReceipt.isNameLine(texts[1]),
                  AppleReceipt.isNameLine(texts[2]) else { return nil }
            let plan = AppleReceipt.plan(texts[2])
            guard plan.bracketed, Set(plan.cycles).count == 1, let cycle = plan.cycles.first,
                  let rate = AppleReceipt.pricePerPeriod(texts[3]), rate.cycle == cycle else { return nil }
            return NoticeHeader(merchant: AppleReceipt.merchantName(texts[0]), product: plan.name.isEmpty ? nil : plan.name,
                                price: rate.price, cycle: cycle, end: start + 4)
        }

        /// A confirmation whose header names only the group: the letter's App, Subscription and
        /// Renewal Price fields.
        private func confirmationFields(_ lines: [Line], from start: Int) -> NoticeHeader? {
            guard start <= lines.count else { return nil }
            let letter = lines[start...].filter { !$0.isMarker }.map(\.text)
            guard let app = AppleReceipt.field(after: AppleReceipt.appLabel, in: letter), AppleReceipt.isNameLine(app),
                  let subscription = AppleReceipt.field(after: AppleReceipt.subscriptionLabel, in: letter),
                  let renewalPrice = AppleReceipt.field(after: AppleReceipt.renewalPriceLabel, in: letter),
                  let rate = AppleReceipt.pricePerPeriod(renewalPrice) else { return nil }
            let plan = AppleReceipt.plan(subscription)
            guard Set(plan.cycles).count <= 1, plan.cycles.first.map({ $0 == rate.cycle }) ?? true else { return nil }
            return NoticeHeader(merchant: AppleReceipt.merchantName(app), product: plan.name.isEmpty ? nil : plan.name,
                                price: rate.price, cycle: rate.cycle, end: start,
                                priceDates: AppleReceipt.dates(in: renewalPrice, day: day))
        }

        /// "You will be charged for your iCloud+ plan in 20 days": one sentence with the storage, the price,
        /// the period and the renewal date.
        private func iCloudChargeReminder(_ lines: [Line]) -> Reading {
            let priced = lines.filter { !$0.isMarker && !MailExtraction.moneyTokens(in: $0.text).filter(\.hasMarker).isEmpty }
            guard priced.count == 1 else { return .unclear }
            let sentence = priced[0].text
            let money = MailExtraction.moneyTokens(in: sentence).filter(\.hasMarker)
            let cues = MailExtraction.cycleCues(in: sentence)
            let expressions = AppleReceipt.dates(in: sentence, day: day)
            guard money.count == 1, money[0].value > 0, cues.count == 1, let cycle = cues.first,
                  let size = AppleReceipt.storageSize(in: [sentence]),
                  expressions.count == 1, expressions[0].hasYear,
                  let renewal = AppleReceipt.pick(expressions[0].readings, after: day, strictly: true, cycle: cycle) else {
                return .unclear
            }
            return .found([AppleReceipt.make(merchant: AppleReceipt.iCloudName, product: size, price: money[0], date: date,
                                             renewal: renewal, accessEnd: nil, orderID: nil, cycle: cycle,
                                             kind: .renewalReminder, subject: subject)])
        }
    }

    // MARK: - Building

    private static let iCloudName = "iCloud+"

    private static func make(merchant: String, product: String?, price: MailExtraction.Money?, date: Date, renewal: Date?,
                             accessEnd: Date?, orderID: String?, cycle: BillingCycle?, kind: Kind, subject: String) -> AppleReceipt {
        let amount = price.map { amount in
            [NSDecimalNumber(decimal: amount.value).stringValue, amount.currency].compactMap { $0 }.joined(separator: " ")
        }
        let excerpt = [subject, merchant, product, amount].compactMap { $0 }.joined(separator: " · ")
        return AppleReceipt(merchant: merchant, plan: product, amount: price?.value,
                            currency: price.flatMap { resolveCurrency($0.currency) },
                            date: date, renewalDate: renewal, accessEndDate: accessEnd, orderID: orderID, cycle: cycle,
                            kind: kind, excerpt: String(excerpt.prefix(280)))
    }

    private static func resolveCurrency(_ marker: String?) -> String? {
        guard let marker else { return nil }
        if marker == "$" { return "USD" }
        // "kr" names several currencies; without the country it is not read.
        if marker == "KR" { return nil }
        return marker
    }

    // MARK: - Line shapes

    /// `Order ID:MXXL4AB1CD`: a short label glued to a value without spaces.
    private static func isGluedField(_ line: Line) -> Bool {
        !line.isMarker && line.text.matchesRegex(#"^[^\s:][^:]{0,40}:[^\s:]\S*$"#)
    }

    private static func gluedValue(_ text: String) -> String {
        text.firstIndex(of: ":").map { String(text[text.index(after: $0)...]) } ?? ""
    }

    /// An order number ("MXXL4AB1CD") or a document number (digits only).
    private static func isIdentifier(_ value: String) -> Bool {
        isOrderID(value) || value.matchesRegex(#"^\d{8,20}$"#)
    }

    /// One token of capitals and digits: "MXXL4AB1CD", or ten capitals with no digit ("MXXLZFVDNY").
    /// Never contains a space or punctuation, which is what sets it apart from a capital label.
    private static func isOrderID(_ value: String) -> Bool {
        value.matchesRegex(#"^(?=[A-Z0-9]*[A-Z])(?=[A-Z0-9]*\d)[A-Z0-9]{8,14}$"#) || value.matchesRegex(#"^[A-Z]{10}$"#)
    }

    /// `ORDER ID`, `N. DOCUMENTO`: capitals only, no digits, with a space or a full stop as every label
    /// observed has. So a one-token value ("MXXLZFVDNY", a country code "ITA") is never a label.
    private static func isCapitalLabel(_ line: Line) -> Bool {
        !line.isMarker && line.text.count <= 40 && !isOrderID(line.text)
            && line.text.matchesRegex(#"^(?=(?:.*\p{Lu}){2})(?=.*[\s.])[\p{Lu}\s.°º'’&/-]+$"#)
    }

    /// A section heading of the older layout ("App Store", "iCloud+"): a short name, nothing else.
    private static func isHeading(_ text: String) -> Bool {
        text.count <= 40 && isNameLine(text) && !text.contains(where: \.isNumber)
    }

    /// Section headings recognised without the inline image that precedes each item.
    private static func isKnownHeading(_ text: String) -> Bool {
        let known: Set<String> = ["app store", "mac app store", "icloud", "icloud+", "apple tv", "apple tv+", "apple tv app",
                                  "apple music", "apple books", "apple arcade", "apple one", "apple news+", "apple fitness+",
                                  "apple podcasts", "itunes store"]
        return known.contains(MailExtraction.fold(text))
    }

    /// The first line after the items when the inline images are missing. EN and IT are observed; the others are not.
    private static func isTotalsStart(_ text: String) -> Bool {
        MailExtraction.fold(text).matchesRegex(#"^(?:subtotal|total|billing and payment|totale parziale|subtotale|totale|fatturazione e pagament[oi]|sous-total|total partiel|facturation et paiement|zwischensumme|gesamtbetrag|gesamt|summe|rechnung und zahlung|abrechnung und zahlung|facturacion y pago|subtotaal|totaal|facturering en betaling|faturacao e pagamento|faturamento e pagamento|cobranca e pagamento)$"#)
    }

    /// A title, plan or group line: letters, no amount, no e-mail address.
    private static func isNameLine(_ text: String) -> Bool {
        text.contains(where: \.isLetter) && !text.contains("@") && text.count <= 120
            && MailExtraction.moneyTokens(in: text).filter(\.hasMarker).isEmpty
    }

    /// A line that is nothing but an amount with its currency: "34,99 €", "€9.99", "USD 4.99".
    static func priceOnly(_ text: String) -> MailExtraction.Money? {
        let money = MailExtraction.moneyTokens(in: text)
        guard money.count == 1, money[0].hasMarker, let currency = money[0].currency else { return nil }
        let codePattern = "\\b" + NSRegularExpression.escapedPattern(for: currency) + "\\b"
        let rest = text
            .replacingRegex(#"US\$|CA\$|C\$|AU\$|A\$|NZ\$|HK\$|S\$|R\$|[€£$¥₹]|\b[Kk]r\.?|zł|\bFr\."#, with: "")
            .replacingRegex(codePattern, with: "")
            .replacingRegex(#"[\d.,' ]"#, with: "")
        return rest.isEmpty ? money[0] : nil
    }

    /// "Inclusive of VAT at 22%0,54 €": the line ends in its amount.
    private static func endsWithAmount(_ text: String) -> Bool {
        text.matchesRegex(#"(?:\d[\d.,']*\s?(?:[€£$¥₹]|[A-Z]{3}|[Kk]r\.?|zł|Fr\.)|(?:[€£$¥₹]|[A-Z]{3}|Fr\.)\s?\d[\d.,']*)$"#)
    }

    /// "35,00 €/month", "33,99 €/anno", "35,00 €/month, starting 24 November 2026".
    private static func pricePerPeriod(_ text: String) -> (price: MailExtraction.Money, cycle: BillingCycle)? {
        guard let match = MailRegex.firstMatch(#"^(.+?)\s*/\s*(\p{L}+\.?)\.?(?:\s*,.*)?$"#, in: text),
              let price = priceOnly(match[1]), let cycle = period(match[2]) else { return nil }
        return (price, cycle)
    }

    /// The line after a label line in a notice's letter ("App" then "Quill Bot").
    private static func field(after label: String, in lines: [String]) -> String? {
        let hits = lines.indices.filter { MailExtraction.fold(lines[$0]).matchesRegex(label) }
        guard hits.count == 1, hits[0] + 1 < lines.count else { return nil }
        return lines[hits[0] + 1]
    }

    // EN and IT labels of the confirmation letter, both observed.
    private static let appLabel = #"^app$"#
    private static let subscriptionLabel = #"^(?:subscription|abbonamento)$"#
    private static let renewalPriceLabel = #"^(?:renewal price|costo del rinnovo|costo dell['’]abbonamento)$"#

    /// Notice titles observed in EN and IT mail. Anything else is left to the general reader.
    private static let noticeKinds: [String: Kind] = [
        "subscription renewal": .renewalReminder, "rinnovo abbonamento": .renewalReminder,
        "subscription expiring": .cancelled, "abbonamento in scadenza": .cancelled,
        "subscription confirmed": .started, "subscription confirmation": .started, "conferma abbonamento": .started, "confirmation": .started,
    ]

    private static let iCloudChargeSubject = #"(?i)^(?:you will be charged for your icloud\+ plan in \d+ days?|l['’]importo per il piano icloud\+ ti sar[aà] addebitato tra \d+ giorni?)\.?$"#

    private static let increaseWord = #"(?i)\b(?:increas\w*|aument\w*|price change|cambio di prezzo|hausse|erh[oö]h\w*|subida|verhoging)\b"#

    /// Renewal wording in an item, in the seven languages (only EN and IT observed).
    private static let renewalWord = #"(?i)\b(?:renews?|renewal|rinnova|rinnovo|renouvel\w*|verl[aä]ngert|verl[aä]ngerung|renueva|renovaci[oó]n|renova\w*|verlengd|verlenging)\b"#

    // MARK: - Names

    private static func isICloud(_ title: String) -> Bool {
        MailExtraction.fold(title).hasPrefix("icloud")
    }

    /// "50 GB" from "iCloud+ with 50 GB of storage"; nil unless exactly one size is named.
    private static func storageSize(in texts: [String]) -> String? {
        var sizes = Set<String>()
        for text in texts {
            for match in MailRegex.rangedMatches(#"(?<![\d.,])(\d+(?:[.,]\d+)?)\s?(GB|TB|Go|To)\b"#, in: text) {
                let unit = ["Go": "GB", "To": "TB"][match.groups[2]] ?? match.groups[2]
                sizes.insert("\(match.groups[1]) \(unit)")
            }
        }
        return sizes.count == 1 ? sizes.first : nil
    }

    /// The app's name without its App Store tagline: "Lumen Coach: Live Helper" → "Lumen Coach".
    static func merchantName(_ title: String) -> String {
        for separator in [": ", " - ", " – ", " — "] {
            if let range = title.range(of: separator) {
                let head = title[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                if head.count >= 2, head.contains(where: \.isLetter) { return head }
            }
        }
        return title
    }

    /// A plan line without its trailing period bracket(s), and the periods they state.
    /// "Ironlog PRO (1 Year) (Annuale)" → ("Ironlog PRO", [yearly, yearly]); "Monthly" → ("", [monthly]).
    private static func plan(_ line: String) -> (name: String, cycles: [BillingCycle], bracketed: Bool) {
        var name = line
        var cycles = [BillingCycle]()
        var bracketed = false
        while let match = MailRegex.firstMatch(#"^(.*?)\s*\(([^()]*)\)$"#, in: name), let cycle = period(match[2]) {
            cycles.append(cycle)
            name = match[1]
            bracketed = true
        }
        if let cycle = period(name) {
            cycles.append(cycle)
            name = ""
        }
        return (name.trimmingCharacters(in: .whitespaces), cycles, bracketed)
    }

    // MARK: - Periods

    /// (unit words, months per unit or 0 for days and 1 for weeks, counted in weeks)
    private static let periodUnits: [(String, Int, Bool)] = [
        (#"days?|giorn[oi]|jours?|tage?|dias?|dagen|dag"#, 0, true),
        (#"weeks?|wks?|settiman[ae]|sett|semaines?|wochen?|semanas?|weken"#, 1, true),
        (#"months?|mos?|mths?|mese|mesi|mois|monate?|meses|mes|maanden|maand"#, 1, false),
        (#"years?|yrs?|anno|anni|ans?|annees?|jahre?|anos?|jaren|jaar"#, 12, false),
    ]

    /// A period as Apple prints it: "7 Day", "1 month", "1 anno", "Monthly", "Annuale".
    static func period(_ raw: String) -> BillingCycle? {
        // "sett.", "mo.": a trailing full stop is an abbreviation's.
        let text = MailExtraction.fold(raw).trimmingCharacters(in: .whitespaces)
            .replacingRegex(#"\.+$"#, with: "").trimmingCharacters(in: .whitespaces)
        let words: [(String, BillingCycle)] = [
            (#"weekly|settimanale|hebdomadaire|wochentlich|semanal|wekelijks"#, .weekly),
            (#"monthly|mensile|mensuel(?:le)?|monatlich|mensual|maandelijks|mensal"#, .monthly),
            (#"quarterly|trimestrale|trimestriel(?:le)?|vierteljahrlich|trimestral|driemaandelijks"#, .quarterly),
            (#"semi-?annual|semestrale|semestriel(?:le)?|halbjahrlich|semestral|halfjaarlijks"#, .custom(months: 6)),
            (#"yearly|annual|annually|annuale|annuel(?:le)?|jahrlich|anual|jaarlijks"#, .yearly),
        ]
        for (pattern, cycle) in words where text.matchesRegex("^(?:\(pattern))$") { return cycle }
        for (pattern, size, weekBased) in periodUnits {
            guard let match = MailRegex.firstMatch("^(\\d{1,3})?\\s*(?:\(pattern))$", in: text) else { continue }
            let count = match[1].isEmpty ? 1 : Int(match[1]) ?? 0
            if weekBased {
                switch size == 0 ? count : count * 7 {
                case 7: return .weekly
                case 28: return .everyFourWeeks
                default: return nil
                }
            }
            switch count * size {
            case 1: return .monthly
            case 3: return .quarterly
            case 12: return .yearly
            case 24: return .everyTwoYears
            case 2...36: return .custom(months: count * size)
            default: return nil
            }
        }
        return nil
    }

    private static func cycle(from day: Date, to renewal: Date) -> BillingCycle? {
        let days = Int((renewal.timeIntervalSince(day) / 86_400).rounded())
        switch days {
        case 6...8: return .weekly
        case 27...32: return .monthly
        case 88...93: return .quarterly
        case 362...368: return .yearly
        default: return nil
        }
    }

    // MARK: - Dates

    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    struct DateExpression: Equatable {
        /// Every calendar date the text can mean: two for "03/01/2027", one otherwise.
        let readings: [Date]
        let hasYear: Bool
    }

    private static let monthNumbers: [String: Int] = {
        let names: [[String]] = [
            ["january", "gennaio", "janvier", "januar", "enero", "januari", "janeiro", "jan", "gen", "janv", "ene"],
            ["february", "febbraio", "fevrier", "februar", "febrero", "februari", "fevereiro", "feb", "fevr", "fev"],
            ["march", "marzo", "mars", "marz", "maart", "marco", "mar", "mrt"],
            ["april", "aprile", "avril", "abril", "apr", "avr", "abr"],
            ["may", "maggio", "mai", "mayo", "mei", "maio", "mag"],
            ["june", "giugno", "juin", "juni", "junio", "junho", "jun", "giu"],
            ["july", "luglio", "juillet", "juli", "julio", "julho", "jul", "lug", "juil"],
            ["august", "agosto", "aout", "augustus", "aug", "ago"],
            ["september", "settembre", "septembre", "septiembre", "setiembre", "setembro", "sep", "sept", "set"],
            ["october", "ottobre", "octobre", "oktober", "octubre", "outubro", "oct", "ott", "okt"],
            ["november", "novembre", "noviembre", "novembro", "nov"],
            ["december", "dicembre", "decembre", "dezember", "diciembre", "dezembro", "dec", "dic", "dez"],
        ]
        var table = [String: Int]()
        for (index, list) in names.enumerated() { for name in list { table[name] = index + 1 } }
        return table
    }()

    private static let monthAlternation = monthNumbers.keys.sorted { $0.count > $1.count || ($0.count == $1.count && $0 < $1) }
        .joined(separator: "|")

    /// The dates written in one line. A date without a year is the first such day on or after the mail's day.
    static func dates(in raw: String, day: Date) -> [DateExpression] {
        let text = MailExtraction.fold(raw)
        var found = [(range: Range<String.Index>, expression: DateExpression)]()
        func add(_ range: Range<String.Index>, _ year: Int?, _ pairs: [(month: Int, day: Int)]) {
            guard !found.contains(where: { $0.range.overlaps(range) }) else { return }
            var readings = [Date]()
            for pair in pairs {
                if let year {
                    if let date = make(year < 100 ? 2000 + year : year, pair.month, pair.day) { readings.append(date) }
                } else {
                    let base = utc.component(.year, from: day)
                    if let date = [base, base + 1].lazy.compactMap({ make($0, pair.month, pair.day) }).first(where: { $0 >= day }) {
                        readings.append(date)
                    }
                }
            }
            let unique = Array(Set(readings)).sorted()
            guard !unique.isEmpty else { return }
            found.append((range, DateExpression(readings: unique, hasYear: year != nil)))
        }
        // 2026-12-17
        for match in MailRegex.rangedMatches(#"(?<![\d.,/-])(\d{4})-(\d{1,2})-(\d{1,2})(?!\d)"#, in: text) {
            add(match.range, Int(match.groups[1]), [(Int(match.groups[2]) ?? 0, Int(match.groups[3]) ?? 0)])
        }
        // 26/03/2024, 27/06, 24.11.2026, 24-11-2026
        let numeric = #"(?<![\d.,/-])(\d{1,2})(?:/(\d{1,2})(?:/(\d{4}|\d{2}))?|\.(\d{1,2})\.(\d{4})|-(\d{1,2})-(\d{4}))(?![\d/]|[.,]\d)"#
        for match in MailRegex.rangedMatches(numeric, in: text) {
            let groups = match.groups
            let first = Int(groups[1]) ?? 0
            let second = Int([groups[2], groups[4], groups[6]].first { !$0.isEmpty } ?? "") ?? 0
            let yearText = [groups[3], groups[5], groups[7]].first { !$0.isEmpty } ?? ""
            // Ignore the "24/7" idiom (e.g. "24/7 Fitness", "24/7 support") when no year is present.
            if yearText.isEmpty, first == 24, second == 7 { continue }
            var pairs = [(month: Int, day: Int)]()
            if (1...12).contains(second) { pairs.append((second, first)) }
            if (1...12).contains(first), first != second { pairs.append((first, second)) }
            add(match.range, yearText.isEmpty ? nil : Int(yearText), pairs)
        }
        // 24 November 2026, 8 aprile, 24 de noviembre de 2026, 24. November 2026
        let dayFirst = "(?<![\\p{L}\\d])(\\d{1,2})\\.?\\s+(?:de\\s+)?(\(monthAlternation))\\.?(?!\\p{L})(?:,?\\s+(?:de\\s+)?(\\d{4})(?!\\d))?"
        for match in MailRegex.rangedMatches(dayFirst, in: text) {
            let month = monthNumbers[match.groups[2]] ?? 0
            add(match.range, match.groups[3].isEmpty ? nil : Int(match.groups[3]), [(month, Int(match.groups[1]) ?? 0)])
        }
        // November 24, 2026
        let monthFirst = "(?<!\\p{L})(\(monthAlternation))\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?(?![\\d\\p{L}])(?:,?\\s+(\\d{4})(?!\\d))?"
        for match in MailRegex.rangedMatches(monthFirst, in: text) {
            let month = monthNumbers[match.groups[1]] ?? 0
            add(match.range, match.groups[3].isEmpty ? nil : Int(match.groups[3]), [(month, Int(match.groups[2]) ?? 0)])
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }.map(\.expression)
    }

    private static func make(_ year: Int, _ month: Int, _ day: Int) -> Date? {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        let components = DateComponents(calendar: utc, timeZone: utc.timeZone, year: year, month: month, day: day)
        return components.isValidDate ? components.date : nil
    }

    /// The reading after the mail's day (on or after it when not `strictly`), within 800 days. Of two
    /// such readings the one closest to one stated cycle after the mail's day; nil when that cannot decide.
    static func pick(_ readings: [Date], after day: Date, strictly: Bool, cycle: BillingCycle?) -> Date? {
        let limit = day.addingTimeInterval(800 * 86_400)
        let ahead = Set(readings).filter { (strictly ? $0 > day : $0 >= day) && $0 <= limit }.sorted()
        if ahead.count <= 1 { return ahead.first }
        let expected: Date? = switch cycle {
        case .weekly: utc.date(byAdding: .day, value: 7, to: day)
        case .everyFourWeeks: utc.date(byAdding: .day, value: 28, to: day)
        case .some(let cycle): cycle.months.flatMap { utc.date(byAdding: .month, value: $0, to: day) }
        case nil: nil
        }
        guard let expected else { return nil }
        let ranked = ahead.map { (date: $0, distance: abs($0.timeIntervalSince(expected))) }.sorted { $0.distance < $1.distance }
        guard ranked[0].distance < ranked[1].distance else { return nil }
        return ranked[0].date
    }
}

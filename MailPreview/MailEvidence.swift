import Foundation
import OboloCore

/// Who is charging. `key` is the comparison identity. `name` is what the user reads.
struct MerchantIdentity: Hashable, Sendable, Codable {
    let name: String
    let key: String
    /// Registrable sender domain when the merchant wrote directly.
    let domain: String?
}

/// One message reduced to what it says about one merchant. Every source (the on-device
/// model, the PayPal and Google Play parsers, a header-only inference) produces this,
/// and every decision about subscriptions is made over a merchant's series of evidence.
struct MailEvidence: Identifiable, Sendable {
    /// How the message reached the user. A payment intermediary is a channel, never the merchant.
    enum Channel: String, Sendable, Codable { case direct, payPal, googlePlay, appStore, processor }

    enum Kind: String, Sendable, CaseIterable, Codable {
        /// Money was taken: a receipt, a paid invoice, a payment confirmation.
        case charge
        /// A dated or priced charge that has not happened yet: renewal reminder, issued invoice.
        case upcomingCharge
        /// Sign-up, welcome, contract or trial start.
        case started
        /// The user or merchant cancelled. `accessEnds` may follow.
        case cancelled
        /// Access has already ended or the plan expired.
        case ended
        case paymentFailed
        case refund
        case priceChange
        /// A payment mandate or billing agreement was set up. No money moved.
        case authorization
        /// Contact from the merchant with no billing meaning: terms, marketing, usage notes.
        case other
    }

    /// `stated` was read from the message. `inferred` was propagated from sibling
    /// messages with the same sender and subject pattern without reading the body.
    enum Certainty: String, Sendable, Codable { case stated, inferred }

    let messageID: String
    /// When the event happened: the transaction date when the message states one, else the message date.
    let date: Date
    let channel: Channel
    let merchant: MerchantIdentity
    /// Plan or product as printed. Nil when the message names none.
    var product: String? = nil
    let kind: Kind
    var certainty: Certainty = .stated
    var amount: Decimal? = nil
    /// The amount is a first-period or promotional price, not the recurring rate.
    var isIntroductoryAmount = false
    /// ISO 4217, uppercase.
    var currency: String? = nil
    /// A billing period the message states. Never derived from dates between messages.
    var statedCycle: BillingCycle? = nil
    var nextChargeDate: Date? = nil
    var accessEnds: Date? = nil
    /// Transaction, invoice or order number. Two messages with the same reference are one event.
    var reference: String? = nil
    /// Agreement, order base or subscription number. Ties events to one contract.
    var subscriptionReference: String? = nil
    var paymentMethod: String? = nil
    var excerpt = ""
    var subject = ""
    var sender = ""
    /// The message link, or for a file chosen this session the file itself (Open). Never
    /// kept on disk: after a relaunch a file has no link.
    var sourceURL: URL? = nil
    /// Set when the evidence came from a file the user chose, not from Mail.
    var file: FileSource? = nil

    var id: String { [messageID, merchant.key, kind.rawValue, product ?? ""].joined(separator: "\u{1F}") }
}

/// What Import keeps on disk of a message (`ImportResultsStore`): what the results screen
/// and its Add read, plus what the ledger needs to rebuild kept results unchanged when files
/// join them: the two references that count a payment once, the sender that names the
/// merchant, and the payment method. The source link stays in memory; a mail link is rebuilt
/// from `messageID`. For a file, its name, page and whether its date is a guess: never its
/// path, bytes or text.
extension MailEvidence: Codable {
    private enum CodingKeys: String, CodingKey {
        case messageID, date, channel, merchant, product, kind, certainty, amount, isIntroductoryAmount, currency,
             statedCycle, nextChargeDate, accessEnds, excerpt, subject, sender, reference, subscriptionReference,
             paymentMethod, file
    }

    /// The sender and the payment method are absent from results kept before they were stored.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        messageID = try c.decode(String.self, forKey: .messageID)
        date = try c.decode(Date.self, forKey: .date)
        channel = try c.decode(Channel.self, forKey: .channel)
        merchant = try c.decode(MerchantIdentity.self, forKey: .merchant)
        product = try c.decodeIfPresent(String.self, forKey: .product)
        kind = try c.decode(Kind.self, forKey: .kind)
        certainty = try c.decode(Certainty.self, forKey: .certainty)
        amount = try c.decodeIfPresent(Decimal.self, forKey: .amount)
        isIntroductoryAmount = try c.decode(Bool.self, forKey: .isIntroductoryAmount)
        currency = try c.decodeIfPresent(String.self, forKey: .currency)
        statedCycle = try c.decodeIfPresent(BillingCycle.self, forKey: .statedCycle)
        nextChargeDate = try c.decodeIfPresent(Date.self, forKey: .nextChargeDate)
        accessEnds = try c.decodeIfPresent(Date.self, forKey: .accessEnds)
        excerpt = try c.decode(String.self, forKey: .excerpt)
        subject = try c.decode(String.self, forKey: .subject)
        sender = try c.decodeIfPresent(String.self, forKey: .sender) ?? ""
        reference = try c.decodeIfPresent(String.self, forKey: .reference)
        subscriptionReference = try c.decodeIfPresent(String.self, forKey: .subscriptionReference)
        paymentMethod = try c.decodeIfPresent(String.self, forKey: .paymentMethod)
        file = try c.decodeIfPresent(FileSource.self, forKey: .file)
    }
}

/// A subscription the scan proposes, backed by one merchant's evidence.
struct SubscriptionCandidate: Identifiable, Sendable, Codable {
    enum Status: String, Sendable, Codable { case active, trial, cancelledWithAccess, paymentProblem }

    /// `confirmed`: repeated charges at a regular interval, recent enough to be current.
    /// `likely`: one charge plus stated recurring terms, or a short regular series.
    /// `review`: recurrence is plausible but the price, interval or currency of the evidence is open.
    enum Confidence: Int, Sendable, Comparable, Codable {
        case review, likely, confirmed
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    let id: String
    let merchant: MerchantIdentity
    var product: String? = nil
    let status: Status
    let confidence: Confidence
    var price: Decimal? = nil
    var currency: String? = nil
    var cycle: BillingCycle? = nil
    /// Regular interval, amounts differ between periods: a metered bill.
    var priceVaries = false
    var lastCharge: Date? = nil
    var nextCharge: Date? = nil
    var accessEnds: Date? = nil
    var paymentMethod: String? = nil
    /// Dated rates, oldest first, ending in the current one. Empty when no price is known.
    var priceTimeline: [PriceChange] = []
    /// One sentence for the user: what the evidence is and what remains to check.
    let basis: String
    /// Newest first.
    let evidence: [MailEvidence]
    /// The earliest payment of this customer relationship, for display ("paying since").
    var firstCharge: Date? = nil
    /// The first payment the editor may track from: the start of the unbroken run of payments
    /// whose schedule leads to `nextCharge`. Unset when tracking from it would misstate the form.
    var trackingAnchor: Date? = nil
    /// `trackingAnchor`'s payment has an opened purchase confirmation.
    var anchorFromPurchaseMail = false
}

/// A merchant the scan looked at and left out, with the reason. Shown collapsed so
/// a wrong exclusion can be seen and recovered.
struct DismissedMerchant: Identifiable, Sendable, Codable {
    enum Reason: String, Sendable, Codable {
        /// Irregular or usage-priced payments.
        case usage
        /// A single purchase with no recurring terms.
        case oneOff
        /// Payments stopped, access ended or the plan expired.
        case ended
        case refunded
        /// Mandates, notices or marketing without a charge or stated recurring terms.
        case noBillingEvidence
    }

    let merchant: MerchantIdentity
    let reason: Reason
    let basis: String
    let evidence: [MailEvidence]
    var id: String { merchant.key + "\u{1F}" + reason.rawValue }
}

struct LedgerResult: Sendable {
    /// Highest confidence first, then newest evidence first.
    let candidates: [SubscriptionCandidate]
    let dismissed: [DismissedMerchant]
}

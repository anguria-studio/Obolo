import Foundation
import OboloCore

/// Who is charging. `key` is the comparison identity. `name` is what the user reads.
public struct MerchantIdentity: Hashable, Sendable, Codable {
    public let name: String
    public let key: String
    /// Registrable sender domain when the merchant wrote directly.
    public let domain: String?

    public init(name: String, key: String, domain: String?) {
        self.name = name
        self.key = key
        self.domain = domain
    }
}

/// One message reduced to what it says about one merchant. Every source (the on-device
/// model, the PayPal and Google Play parsers, a header-only inference) produces this,
/// and every decision about subscriptions is made over a merchant's series of evidence.
public struct MailEvidence: Identifiable, Sendable {
    /// How the message reached the user. A payment intermediary is a channel, never the merchant.
    public enum Channel: String, Sendable, Codable { case direct, payPal, googlePlay, appStore, processor }

    public enum Kind: String, Sendable, CaseIterable, Codable {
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
    public enum Certainty: String, Sendable, Codable { case stated, inferred }

    public let messageID: String
    /// When the event happened: the transaction date when the message states one, else the message date.
    public let date: Date
    public let channel: Channel
    public let merchant: MerchantIdentity
    /// Plan or product as printed. Nil when the message names none.
    public var product: String? = nil
    public let kind: Kind
    public var certainty: Certainty = .stated
    public var amount: Decimal? = nil
    /// The amount is a first-period or promotional price, not the recurring rate.
    public var isIntroductoryAmount = false
    /// ISO 4217, uppercase.
    public var currency: String? = nil
    /// A billing period the message states. Never derived from dates between messages.
    public var statedCycle: BillingCycle? = nil
    public var nextChargeDate: Date? = nil
    public var accessEnds: Date? = nil
    /// Transaction, invoice or order number. Two messages with the same reference are one event.
    public var reference: String? = nil
    /// Agreement, order base or subscription number. Ties events to one contract.
    public var subscriptionReference: String? = nil
    public var paymentMethod: String? = nil
    public var excerpt = ""
    public var subject = ""
    public var sender = ""
    /// The message link, or for a file chosen this session the file itself (Open). Never
    /// kept on disk: after a relaunch a file has no link.
    public var sourceURL: URL? = nil
    /// Set when the evidence came from a file the user chose, not from Mail.
    public var file: FileSource? = nil

    public var id: String { [messageID, merchant.key, kind.rawValue, product ?? ""].joined(separator: "\u{1F}") }

    public init(
        messageID: String,
        date: Date,
        channel: Channel,
        merchant: MerchantIdentity,
        product: String? = nil,
        kind: Kind,
        certainty: Certainty = .stated,
        amount: Decimal? = nil,
        isIntroductoryAmount: Bool = false,
        currency: String? = nil,
        statedCycle: BillingCycle? = nil,
        nextChargeDate: Date? = nil,
        accessEnds: Date? = nil,
        reference: String? = nil,
        subscriptionReference: String? = nil,
        paymentMethod: String? = nil,
        excerpt: String = "",
        subject: String = "",
        sender: String = "",
        sourceURL: URL? = nil,
        file: FileSource? = nil
    ) {
        self.messageID = messageID
        self.date = date
        self.channel = channel
        self.merchant = merchant
        self.product = product
        self.kind = kind
        self.certainty = certainty
        self.amount = amount
        self.isIntroductoryAmount = isIntroductoryAmount
        self.currency = currency
        self.statedCycle = statedCycle
        self.nextChargeDate = nextChargeDate
        self.accessEnds = accessEnds
        self.reference = reference
        self.subscriptionReference = subscriptionReference
        self.paymentMethod = paymentMethod
        self.excerpt = excerpt
        self.subject = subject
        self.sender = sender
        self.sourceURL = sourceURL
        self.file = file
    }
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
    public init(from decoder: any Decoder) throws {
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
public struct SubscriptionCandidate: Identifiable, Sendable, Codable {
    public enum Status: String, Sendable, Codable { case active, trial, cancelledWithAccess, paymentProblem }

    /// `confirmed`: repeated charges at a regular interval, recent enough to be current.
    /// `likely`: one charge plus stated recurring terms, or a short regular series.
    /// `review`: recurrence is plausible but the price, interval or currency of the evidence is open.
    public enum Confidence: Int, Sendable, Comparable, Codable {
        case review, likely, confirmed
        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public let id: String
    public let merchant: MerchantIdentity
    public var product: String? = nil
    public let status: Status
    public let confidence: Confidence
    public var price: Decimal? = nil
    public var currency: String? = nil
    public var cycle: BillingCycle? = nil
    /// Regular interval, amounts differ between periods: a metered bill.
    public var priceVaries = false
    public var lastCharge: Date? = nil
    public var nextCharge: Date? = nil
    public var accessEnds: Date? = nil
    public var paymentMethod: String? = nil
    /// Dated rates, oldest first, ending in the current one. Empty when no price is known.
    public var priceTimeline: [PriceChange] = []
    /// One sentence for the user: what the evidence is and what remains to check.
    public let basis: String
    /// Newest first.
    public let evidence: [MailEvidence]
    /// The earliest payment of this customer relationship, for display ("paying since").
    public var firstCharge: Date? = nil
    /// The first payment the editor may track from: the start of the unbroken run of payments
    /// whose schedule leads to `nextCharge`. Unset when tracking from it would misstate the form.
    public var trackingAnchor: Date? = nil
    /// `trackingAnchor`'s payment has an opened purchase confirmation.
    public var anchorFromPurchaseMail = false

    public init(
        id: String,
        merchant: MerchantIdentity,
        product: String? = nil,
        status: Status,
        confidence: Confidence,
        price: Decimal? = nil,
        currency: String? = nil,
        cycle: BillingCycle? = nil,
        priceVaries: Bool = false,
        lastCharge: Date? = nil,
        nextCharge: Date? = nil,
        accessEnds: Date? = nil,
        paymentMethod: String? = nil,
        priceTimeline: [PriceChange] = [],
        basis: String,
        evidence: [MailEvidence],
        firstCharge: Date? = nil,
        trackingAnchor: Date? = nil,
        anchorFromPurchaseMail: Bool = false
    ) {
        self.id = id
        self.merchant = merchant
        self.product = product
        self.status = status
        self.confidence = confidence
        self.price = price
        self.currency = currency
        self.cycle = cycle
        self.priceVaries = priceVaries
        self.lastCharge = lastCharge
        self.nextCharge = nextCharge
        self.accessEnds = accessEnds
        self.paymentMethod = paymentMethod
        self.priceTimeline = priceTimeline
        self.basis = basis
        self.evidence = evidence
        self.firstCharge = firstCharge
        self.trackingAnchor = trackingAnchor
        self.anchorFromPurchaseMail = anchorFromPurchaseMail
    }
}

/// A merchant the scan looked at and left out, with the reason. Shown collapsed so
/// a wrong exclusion can be seen and recovered.
public struct DismissedMerchant: Identifiable, Sendable, Codable {
    public enum Reason: String, Sendable, Codable {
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

    public let merchant: MerchantIdentity
    public let reason: Reason
    public let basis: String
    public let evidence: [MailEvidence]
    public var id: String { merchant.key + "\u{1F}" + reason.rawValue }

    public init(merchant: MerchantIdentity, reason: Reason, basis: String, evidence: [MailEvidence]) {
        self.merchant = merchant
        self.reason = reason
        self.basis = basis
        self.evidence = evidence
    }
}

public struct LedgerResult: Sendable {
    /// Highest confidence first, then newest evidence first.
    public let candidates: [SubscriptionCandidate]
    public let dismissed: [DismissedMerchant]

    public init(candidates: [SubscriptionCandidate], dismissed: [DismissedMerchant]) {
        self.candidates = candidates
        self.dismissed = dismissed
    }
}

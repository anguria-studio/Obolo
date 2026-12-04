import Foundation

/// Optional values to seed a new subscription draft.
public struct SubscriptionFormPrefill: Equatable, Sendable {
    public var name: String?
    public var price: Decimal?
    public var currency: String?
    public var cycle: BillingCycle?
    public var anchorDate: BillingDay?
    /// The proposed first payment is the local day of a purchase confirmation email.
    public var usesPurchaseEmailDate = false
    public var requiresCycleSelection = false
    public var website: String?
    /// Dated rates from the earliest observed rate through the current one.
    public var priceTimeline: [PriceChange]
    /// The last payment seeded the price and needs review before future renewals.
    public var reviewLastPayment: Bool
    public var status: Status?
    public var endsOn: BillingDay?
    public var billingStoppedOn: BillingDay?
    public var paymentMethod: String?
    /// A reported renewal date for review. It does not set the first payment.
    public var nextRenewalDate: BillingDay?
    /// Logo bytes already fetched (for example on the Import screen) so the Add dialog shows
    /// the logo immediately before Save instead of waiting until after Save.
    public var logoData: Data?
    public var darkLogoData: Data?
    /// The category a known service belongs in. Nil leaves the template's.
    public var categoryID: Category.ID?
    /// The service's account page, as text for the More options field. Nil leaves it empty.
    public var manageURLText: String?

    public init(
        name: String? = nil,
        price: Decimal? = nil,
        currency: String? = nil,
        cycle: BillingCycle? = nil,
        anchorDate: BillingDay? = nil,
        website: String? = nil,
        priceTimeline: [PriceChange] = [],
        reviewLastPayment: Bool = false,
        status: Status? = nil,
        endsOn: BillingDay? = nil,
        billingStoppedOn: BillingDay? = nil,
        paymentMethod: String? = nil,
        nextRenewalDate: BillingDay? = nil,
        logoData: Data? = nil,
        darkLogoData: Data? = nil,
        categoryID: Category.ID? = nil,
        manageURLText: String? = nil
    ) {
        self.name = name
        self.price = price
        self.currency = currency
        self.cycle = cycle
        self.anchorDate = anchorDate
        self.website = website
        self.priceTimeline = priceTimeline
        self.reviewLastPayment = reviewLastPayment
        self.status = status
        self.endsOn = endsOn
        self.billingStoppedOn = billingStoppedOn
        self.paymentMethod = paymentMethod
        self.nextRenewalDate = nextRenewalDate
        self.logoData = logoData
        self.darkLogoData = darkLogoData
        self.categoryID = categoryID
        self.manageURLText = manageURLText
    }
}

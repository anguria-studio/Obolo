import Foundation
import Testing
import OboloCore

/// The prefill's category and account page: a known service fills them in a new draft, and
/// a prefill without them leaves the template's values alone.
@Suite("Subscription form prefill")
struct SubscriptionFormPrefillTests {

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome")!
        return calendar
    }

    private let streaming = Category.seeded[0].id

    @Test("A prefilled category and account page land in the draft and are saved")
    func categoryAndManageURLApply() throws {
        let template = Fixed.subscription("Placeholder")
        let prefill = SubscriptionFormPrefill(
            name: "Netflix", price: 13, currency: "EUR", cycle: .monthly, website: "netflix.com",
            categoryID: streaming, manageURLText: "https://www.netflix.com/account"
        )
        let draft = SubscriptionDraft(template, isNew: true, prefill: prefill, calendar: calendar)
        #expect(draft.categoryID == streaming)
        #expect(draft.manageURLText == "https://www.netflix.com/account")
        let saved = try #require(draft.subscription())
        #expect(saved.categoryID == streaming)
        #expect(saved.manageURL == URL(string: "https://www.netflix.com/account"))
    }

    @Test("Without them the template's category and an empty account page stay")
    func nilLeavesTemplate() {
        var template = Fixed.subscription("Placeholder")
        template.categoryID = Category.fallbackID
        let draft = SubscriptionDraft(template, isNew: true, prefill: SubscriptionFormPrefill(name: "Spotify"),
                                      calendar: calendar)
        #expect(draft.categoryID == Category.fallbackID)
        #expect(draft.manageURLText == "")
        #expect(SubscriptionFormPrefill().categoryID == nil)
        #expect(SubscriptionFormPrefill().manageURLText == nil)
    }
}

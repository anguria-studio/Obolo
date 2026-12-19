import OboloCore
import Testing

@Suite("Subscription reminder switch")
struct SubscriptionReminderSwitchTests {
    private static let standard = ["Off", "On the day", "1 day", "2 days", "1 week"]

    @Test(
        "The reminder switch always lights the lead that applies",
        arguments: [
            // nil: the default from Settings applies.
            (nil, 0, Self.standard, 0),
            (nil, 1, Self.standard, 1),
            (nil, 2, Self.standard, 2),
            (nil, 3, ["Off", "On the day", "1 day", "2 days", "3 days", "1 week"], 3),
            (nil, 7, Self.standard, 7),
            (nil, 14, ["Off", "On the day", "1 day", "2 days", "1 week", "14 days"], 14),
            // Stored on the subscription: the default (2) does not count.
            (Subscription.noReminder, 2, Self.standard, Subscription.noReminder),
            (0, 2, Self.standard, 0),
            (1, 2, Self.standard, 1),
            (2, 0, Self.standard, 2),
            (3, 2, ["Off", "On the day", "1 day", "2 days", "3 days", "1 week"], 3),
            (5, 2, ["Off", "On the day", "1 day", "2 days", "5 days", "1 week"], 5),
            (7, 2, Self.standard, 7),
            (14, 2, ["Off", "On the day", "1 day", "2 days", "1 week", "14 days"], 14)
        ] as [(Int?, Int, [String], Int)]
    )
    func reminderSwitch(stored: Int?, defaultLead: Int, titles: [String], selected: Int) {
        let shown = SubscriptionReminderSwitch(stored: stored, defaultLead: defaultLead)
        #expect(shown.segments.map(\.title) == titles)
        #expect(shown.selected == selected)
        #expect(shown.segments.map(\.days) == Set([Subscription.noReminder, 0, 1, 2, 7, selected]).sorted())
        #expect(shown.segments.first { $0.days == selected }?.title == shown.selectedTitle)
    }

    @Test("A default stays inherited until the user picks On the day")
    func sameDayOverride() throws {
        let subscription = Subscription(
            name: "ChatGPT",
            categoryID: OboloCore.Category.unknown.id,
            price: 10,
            currency: "USD",
            cycle: .monthly
        )
        var draft = SubscriptionDraft(subscription, isNew: false)
        let shown = SubscriptionReminderSwitch(stored: draft.reminderLeadDays, defaultLead: 3)
        #expect(shown.selected == 3)
        #expect(try #require(draft.subscription()).reminderLeadDays == nil)

        draft.reminderLeadDays = try #require(shown.segments.first { $0.title == "On the day" }).days
        let saved = try #require(draft.subscription())
        #expect(saved.reminderLeadDays == 0)
        let reopened = SubscriptionReminderSwitch(stored: saved.reminderLeadDays, defaultLead: 2)
        #expect(reopened.segments.map(\.title) == Self.standard)
        #expect(reopened.selectedTitle == "On the day")
    }
}

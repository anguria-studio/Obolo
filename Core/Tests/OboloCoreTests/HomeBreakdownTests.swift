import Foundation
import Testing
@testable import OboloCore

@Suite("Home breakdown")
struct HomeBreakdownTests {

    private static let library: Ledger = Fixed.ledger([
        Fixed.subscription("ChatGPT Plus", price: "104.80", anchor: Fixed.day(2026, 1, 3), category: "AI tools"),
        Fixed.subscription("Claude Max", price: "21.96", anchor: Fixed.day(2026, 1, 9), category: "AI tools"),
        Fixed.subscription("Basic-Fit", price: "14.99", anchor: Fixed.day(2026, 1, 12), category: "Fitness & health"),
        Fixed.subscription("Strong PRO", price: "33.96", cycle: .yearly, anchor: Fixed.day(2025, 8, 30), category: "Fitness & health"),
        Fixed.subscription("Apple Developer", price: "99.00", cycle: .yearly, anchor: Fixed.day(2025, 8, 14), category: "Software"),
        Fixed.subscription("Paused", price: "50.00", anchor: Fixed.day(2026, 1, 1), status: .paused, category: "Software"),
    ])

    @Test("Slices run biggest first and add up to the monthly total")
    func slices() {
        let breakdown = Self.library.homeBreakdown
        #expect(breakdown.slices.map(\.category.name) == ["AI tools", "Fitness & health", "Software"])
        #expect(breakdown.slices[0].monthly == Fixed.money("126.76"))
        #expect(breakdown.slices.reduce(Decimal.zero) { $0 + $1.monthly } == Self.library.monthlyTotal)
        #expect(breakdown.total == Self.library.monthlyTotal)
        let shares = breakdown.slices.map(\.share).reduce(0, +)
        #expect(abs(shares - 1) < 0.000_1)
    }

    @Test("Each category's subscriptions run biggest first, paused ones left out")
    func items() {
        let breakdown = Self.library.homeBreakdown
        #expect(breakdown.slices[1].items.map(\.name) == ["Basic-Fit", "Strong PRO"])
        // A yearly plan is spread over twelve months.
        #expect(breakdown.slices[1].items[1].monthly == Fixed.money("2.83"))
        #expect(!breakdown.items.contains { $0.name == "Paused" })
        #expect(breakdown.items.count == 5)
    }

    @Test("The rail starts with the smallest category, at the top of the stack")
    func railOrder() {
        let names = Self.library.homeBreakdown.railItems.map(\.name)
        #expect(names == ["Apple Developer", "Basic-Fit", "Strong PRO", "ChatGPT Plus", "Claude Max"])
    }

    @Test("An empty library has nothing to draw")
    func empty() {
        let breakdown = Fixed.ledger([]).homeBreakdown
        #expect(breakdown.slices.isEmpty)
        #expect(breakdown.railItems.isEmpty)
    }

    @Test("A month's largest charge names its subscription")
    func largestCharge() throws {
        let august = MonthRange.bounds(of: Fixed.day(2026, 8, 1), calendar: Fixed.calendar)
        let largest = try #require(Self.library.largestCharge(from: august.start, to: august.end))
        #expect(largest.name == "ChatGPT Plus")
        #expect(largest.amount == Fixed.money("104.80"))
        #expect(Fixed.ledger([]).largestCharge(from: august.start, to: august.end) == nil)
    }

    @Test("Only a yearly charge above the threshold marks the month")
    func largeRenewal() {
        let calendar = Fixed.calendar
        let august = MonthRange.bounds(of: Fixed.day(2026, 8, 1), calendar: calendar)
        let july = MonthRange.bounds(of: Fixed.day(2026, 7, 1), calendar: calendar)
        // Apple Developer renews on 14 August for 99 €.
        #expect(Self.library.hasLargeRenewal(from: august.start, to: august.end, over: 90))
        #expect(!Self.library.hasLargeRenewal(from: august.start, to: august.end, over: 100))
        // ChatGPT Plus charges 104,80 € in July, but monthly plans never mark a month.
        #expect(!Self.library.hasLargeRenewal(from: july.start, to: july.end, over: 100))
    }

    @Test("Every category hue has its palette value")
    func hueHex() {
        #expect(CategoryHue.blue.hex == 0x5C8AE1)
        #expect(Set(CategoryHue.allCases.map(\.hex)).count == CategoryHue.allCases.count)
    }
}

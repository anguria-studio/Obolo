import Foundation
import Testing
@testable import OboloCore

@Suite("The months the Mac's chart plots")
struct PlottedMonthsTests {

    @Test("A month is marked over 1.5 times the average, and not at it")
    func threshold() {
        let average = Fixed.money("100.00")
        #expect(!PlottedMonths.isPeak(Fixed.money("149.99"), average: average))
        #expect(!PlottedMonths.isPeak(Fixed.money("150.00"), average: average))
        #expect(PlottedMonths.isPeak(Fixed.money("150.01"), average: average))
        // Nothing to compare with.
        #expect(!PlottedMonths.isPeak(Fixed.money("10.00"), average: 0))
        #expect(!PlottedMonths.isPeak(0, average: 0))
    }

    @Test("Two years back and eighteen months ahead, averaged over the months with a record")
    func window() throws {
        let start = MonthRange.start(of: Fixed.today, offsetByMonths: -5, calendar: Fixed.calendar)
        let ledger = Fixed.ledger([Fixed.subscription("Plan", price: "10.00", anchor: start)])
        let months = ledger.plottedMonths
        #expect(months.timeline.buckets.count == 24 + 1 + 18)
        let recorded = months.timeline.buckets.filter { !$0.isBeforeRecord }
        #expect(recorded.count == 5 + 1 + 18)
        // Ten a month from the first one on: the empty months before do not count.
        #expect(months.average == Fixed.money("10.00"))
        #expect(!months.timeline.buckets.contains { months.isPeak($0) })
        #expect(!months.isPeak(try #require(months.timeline.buckets.first)))
    }

    @Test("A library with nothing has no average and no mark")
    func nothing() {
        let months = Fixed.ledger([]).plottedMonths
        #expect(months.average == 0)
        #expect(!months.timeline.buckets.contains { months.isPeak($0) })
    }
}

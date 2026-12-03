import Foundation
import Testing

@Suite("iPhone clock")
struct PhoneClockTests {
    @Test("A day is held at noon where the device is, and nonsense is not a day")
    func day() throws {
        let rome = try #require(TimeZone(identifier: "Europe/Rome"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = rome
        let day = try #require(PhoneClock.day("2026-12-01", timeZone: rome))
        #expect(calendar.dateComponents([.year, .month, .day, .hour], from: day) == DateComponents(year: 2026, month: 12, day: 1, hour: 12))
        #expect(PhoneClock.day("2027-02-30", timeZone: rome) == nil)
        #expect(PhoneClock.day("today", timeZone: rome) == nil)
        #expect(PhoneClock.day("", timeZone: rome) == nil)
    }
}

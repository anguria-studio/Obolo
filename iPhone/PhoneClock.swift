import Foundation

/// The app's clock. Debug builds can hold it on a day, so that a test of what the app
/// shows does not depend on when it runs: `-today 2026-12-01`.
enum PhoneClock {
    static let now: @Sendable () -> Date = {
        #if DEBUG
        if let text = UserDefaults.standard.string(forKey: "today"), let day = day(text) {
            return { day }
        }
        #endif
        return { Date() }
    }()

    /// Noon on "2026-12-01", in the device's own calendar day.
    static func day(_ text: String, timeZone: TimeZone = .autoupdatingCurrent) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let wanted = DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)
        guard let date = calendar.date(from: wanted),
              calendar.dateComponents([.year, .month, .day], from: date) == DateComponents(year: parts[0], month: parts[1], day: parts[2])
        else { return nil }
        return date
    }
}

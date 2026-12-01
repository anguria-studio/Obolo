import XCTest

/// Calendar: picking a day, its payments, and changing month. Fixtures only, on 24 November 2026.
@MainActor
final class CalendarUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-today", "2026-11-24", "-fixture", "calendar", "-tab", "calendar"]
        app.launch()
        XCTAssertTrue(day(app, "2026-11-24").waitForExistence(timeout: 10))
        return app
    }

    private func day(_ app: XCUIApplication, _ date: String) -> XCUIElement { app.buttons["day-\(date)"] }

    private func line(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["calendar-line"].firstMatch }

    private func expectLine(_ app: XCUIApplication, hasPrefix text: String, line number: UInt = #line) {
        let says = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", text), object: line(app))
        XCTAssertEqual(XCTWaiter().wait(for: [says], timeout: 3), .completed, line(app).exists ? line(app).label : "no line", line: number)
    }

    func testPickingDays() {
        let app = launch()
        // On today, which has none.
        XCTAssertTrue(day(app, "2026-11-24").isSelected)
        expectLine(app, hasPrefix: "Tue 24 Nov, today, no payments")
        XCTAssertFalse(app.buttons["Dollar plan"].exists)
        XCTAssertEqual(app.descendants(matching: .any)["calendar-total"].firstMatch.label.prefix(12), "28 payments,")

        // One, then two, then an empty one.
        day(app, "2026-11-03").tap()
        expectLine(app, hasPrefix: "Tue 3 Nov, ")
        XCTAssertTrue(day(app, "2026-11-03").isSelected && !day(app, "2026-11-24").isSelected)
        XCTAssertTrue(app.buttons["Single"].waitForExistence(timeout: 2))
        day(app, "2026-11-19").tap()
        XCTAssertTrue(app.buttons["Dollar plan"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["Yearly app"].exists)
        XCTAssertTrue((app.buttons["Dollar plan"].value as? String)?.hasPrefix("AI tools, 121,71") == true)
        sleep(1)
        XCTAssertFalse(app.buttons["Single"].exists)
        day(app, "2026-11-20").tap()
        expectLine(app, hasPrefix: "Fri 20 Nov, no payments")
        sleep(1)
        XCTAssertFalse(app.buttons["Dollar plan"].exists)
        // The picked one again stays picked.
        day(app, "2026-11-20").tap()
        XCTAssertTrue(day(app, "2026-11-20").isSelected)

        day(app, "2026-11-25").tap()
        expectLine(app, hasPrefix: "Wed 25 Nov, tomorrow, ")
        XCTAssertEqual(day(app, "2026-11-25").label, "25 November, Three A and Three B and Three C and Weekly box")
        day(app, "2026-11-12").tap()
        expectLine(app, hasPrefix: "Thu 12 Nov, total unknown")
        // A day outside the month is not one.
        XCTAssertFalse(day(app, "2026-12-01").exists)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'day-2026'")).count, 30)
    }

    func testOpeningDetailAndComingBack() {
        let app = launch()
        day(app, "2026-11-19").tap()
        XCTAssertTrue(app.buttons["Dollar plan"].waitForExistence(timeout: 2))
        sleep(1)
        app.buttons["Dollar plan"].tap()
        XCTAssertTrue(app.staticTexts["detail-name"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["detail-name"].label, "Dollar plan")
        sleep(1)
        app.buttons["detail-close"].tap()
        XCTAssertTrue(app.staticTexts["detail-name"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(day(app, "2026-11-19").isSelected)
        // Another tab and back keeps the day.
        app.tabBars.buttons["All"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["All"].firstMatch.waitForExistence(timeout: 3))
        app.tabBars.buttons["Calendar"].firstMatch.tap()
        XCTAssertTrue(day(app, "2026-11-19").waitForExistence(timeout: 3))
        XCTAssertTrue(day(app, "2026-11-19").isSelected)
    }

    /// The last card can be brought above the tab bar.
    func testTwelvePaymentsScroll() {
        let app = launch()
        day(app, "2026-11-15").tap()
        XCTAssertTrue(app.buttons["Day plan 01"].waitForExistence(timeout: 2))
        let last = app.buttons["Day plan 12"]
        for _ in 0..<6 where !last.isHittable || last.frame.maxY > 770 { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(last.isHittable)
        last.tap()
        XCTAssertTrue(app.staticTexts["detail-name"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["detail-name"].label, "Day plan 12")
    }
}

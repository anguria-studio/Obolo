import XCTest

/// Calendar: picking a day, its payments, and changing month. Fixtures only, on 24 November 2026.
@MainActor
final class CalendarUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-today", "2026-11-24", "-fixture", "calendar", "-tab", "calendar"]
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
        XCTAssertTrue((app.buttons["Dollar plan"].value as? String)?.hasPrefix("AI tools, \(testNumber(121.71, fractionDigits: 2, in: app))") == true)
        XCTAssertTrue(app.buttons["Single"].waitForNonExistence(timeout: 3))
        day(app, "2026-11-20").tap()
        expectLine(app, hasPrefix: "Fri 20 Nov, no payments")
        XCTAssertTrue(app.buttons["Dollar plan"].waitForNonExistence(timeout: 3))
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
        XCTAssertTrue(app.buttons["Dollar plan"].waitForHittable())
        app.buttons["Dollar plan"].tap()
        XCTAssertTrue(app.staticTexts["detail-name"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["detail-name"].label, "Dollar plan")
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
        for _ in 0..<6 where !last.isHittable || last.frame.maxY > app.tabBars.firstMatch.frame.minY { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(last.isHittable)
        last.tap()
        XCTAssertTrue(app.staticTexts["detail-name"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["detail-name"].label, "Day plan 12")
    }

    // MARK: Changing month

    private func expectMonth(_ app: XCUIApplication, _ name: String, line number: UInt = #line) {
        let title = app.descendants(matching: .any)["calendar-title"].firstMatch
        let says = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Month, \(name)"), object: title)
        XCTAssertEqual(XCTWaiter().wait(for: [says], timeout: 4), .completed, title.label, line: number)
    }

    /// A sideways drag on the days, from one of them.
    private func swipe(_ app: XCUIApplication, by dx: CGFloat, over day: XCUIElement, velocity: XCUIGestureVelocity = .default) {
        XCTAssertTrue(day.waitForHittable())
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            .withOffset(CGVector(dx: -dx / 2, dy: day.frame.midY - app.frame.minY))
        from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: dx, dy: 4)), withVelocity: velocity, thenHoldForDuration: 0)
    }

    func testArrowsAndToday() {
        let app = launch()
        expectMonth(app, "November 2026")
        XCTAssertFalse(app.buttons["calendar-today"].exists)
        app.buttons["calendar-next"].tap()
        expectMonth(app, "December 2026")
        // Nothing is picked, and nothing shows under the key.
        XCTAssertFalse(line(app).exists)
        XCTAssertFalse(day(app, "2026-12-01").isSelected)
        XCTAssertTrue(app.buttons["calendar-today"].exists)
        day(app, "2026-12-03").tap()
        expectLine(app, hasPrefix: "Thu 3 Dec, ")
        XCTAssertTrue(app.buttons["Single"].waitForExistence(timeout: 2))
        // Back by the arrow: today, whatever was picked.
        app.buttons["calendar-previous"].tap()
        expectMonth(app, "November 2026")
        XCTAssertTrue(day(app, "2026-11-24").isSelected)
        expectLine(app, hasPrefix: "Tue 24 Nov, today")
        XCTAssertFalse(app.buttons["calendar-today"].exists)

        // Quick presses are all counted.
        for _ in 0..<4 { app.buttons["calendar-previous"].tap() }
        expectMonth(app, "July 2026")
        app.buttons["calendar-today"].tap()
        expectMonth(app, "November 2026")
        XCTAssertTrue(day(app, "2026-11-24").isSelected)
        day(app, "2026-11-19").tap()
        expectLine(app, hasPrefix: "Thu 19 Nov, ")
    }

    func testAnEmptyMonth() {
        let app = launch()
        for _ in 0..<18 { app.buttons["calendar-previous"].tap() }
        expectMonth(app, "May 2025")
        XCTAssertEqual(app.descendants(matching: .any)["calendar-total"].firstMatch.label, "No payments this month")
        XCTAssertFalse(line(app).exists)
    }

    func testSwipes() {
        let app = launch()
        swipe(app, by: -260, over: day(app, "2026-11-19"))
        expectMonth(app, "December 2026")
        XCTAssertFalse(line(app).exists)
        swipe(app, by: 260, over: day(app, "2026-12-19"))
        expectMonth(app, "November 2026")
        XCTAssertTrue(day(app, "2026-11-24").isSelected)
        // A swipe that begins on a day does not pick it, and a short one comes back.
        swipe(app, by: -60, over: day(app, "2026-11-24"), velocity: .slow)
        expectMonth(app, "November 2026")
        XCTAssertTrue(day(app, "2026-11-24").isSelected)
        // Up and down is the page's: it scrolls, in the same month.
        day(app, "2026-11-15").tap()
        XCTAssertTrue(app.buttons["Day plan 01"].waitForExistence(timeout: 2))
        let picked = day(app, "2026-11-15")
        let before = picked.frame.minY
        let from = picked.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: 6, dy: -200)))
        XCTAssertTrue(picked.waitUntil(NSPredicate { element, _ in
            guard let element = element as? XCUIElement else { return false }
            return element.frame.minY < before - 80
        }))
        XCTAssertTrue(picked.isSelected)
    }

    func testTheMonthPanelReachesTheMonthsAhead() {
        let app = launch()
        app.descendants(matching: .any)["calendar-title"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["month-panel"].waitForExistence(timeout: 3))
        app.buttons["Next year"].tap()
        XCTAssertEqual(app.staticTexts["month-panel-year"].label, "2027")
        app.buttons["December 2027"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["month-panel"].waitForNonExistence(timeout: 3))
        expectMonth(app, "December 2027")
        XCTAssertFalse(line(app).exists)
        // Home's month is its own.
        app.tabBars.buttons["Home"].firstMatch.tap()
        XCTAssertTrue(app.buttons["home-month"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["home-month"].label.contains("Nov"), app.buttons["home-month"].label)
        app.tabBars.buttons["Calendar"].firstMatch.tap()
        expectMonth(app, "December 2027")
        // This month, from the panel, picks today.
        app.descendants(matching: .any)["calendar-title"].firstMatch.tap()
        XCTAssertTrue(app.buttons["This month"].waitForExistence(timeout: 3))
        app.buttons["This month"].tap()
        expectMonth(app, "November 2026")
        XCTAssertTrue(day(app, "2026-11-24").isSelected)
    }
}

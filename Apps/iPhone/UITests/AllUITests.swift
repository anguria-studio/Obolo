import XCTest

/// All: its cards, sorts, filters and search. Fixtures only, so nothing in the sample
/// library changes.
@MainActor
final class AllUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ fixture: String, _ arguments: [String] = ["-allSorting", "nextPayment"]) -> XCUIApplication {
        let app = TestDay.launch(["-tab", "all", "-fixture", fixture] + arguments)
        XCTAssertTrue(app.staticTexts["All"].firstMatch.waitForExistence(timeout: 10) || app.buttons["Add subscription"].exists)
        return app
    }

    /// The cards on screen, top to bottom.
    private func cards(_ app: XCUIApplication) -> [String] {
        app.scrollViews["subscriptions-list"].buttons.allElementsBoundByIndex
            .filter { $0.isHittable && $0.frame.height >= 60 }
            .map(\.label)
    }

    private func pick(_ app: XCUIApplication, _ sort: String) {
        app.buttons["all-sort"].tap()
        let row = app.buttons["panel-\(sort)"]
        XCTAssertTrue(row.waitForExistence(timeout: 2))
        // Modal: nothing behind it can be touched.
        XCTAssertFalse(app.buttons["all-sort"].isHittable)
        row.tap()
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: row)
        XCTAssertEqual(XCTWaiter().wait(for: [closed], timeout: 2), .completed)
        XCTAssertTrue(app.buttons["all-sort"].waitForLabel("Sort by \(sort)"))
    }

    func testAllSortChoicesAreReachableAtLargestTextSize() {
        let app = launch("mixed", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let sort = app.buttons["all-sort"]
        XCTAssertTrue(sort.waitForHittable())
        sort.tap()

        let panel = app.descendants(matching: .any)["sort-panel"].firstMatch
        let cancelled = app.buttons["panel-Cancelled"]
        XCTAssertTrue(panel.waitForExistence(timeout: 3))
        for _ in 0..<3 where !cancelled.isHittable || cancelled.frame.maxY > app.frame.maxY {
            panel.swipeUp()
        }
        XCTAssertTrue(cancelled.waitForHittable())
        XCTAssertLessThanOrEqual(cancelled.frame.maxY, app.frame.maxY)
        cancelled.tap()
        XCTAssertTrue(app.buttons["all-back"].waitForHittable())
    }

    func testEverySortBothWays() {
        // The launch argument would win over a pick: the sort is the kept one.
        let app = launch("many", [])
        if app.buttons["all-sort"].label != "Sort by Next payment" { pick(app, "Next payment") }
        pick(app, "Price")
        XCTAssertEqual(app.buttons["all-sort"].label, "Sort by Price")
        XCTAssertEqual(cards(app).prefix(2), ["AI tools 1", "Streaming 1"])
        pick(app, "Price")
        XCTAssertEqual(cards(app).prefix(2), ["Fitness & health 3", "Cloud storage 2"])
        pick(app, "Name")
        XCTAssertEqual(cards(app).prefix(2), ["AI tools 1", "AI tools 2"])
        pick(app, "Name")
        XCTAssertEqual(cards(app).first, "Utilities & telecom 2")
        pick(app, "Category")
        XCTAssertTrue(app.descendants(matching: .any)["group-AI tools"].exists)
        XCTAssertEqual(cards(app).prefix(3), ["AI tools 1", "AI tools 2", "Streaming 1"])
        pick(app, "Category")
        XCTAssertEqual(cards(app).prefix(2), ["Cloud storage 2", "Cloud storage 1"])
        pick(app, "Next payment")
        XCTAssertEqual(cards(app).first, "AI tools 1")

        // Kept on this phone.
        pick(app, "Name")
        app.terminate()
        let again = launch("many", [])
        XCTAssertEqual(again.buttons["all-sort"].label, "Sort by Name")
        pick(again, "Next payment")

        // The scrim closes the panel and picks nothing.
        again.buttons["all-sort"].tap()
        XCTAssertTrue(again.buttons["panel-Price"].waitForExistence(timeout: 2))
        again.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.8)).tap()
        XCTAssertTrue(again.buttons["panel-Price"].waitForNonExistence(timeout: 3))
        XCTAssertEqual(again.buttons["all-sort"].label, "Sort by Next payment")
    }

    func testChangingSortReturnsToTheTop() {
        let app = launch("hundred", [])
        XCTAssertTrue(app.staticTexts["All"].isHittable)
        pick(app, "Name")
        let first = cards(app).first
        app.swipeUp()
        app.swipeUp()
        XCTAssertNotEqual(cards(app).first, first)
        // A little way up, the header is back: the sort is at hand wherever the list is.
        app.swipeDown(velocity: .slow)
        XCTAssertNotEqual(cards(app).first, first)
        pick(app, "Price")
        XCTAssertTrue(app.staticTexts["All"].isHittable)
        pick(app, "Name")
        XCTAssertEqual(cards(app).first, first)
        pick(app, "Next payment")
    }

    /// Drags the list by `dy` with a finger that stops before it lifts.
    private func drag(_ app: XCUIApplication, by dy: CGFloat) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: dy < 0 ? 0.74 : 0.35))
        from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: 0, dy: dy)), withVelocity: .slow, thenHoldForDuration: 0.3)
    }

    func testTheHeaderGoesAndComesBack() {
        let app = launch("hundred", ["-allSorting", "name"])
        let sort = app.buttons["all-sort"], list = app.scrollViews["subscriptions-list"], field = app.textFields["all-search"]
        let total = app.descendants(matching: .any)["all-total"].firstMatch
        XCTAssertTrue(sort.isHittable)
        let top = sort.frame.minY
        let headerBand = (top - sort.frame.height)...(top + sort.frame.height)
        let atTop = NSPredicate { element, _ in
            guard let element = element as? XCUIElement, element.exists else { return false }
            return element.isHittable && abs(element.frame.minY - top) < 1
        }
        // A little, and it comes back: near the top it is always there.
        drag(app, by: -45)
        XCTAssertTrue(sort.waitUntil(atTop))
        // Further, and it is gone, to a finger and to VoiceOver.
        drag(app, by: -320)
        XCTAssertTrue(total.waitForNonExistence(timeout: 3))
        XCTAssertFalse(sort.exists && sort.isHittable)
        // The cards have its space: one can be opened there.
        let high = list.buttons.allElementsBoundByIndex.first {
            $0.isHittable && headerBand.contains($0.frame.minY) && $0.frame.height >= 60
        }
        guard let high else { return XCTFail("No card in the header's place") }
        let place = high.frame.minY
        high.tap()
        XCTAssertTrue(app.staticTexts["detail-name"].waitForExistence(timeout: 3))
        app.buttons["detail-close"].tap()
        XCTAssertTrue(app.staticTexts["detail-name"].waitForNonExistence(timeout: 4))
        // As it was, and the list where it was.
        XCTAssertFalse(app.descendants(matching: .any)["all-total"].exists)
        XCTAssertEqual(high.frame.minY, place, accuracy: 1)
        // Another tab and back too. The bar is minimised: a tap opens it.
        app.buttons["All"].firstMatch.tap()
        XCTAssertTrue(app.tabBars.buttons["Home"].firstMatch.waitForExistence(timeout: 2))
        XCTAssertFalse(app.descendants(matching: .any)["all-total"].exists)
        app.tabBars.buttons["Home"].firstMatch.tap()
        XCTAssertTrue(app.buttons["home-month"].waitForExistence(timeout: 3))
        app.tabBars.buttons["All"].firstMatch.tap()
        XCTAssertTrue(list.waitForExistence(timeout: 3))
        XCTAssertFalse(total.exists)

        // Back with a drag the other way, far from the top, and no search: that is the top's.
        drag(app, by: 140)
        XCTAssertTrue(sort.waitUntil(atTop))
        XCTAssertFalse(field.exists)
        // Less than half of it goes: it comes back.
        drag(app, by: -30)
        XCTAssertTrue(sort.waitUntil(atTop))

        // At the top, the pull reveals the search, and the header stays with it.
        for _ in 0..<4 where !field.exists { drag(app, by: 400) }
        XCTAssertTrue(field.waitForExistence(timeout: 2))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText("a")
        XCTAssertTrue(field.waitForValue("a"))
        // Start on a result. A drag from the bottom of the screen lands on the keyboard.
        let fieldY = field.frame.midY
        let result = list.buttons["AI tools 3"].firstMatch
        XCTAssertTrue(result.waitForHittable())
        let resultY = result.frame.midY
        let centre = CGVector(dx: 0.5, dy: 0.5)
        result.coordinate(withNormalizedOffset: centre).press(
            forDuration: 0.05, thenDragTo: field.coordinate(withNormalizedOffset: centre),
            withVelocity: .slow, thenHoldForDuration: 0.3
        )
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertTrue(!result.exists || result.frame.midY < resultY)
        XCTAssertTrue(field.isHittable)
        XCTAssertEqual(field.frame.midY, fieldY, accuracy: 1)
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["All"].waitForHittable())
    }

    func testAShortListKeepsItsHeader() {
        let app = launch("single")
        drag(app, by: -300)
        XCTAssertTrue(app.buttons["all-sort"].isHittable)
    }

    /// Opens the list of cancelled ones from the sorts.
    private func openCancelled(_ app: XCUIApplication, count: Int) {
        app.buttons["all-sort"].tap()
        let row = app.buttons["panel-Cancelled"]
        XCTAssertTrue(row.waitForExistence(timeout: 2))
        XCTAssertEqual(row.label, "Cancelled, \(count)")
        XCTAssertFalse(row.isSelected)
        row.tap()
        XCTAssertTrue(app.buttons["all-back"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["all-sort"].waitForLabel("Sort by End date"))
    }

    func testCancelledAndEdgeCases() {
        let app = launch("mixed")
        XCTAssertTrue(app.descendants(matching: .any)["group-Due soon"].label.hasPrefix("Due soon, "))
        let total = app.descendants(matching: .any)["all-total"].firstMatch
        XCTAssertTrue(total.label.hasSuffix(" a month"), total.label)
        XCTAssertEqual(total.frame.midY, app.buttons["all-sort"].frame.midY, accuracy: 8)
        openCancelled(app, count: 3)
        // Named for what it is, by end date: what is left, what is over, no date.
        XCTAssertEqual(app.buttons["all-back"].label, "All subscriptions")
        XCTAssertGreaterThanOrEqual(app.buttons["all-back"].frame.height, 44)
        XCTAssertTrue(app.staticTexts["Cancelled"].exists)
        XCTAssertFalse(total.exists)
        XCTAssertEqual(app.buttons["all-sort"].label, "Sort by End date")
        XCTAssertEqual(cards(app), ["Access left", "Access over", "Cancelled"])
        XCTAssertFalse(app.descendants(matching: .any)["group-Due soon"].exists)
        let value = { (name: String) in app.buttons[name].firstMatch.value as? String ?? "" }
        XCTAssertTrue(value("Access left").contains("Ends "), value("Access left"))
        XCTAssertTrue(value("Access over").contains("Ended "), value("Access over"))
        XCTAssertTrue(value("Cancelled").contains("Cancelled"), value("Cancelled"))
        // Sorts only: not this list again.
        app.buttons["all-sort"].tap()
        XCTAssertTrue(app.buttons["panel-End date"].waitForExistence(timeout: 2))
        XCTAssertEqual(app.buttons["panel-End date"].label, "End date, latest")
        XCTAssertFalse(app.buttons["panel-Cancelled"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.8)).tap()
        XCTAssertTrue(app.buttons["panel-End date"].waitForNonExistence(timeout: 3))
        app.buttons["all-back"].tap()
        XCTAssertTrue(total.waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons["all-sort"].label, "Sort by Next payment")
        XCTAssertTrue(value("Dollar plan").contains("a month"))
    }

    func testNothingCancelledAndAnEmptyLibrary() {
        var app = launch("single")
        XCTAssertEqual(cards(app), ["Music"])
        app.buttons["all-sort"].tap()
        XCTAssertTrue(app.buttons["panel-Name"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["panel-Cancelled"].exists)
        // The bar's + is the only one.
        XCTAssertFalse(app.buttons["add-subscription"].exists)
        app.terminate()
        app = launch("empty")
        XCTAssertTrue(app.staticTexts["No subscriptions yet"].waitForExistence(timeout: 5))
    }

    func testSearch() {
        let app = launch("mixed")
        let field = app.textFields["all-search"]
        XCTAssertFalse(field.exists)
        let list = app.scrollViews["subscriptions-list"]
        list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            .press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        // Across both lists.
        field.typeText("acc")
        XCTAssertTrue(field.waitForValue("acc"))
        XCTAssertTrue(app.buttons["Access left"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Access over"].waitForExistence(timeout: 3))
        XCTAssertEqual(Set(cards(app)), ["Access left", "Access over"])
        field.typeText("zz")
        XCTAssertTrue(app.staticTexts["all-empty"].waitForLabel("No results for “acczz”"))
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["all-total"].exists)
    }
}

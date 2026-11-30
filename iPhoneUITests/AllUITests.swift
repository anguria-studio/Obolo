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
        sleep(1)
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
        sleep(1)
        XCTAssertFalse(again.buttons["panel-Price"].exists)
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
        // The header stays: the sort is at hand wherever the list is.
        pick(app, "Price")
        pick(app, "Name")
        XCTAssertEqual(cards(app).first, first)
        pick(app, "Next payment")
    }

    func testFiltersAndEdgeCases() {
        let app = launch("mixed")
        XCTAssertEqual(app.buttons["all-active"].label, "Active, 12")
        XCTAssertTrue(app.descendants(matching: .any)["group-Due soon"].label.hasPrefix("Due soon, "))
        app.buttons["all-inactive"].tap()
        sleep(1)
        XCTAssertEqual(Set(cards(app)), ["Access left", "Access over", "Cancelled"])
        XCTAssertFalse(app.descendants(matching: .any)["group-Due soon"].exists)
        let value = { (name: String) in app.buttons[name].firstMatch.value as? String ?? "" }
        XCTAssertTrue(value("Access left").contains("Ends "), value("Access left"))
        XCTAssertTrue(value("Access over").contains("Cancelled"), value("Access over"))
        app.buttons["all-active"].tap()
        sleep(1)
        XCTAssertTrue(value("Dollar plan").contains("a month"))
    }

    func testPillsHideWithoutInactiveSubscriptionsAndAnEmptyLibrary() {
        var app = launch("single")
        XCTAssertEqual(cards(app), ["Music"])
        XCTAssertFalse(app.buttons["all-active"].exists)
        XCTAssertTrue(app.buttons["all-sort"].exists)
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
        // Across active and inactive.
        field.typeText("acc")
        sleep(1)
        XCTAssertEqual(Set(cards(app)), ["Access left", "Access over"])
        XCTAssertFalse(app.buttons["all-active"].exists)
        field.typeText("zz")
        XCTAssertEqual(app.staticTexts["all-empty"].label, "No results for “acczz”")
        app.buttons["Cancel"].firstMatch.tap()
        sleep(1)
        XCTAssertFalse(field.exists)
        XCTAssertTrue(app.buttons["all-active"].exists)
    }
}

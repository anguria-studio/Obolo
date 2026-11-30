import XCTest

/// The detail sheet: opening, closing, its payments, and editing from it. Fixtures only.
@MainActor
final class DetailUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ fixture: String = "mixed", _ arguments: [String] = []) -> XCUIApplication {
        let app = TestDay.launch(["-tab", "all", "-fixture", fixture, "-allSorting", "name"] + arguments)
        XCTAssertTrue(app.scrollViews["subscriptions-list"].waitForExistence(timeout: 10))
        return app
    }

    private func open(_ app: XCUIApplication, _ name: String) {
        let card = app.buttons[name].firstMatch
        for _ in 0..<6 where !card.exists || card.frame.maxY > 780 { app.swipeUp(velocity: .slow) }
        card.tap()
        XCTAssertTrue(app.staticTexts["detail-name"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["detail-name"].label, name)
        sleep(1)
    }

    private func expectClosed(_ app: XCUIApplication) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.staticTexts["detail-name"])
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 4), .completed)
    }

    func testOpensAndCloses() {
        let app = launch()
        open(app, "Dollar plan")
        let readout = app.descendants(matching: .any)["detail-readout"]
        XCTAssertTrue(readout.label.hasPrefix("AI tools, 121,71"), readout.label)
        app.buttons["detail-close"].tap()
        expectClosed(app)
        // Swiped down.
        open(app, "Dollar plan")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.09)).press(
            forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)), withVelocity: .fast, thenHoldForDuration: 0
        )
        expectClosed(app)
    }

    func testEveryKindOpens() {
        let app = launch()
        for name in ["Access left", "Cancelled", "Domain", "Estimate", "Large yearly", "No date", "No rate at all", "Old monthly", "Quarterly", "Trial", "Weekly box"] {
            let inactive = ["Access left", "Cancelled"].contains(name)
            app.buttons[inactive ? "all-inactive" : "all-active"].tap()
            sleep(1)
            open(app, name)
            XCTAssertEqual(app.descendants(matching: .any)["detail-history"].exists, name != "No date")
            XCTAssertEqual(app.buttons["Account page"].exists, name == "Old monthly")
            XCTAssertEqual(app.descendants(matching: .any)["detail-reminder"].exists, !inactive)
            app.buttons["detail-close"].tap()
            expectClosed(app)
        }
    }

    func testAPaymentLightsAndGoesOut() {
        let app = launch()
        open(app, "Large yearly")
        sleep(2)
        let history = app.descendants(matching: .any)["detail-history"]
        // The strip's blocks run down from the left: the one at the left end is paid.
        let scan = stride(from: 0.2, to: 0.8, by: 0.03).map { CGVector(dx: $0, dy: 0.35) }
        var hit: XCUICoordinate?
        for offset in scan {
            let point = history.coordinate(withNormalizedOffset: offset)
            point.tap()
            if app.staticTexts["detail-payment"].waitForExistence(timeout: 0.6) { hit = point; break }
        }
        guard let hit else { return XCTFail("No payment lit") }
        XCTAssertTrue(app.staticTexts["detail-payment"].label.hasSuffix("paid"), app.staticTexts["detail-payment"].label)
        XCTAssertEqual(history.value as? String, app.staticTexts["detail-payment"].label)
        // The same one again, then elsewhere.
        hit.tap()
        XCTAssertFalse(app.staticTexts["detail-payment"].waitForExistence(timeout: 0.6))
        hit.tap()
        XCTAssertTrue(app.staticTexts["detail-payment"].waitForExistence(timeout: 1))
        app.descendants(matching: .any)["detail-readout"].tap()
        XCTAssertFalse(app.staticTexts["detail-payment"].waitForExistence(timeout: 0.6))
    }

    func testEditingReturnsToDetailWithTheNewValues() {
        let app = launch()
        open(app, "Dollar plan")
        app.buttons["detail-edit"].tap()
        XCTAssertTrue(app.navigationBars["Edit Subscription"].waitForExistence(timeout: 3))
        let name = app.textFields["subscription-name"]
        name.tap()
        name.typeText(" 2")
        app.buttons["save-subscription"].tap()
        let renamed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Dollar plan 2'"), object: app.staticTexts["detail-name"])
        XCTAssertEqual(XCTWaiter().wait(for: [renamed], timeout: 5), .completed)
        app.buttons["detail-close"].tap()
        expectClosed(app)
        XCTAssertTrue(app.buttons["Dollar plan 2"].exists)
    }
}

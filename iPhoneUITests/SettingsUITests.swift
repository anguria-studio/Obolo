import XCTest

/// Settings. Fixtures only, and no network.
@MainActor
final class SettingsUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ arguments: [String] = []) -> XCUIApplication {
        let app = TestDay.launch(["-fixture", "mixed"] + arguments)
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10))
        sleep(1)
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["settings-title"].waitForExistence(timeout: 3))
        sleep(1)
        return app
    }

    private func expectTitle(_ app: XCUIApplication, _ title: String) {
        let says = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", title), object: app.staticTexts["settings-title"].firstMatch)
        XCTAssertEqual(XCTWaiter().wait(for: [says], timeout: 4), .completed)
        sleep(1)
    }

    func testOpeningClosingAndTheBaseCurrency() {
        let app = launch()
        XCTAssertEqual(app.staticTexts["settings-title"].label, "Settings")
        XCTAssertEqual(app.buttons["settings-Base currency"].value as? String, "EUR")
        XCTAssertEqual(app.buttons["settings-Exchange rates"].value as? String, "Automatic")
        app.buttons["settings-Base currency"].tap()
        XCTAssertTrue(app.buttons["panel-USD"].waitForExistence(timeout: 3))
        app.buttons["panel-USD"].tap()
        sleep(1)
        XCTAssertEqual(app.buttons["settings-Base currency"].value as? String, "USD")
        // Home follows behind it.
        app.buttons["settings-close"].tap()
        XCTAssertTrue(app.staticTexts["settings-title"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.descendants(matching: .any)["home-readout"].firstMatch.label.contains("dollar"), app.descendants(matching: .any)["home-readout"].firstMatch.label)
    }

    func testARateTypedAndRemoved() {
        let app = launch()
        app.buttons["settings-Exchange rates"].tap()
        expectTitle(app, "Exchange rates")
        let francs = app.descendants(matching: .any)["rate-CHF"].firstMatch
        XCTAssertEqual(francs.value as? String, "No rate")
        francs.tap()
        let field = app.textFields["rate-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["rate-remove"].exists)
        // Not a rate: nothing is kept.
        field.typeText("0")
        app.buttons["rate-done"].tap()
        sleep(1)
        XCTAssertEqual(francs.value as? String, "No rate")
        francs.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        sleep(1)
        field.typeText("1,1")
        app.buttons["rate-done"].tap()
        sleep(1)
        XCTAssertEqual(francs.value as? String, "1,1")
        XCTAssertTrue(francs.label.hasSuffix("CHF · yours"), francs.label)
        // One row is open at a time, and going back folds it.
        app.descendants(matching: .any)["rate-USD"].firstMatch.tap()
        sleep(1)
        XCTAssertEqual(app.textFields.matching(identifier: "rate-field").count, 1)
        app.descendants(matching: .any)["rate-CHF"].firstMatch.tap()
        sleep(1)
        XCTAssertEqual(app.textFields.matching(identifier: "rate-field").count, 1)
        app.buttons["rate-remove"].tap()
        sleep(1)
        XCTAssertEqual(app.descendants(matching: .any)["rate-CHF"].firstMatch.value as? String, "No rate")
        // The swipe from the edge goes back; swiped down, the sheet closes.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        expectTitle(app, "Settings")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.085)).press(
            forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)), withVelocity: .fast, thenHoldForDuration: 0
        )
        XCTAssertTrue(app.staticTexts["settings-title"].waitForNonExistence(timeout: 4))
    }
}

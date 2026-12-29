import XCTest

/// Settings. Fixtures only, and no network.
@MainActor
final class SettingsUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ arguments: [String] = []) -> XCUIApplication {
        let app = TestDay.launch(["-fixture", "mixed"] + arguments)
        XCTAssertTrue(app.buttons["Settings"].waitForHittable(timeout: 10))
        app.buttons["Settings"].tap()
        expectTitle(app, "Settings")
        return app
    }

    private func expectTitle(_ app: XCUIApplication, _ title: String, file: StaticString = #filePath, line: UInt = #line) {
        // Every page uses the same identifier. Wait for the destination title as the sheet changes.
        let heading = app.staticTexts.matching(NSPredicate(format: "identifier == 'settings-title' AND label == %@", title))
        XCTAssertTrue(heading.firstMatch.waitForExistence(timeout: 10), "Expected the \(title) heading", file: file, line: line)
    }

    func testOpeningClosingAndTheBaseCurrency() {
        let app = launch()
        XCTAssertEqual(app.staticTexts["settings-title"].label, "Settings")
        XCTAssertEqual(app.buttons["settings-Base currency"].value as? String, "EUR")
        XCTAssertEqual(app.buttons["settings-Exchange rates"].value as? String, "Automatic")
        app.buttons["settings-Base currency"].tap()
        XCTAssertTrue(app.buttons["panel-USD"].waitForExistence(timeout: 3))
        app.buttons["panel-USD"].tap()
        let change = app.alerts.buttons["Change"]
        XCTAssertTrue(change.waitForExistence(timeout: 3))
        change.tap()
        XCTAssertTrue(app.buttons["settings-Base currency"].waitForValue("USD"))
        // Home follows behind it.
        app.buttons["settings-close"].tap()
        XCTAssertTrue(app.staticTexts["settings-title"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.descendants(matching: .any)["home-readout"].firstMatch.label.contains("dollar"), app.descendants(matching: .any)["home-readout"].firstMatch.label)
    }

    func testCancellingTheBackupPickerLeavesRestoreOpen() {
        let app = launch()
        app.buttons["settings-Import & export"].tap()
        expectTitle(app, "Import & export")
        app.buttons["settings-Restore"].tap()
        expectTitle(app, "Restore")
        let chooseFile = app.buttons["settings-Choose a file"]
        XCTAssertTrue(chooseFile.waitForHittable(timeout: 8))
        chooseFile.tap()

        // Files can take a while to start on a fresh simulator. Cancel can also appear as Other.
        let cancel = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Cancel'")).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 60), "Files did not present Cancel")
        let picker = app.searchFields.firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "Files did not show its search field")
        cancel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 10))
        expectTitle(app, "Restore")
        XCTAssertTrue(chooseFile.waitForHittable(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testARateTypedAndRemoved() {
        let app = launch()
        app.buttons["settings-Exchange rates"].tap()
        expectTitle(app, "Exchange rates")
        let francs = app.descendants(matching: .any)["rate-CHF"].firstMatch
        XCTAssertEqual(francs.value as? String, "No rate")
        let field = app.textFields["rate-field"]
        let keyboard = app.keyboards.firstMatch
        let zero = keyboard.keys["0"]
        func openFrancs(line: UInt = #line) {
            francs.tap()
            XCTAssertTrue(field.waitForHittable(timeout: 8), line: line)
            XCTAssertTrue(zero.waitForHittable(timeout: 10), "Expected the decimal pad", line: line)
        }
        func confirm(_ input: String, line: UInt = #line) {
            XCTAssertTrue(field.waitForValue(input, timeout: 8), "Expected CHF input \(input)", line: line)
            let done = app.buttons["rate-done"]
            XCTAssertTrue(done.waitForHittable(timeout: 8), line: line)
            done.tap()
            XCTAssertTrue(field.waitForNonExistence(timeout: 8), line: line)
        }

        openFrancs()
        XCTAssertFalse(app.buttons["rate-remove"].exists)
        // Use the decimal pad while the row has focus. A zero rate must be rejected.
        zero.tap()
        confirm("0")
        XCTAssertEqual(francs.value as? String, "No rate")

        openFrancs()
        let rate = testNumber(1.1, fractionDigits: 1, in: app)
        field.typeText(rate)
        confirm(rate)
        XCTAssertTrue(francs.waitForValue(rate, timeout: 8), "CHF after saving: \(francs.value ?? "")")
        XCTAssertTrue(francs.label.hasSuffix("CHF · yours"), francs.label)
        // One row is open at a time, and going back folds it.
        app.descendants(matching: .any)["rate-USD"].firstMatch.tap()
        XCTAssertTrue(field.waitForHittable())
        XCTAssertEqual(app.textFields.matching(identifier: "rate-field").count, 1)
        app.descendants(matching: .any)["rate-CHF"].firstMatch.tap()
        XCTAssertTrue(app.buttons["rate-remove"].waitForHittable())
        XCTAssertEqual(app.textFields.matching(identifier: "rate-field").count, 1)
        app.buttons["rate-remove"].tap()
        // Remove closes the editor before the asynchronous write updates the row.
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))
        XCTAssertTrue(francs.waitForValue("No rate", timeout: 8))
        // Hold both interactive transitions past halfway so they don't spring back on release.
        func drag(_ start: XCUICoordinate, to end: CGVector) {
            start.press(
                forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: end),
                withVelocity: .slow, thenHoldForDuration: 0.4
            )
        }
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8))
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        drag(edge, to: CGVector(dx: 0.9, dy: 0.5))
        expectTitle(app, "Settings")
        let title = app.staticTexts["settings-title"].firstMatch
        drag(title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)), to: CGVector(dx: 0.5, dy: 0.9))
        XCTAssertTrue(title.waitForNonExistence(timeout: 8))
    }

    func testACategoryRenamedRecolouredMovedAndDeleted() {
        let app = launch()
        XCTAssertEqual(app.buttons["settings-Categories"].value as? String, "12")
        app.buttons["settings-Categories"].tap()
        expectTitle(app, "Categories")
        let row = { (name: String) in app.buttons["category-row-\(name)"] }
        XCTAssertEqual(row("Software").label, "Software, 3 subscriptions")

        row("Software").tap()
        let name = app.textFields["category-name"]
        XCTAssertTrue(name.waitForHittable())
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertTrue(app.buttons["hue-teal"].isSelected)
        let lime = app.buttons["hue-lime"]
        lime.tap()
        XCTAssertTrue(lime.waitForSelected(timeout: 8))
        XCTAssertFalse(app.buttons["hue-teal"].isSelected)
        name.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        // Clear of the keyboard.
        XCTAssertLessThan(app.buttons["category-delete"].frame.maxY, app.keyboards.firstMatch.frame.minY)
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "Tools\n")
        XCTAssertTrue(name.waitForValue("Tools", timeout: 8), "Category name after editing: \(name.value ?? "")")
        app.buttons["category-done"].tap()
        XCTAssertTrue(row("Tools").waitForExistence(timeout: 3))
        XCTAssertTrue(row("Software").waitForNonExistence(timeout: 3))

        // Dragged by its grip, past the one under it.
        let before = row("Tools").frame.minY
        let height = row("Tools").frame.height
        let grip = row("Tools").coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
        grip.press(forDuration: 0.1, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: height + 2)), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(row("Tools").waitUntil(NSPredicate { element, _ in
            guard let element = element as? XCUIElement else { return false }
            return abs(element.frame.minY - (before + height)) < 1
        }))
        XCTAssertFalse(app.textFields["category-name"].exists)

        // Deleted, in the Mac's words; its subscriptions go to Other.
        row("Tools").tap()
        XCTAssertTrue(app.buttons["category-delete"].waitForHittable())
        app.buttons["category-delete"].tap()
        XCTAssertTrue(app.staticTexts["Its 3 subscriptions move to Other."].waitForExistence(timeout: 3))
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(row("Tools").waitForNonExistence(timeout: 4))
        XCTAssertTrue(row("Other").label.hasPrefix("Other, "), row("Other").label)

        // Other stays.
        row("Other").tap()
        XCTAssertTrue(app.buttons["category-done"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["category-delete"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssertTrue(app.buttons["category-done"].waitForNonExistence(timeout: 3))

        // A new one opens with its name selected.
        app.buttons["categories-add"].tap()
        XCTAssertTrue(app.textFields["category-name"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        app.typeText("Fresh\n")
        XCTAssertTrue(app.textFields["category-name"].waitForValue("Fresh"))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssertTrue(row("Fresh").waitForExistence(timeout: 3))
        app.buttons["settings-back"].tap()
        expectTitle(app, "Settings")
        XCTAssertEqual(app.buttons["settings-Categories"].value as? String, "12")
    }
}

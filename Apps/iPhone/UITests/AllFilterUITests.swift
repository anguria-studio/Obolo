import XCTest

@MainActor
final class AllFilterUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testAddingAfterDeletingTheOnlyCancelledSubscriptionShowsAll() {
        let app = TestDay.launch(["-tab", "all", "-fixture", "single"])
        let music = app.buttons["Music"]
        XCTAssertTrue(music.waitForExistence(timeout: 10))
        music.tap()

        let more = app.buttons["detail-more"]
        XCTAssertTrue(more.waitForExistence(timeout: 3))
        more.tap()
        let cancel = app.buttons["panel-Mark as cancelled…"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 3))
        cancel.tap()
        let confirm = app.buttons["cancel-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()
        let markedCancelled = NSPredicate(format: "label CONTAINS %@", "Cancelled")
        let readout = app.descendants(matching: .any)["detail-readout"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: markedCancelled, object: readout)], timeout: 4), .completed)
        app.buttons["detail-close"].tap()
        XCTAssertTrue(more.waitForNonExistence(timeout: 4))

        app.buttons["all-sort"].tap()
        let cancelled = app.buttons["panel-Cancelled"]
        XCTAssertTrue(cancelled.waitForExistence(timeout: 3))
        cancelled.tap()
        XCTAssertTrue(app.buttons["all-back"].waitForExistence(timeout: 3))
        XCTAssertTrue(music.waitForExistence(timeout: 3))
        music.tap()
        XCTAssertTrue(more.waitForExistence(timeout: 3))
        more.tap()
        let delete = app.buttons["panel-Delete…"]
        XCTAssertTrue(delete.waitForExistence(timeout: 3))
        delete.tap()
        let deleteAlert = app.alerts["Delete Music?"]
        XCTAssertTrue(deleteAlert.waitForExistence(timeout: 3))
        deleteAlert.buttons["Delete"].tap()
        XCTAssertTrue(more.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["No subscriptions yet"].waitForExistence(timeout: 4))

        app.buttons["all-add"].tap()
        let name = app.textFields["form-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        name.tap()
        name.typeText("New plan")
        let amount = app.textFields["form-amount"]
        amount.tap()
        amount.typeText("5")
        app.buttons["form-save"].tap()

        XCTAssertTrue(app.buttons["New plan"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["all-back"].exists)
    }
}

import XCTest

/// Opens the 1-million-row test file and scrolls it the way a person would. XCTest, because Swift Testing has no UI automation.
final class ScrollingUITests: XCTestCase {
    @MainActor
    func testScrollingToTheLastRow() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        openTestFile("1 Million Rows, CSV", in: app)
        XCTAssertTrue(row(1, in: app).waitForExistence(timeout: 60))
        keepScreenshot("1-top")

        let table = app.collectionViews["table"].firstMatch
        for _ in 0 ..< 3 { table.swipeUp(velocity: .fast) }
        XCTAssertFalse(row(1, in: app).exists)
        keepScreenshot("2-after-swipes")

        tapToolbar("Last Row", in: app)
        XCTAssertTrue(row(1_000_000, in: app).waitForExistence(timeout: 10))
        keepScreenshot("3-last-row")
        table.swipeLeft()
        keepScreenshot("4-last-row-sideways")
        table.swipeDown()
        table.swipeUp()
        table.swipeUp()
        XCTAssertTrue(row(1_000_000, in: app).waitForExistence(timeout: 10))
        keepScreenshot("5-last-row-again")

        tapToolbar("First Row", in: app)
        XCTAssertTrue(row(1, in: app).waitForExistence(timeout: 10))
    }

    /// Types over one cell and saves it, and then looks at the other pages. The test file is in the app's temporary folder.
    @MainActor
    func testEditingOneCell() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        openTestFile("1 Million Rows, JSON", in: app)
        XCTAssertTrue(row(1, in: app).waitForExistence(timeout: 90))
        XCTAssertFalse(app.buttons["Save"].firstMatch.isEnabled)
        // The second column, behind the row number and the first one.
        row(1, in: app).coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 84 + 140 + 30, dy: 15)).tap()
        let value = app.textViews["Value"].firstMatch
        XCTAssertTrue(value.waitForExistence(timeout: 10))
        keepScreenshot("6-value")
        value.typeText("Typed \"here\"")
        app.buttons["Done"].firstMatch.tap()
        let changed = app.cells.matching(NSPredicate(format: "label CONTAINS %@", "Typed \"here\"")).firstMatch
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        keepScreenshot("7-changed")
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "1,000,000 rows")).firstMatch.waitForExistence(timeout: 60))

        app.segmentedControls.buttons["Tree"].tap()
        XCTAssertTrue(app.collectionViews["tree"].firstMatch.waitForExistence(timeout: 10))
        keepScreenshot("8-tree")
        app.segmentedControls.buttons["SQL"].tap()
        app.buttons["Run"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["sql status"].firstMatch.waitForExistence(timeout: 90))
        keepScreenshot("9-sql")
    }

    @MainActor
    private func openTestFile(_ name: String, in app: XCUIApplication) {
        app.buttons["More"].firstMatch.tap()
        app.buttons["Test Files"].firstMatch.tap()
        app.buttons[name].firstMatch.tap()
    }

    @MainActor
    private func row(_ number: Int, in app: XCUIApplication) -> XCUIElement {
        app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "Row \(number): ")).firstMatch
    }

    /// On an iPhone the toolbar may put buttons into a menu.
    @MainActor
    private func tapToolbar(_ name: String, in app: XCUIApplication) {
        let button = app.buttons[name].firstMatch
        if !button.exists || !button.isHittable { app.navigationBars.buttons["More"].firstMatch.tap() }
        button.tap()
    }

    @MainActor
    private func keepScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

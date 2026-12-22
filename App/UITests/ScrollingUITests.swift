import XCTest

/// Opens the 1-million-row test file and scrolls it the way a person would. XCTest, because Swift Testing has no UI automation.
final class ScrollingUITests: XCTestCase {
    @MainActor
    func testScrollingToTheLastRow() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        app.buttons["Test Files"].firstMatch.tap()
        app.buttons["1 Million Rows, CSV"].firstMatch.tap()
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

import XCTest

/// Drives the real app against the mock Audiobookshelf server started by CI
/// (`ci/mock_abs_server.py` on port 13378). The primary address is deliberately dead so sign-in
/// has to fail over to the backup address. Screenshots are attached to the test results.
final class EndToEndTests: XCTestCase {
    static let deadPrimary = "http://127.0.0.1:1"
    static let mockServer = "http://127.0.0.1:13378"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSignInWithFailoverBrowseAndPlay() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()

        // Onboarding
        let primary = app.textFields["onboarding.primary"]
        XCTAssertTrue(primary.waitForExistence(timeout: 30), "Onboarding did not appear")
        snapshot("01-onboarding", app)

        primary.tap()
        primary.typeText(Self.deadPrimary)
        let backup = app.textFields["onboarding.backup"]
        backup.tap()
        backup.typeText(Self.mockServer)
        let username = app.textFields["onboarding.username"]
        username.tap()
        username.typeText("demo")
        let password = app.secureTextFields["onboarding.password"]
        password.tap()
        password.typeText("demo")
        snapshot("02-onboarding-filled", app)

        let signIn = app.buttons["onboarding.signIn"]
        if !signIn.isHittable {
            app.swipeUp()
        }
        signIn.tap()

        // Home (reached through the backup address)
        XCTAssertTrue(app.staticTexts["Continue Listening"].waitForExistence(timeout: 45), "Home shelves did not load")
        sleep(2)
        snapshot("03-home", app)

        // Settings shows that the backup address is in use.
        app.buttons["Settings"].firstMatch.tap()
        let summary = app.staticTexts["settings.connectionSummary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        XCTAssertTrue(summary.label.contains("primary address will be used again"), "Expected to be on the backup address, got: \(summary.label)")
        snapshot("04-settings-failover", app)
        app.buttons["Done"].firstMatch.tap()

        // Book detail
        let book = app.buttons["shelf.recently-added.li_1"].firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 10))
        book.tap()
        let play = app.buttons["item.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 15), "Item detail did not open")
        sleep(1)
        snapshot("05-item-detail", app)

        // Playback
        play.tap()
        let close = app.buttons["nowPlaying.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 15), "Now Playing did not open")
        let elapsed = app.staticTexts["nowPlaying.elapsed"]
        XCTAssertTrue(elapsed.waitForExistence(timeout: 10))
        sleep(3)
        let firstReading = elapsed.label
        sleep(4)
        let secondReading = elapsed.label
        snapshot("06-now-playing", app)
        let report = XCTAttachment(string: "elapsed went from \(firstReading) to \(secondReading)")
        report.name = "playback-progress"
        report.lifetime = .keepAlways
        add(report)
        XCTAssertNotEqual(firstReading, secondReading, "Playback position did not advance")

        app.buttons["nowPlaying.list"].tap()
        sleep(1)
        snapshot("07-chapters", app)
        app.buttons["Done"].firstMatch.tap()
        sleep(1)

        close.tap()
        XCTAssertTrue(app.otherElements["miniPlayer"].firstMatch.waitForExistence(timeout: 5) || app.buttons["miniPlayer"].firstMatch.exists)
        sleep(1)
        snapshot("08-mini-player", app)

        // Library tab
        app.buttons["Library"].firstMatch.tap()
        sleep(2)
        snapshot("09-library", app)
        app.staticTexts["Books"].firstMatch.tap()
        sleep(2)
        snapshot("10-books-grid", app)
    }

    @MainActor
    private func snapshot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

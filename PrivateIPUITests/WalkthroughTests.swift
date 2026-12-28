import StoreKitTest
import XCTest

/// Walks through every screen like a new user and saves a screenshot of each.
final class WalkthroughTests: XCTestCase {
    private let app = XCUIApplication()
    private var store: SKTestSession!

    override func setUpWithError() throws {
        continueAfterFailure = false
        store = try SKTestSession(configurationFileNamed: "PrivateIP")
        store.resetToDefaultState()
        store.clearTransactions()
        store.disableDialogs = true
        addUIInterruptionMonitor(withDescription: "Notifications") { alert in
            let allow = alert.buttons["Allow"]
            if allow.exists { allow.tap(); return true }
            return false
        }
        app.launch()
    }

    func testEveryScreen() throws {
        tap("Get started", shot: "01-welcome")
        tap("Agree and continue", shot: "02-your-data")

        see("$69.99", timeout: 30)
        see("Save 35%")
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'Monthly'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Start monthly"].exists, "no free trial may be promised for Monthly")
        XCTAssertFalse(app.buttons["Start 7 days free"].exists)
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'Yearly'")).firstMatch.tap()
        tap("Start 7 days free", shot: "03-price")
        tap("Continue", shot: "04-allow-vpn", timeout: 30)
        allowNotifications()

        see("Not protected")
        XCTAssertTrue(label(containing: "not protected yet").exists, "the demo must say it protects nothing")
        shoot("05-home-off")
        app.buttons["Connect"].tap()
        shoot("06-connecting")
        see("Connected")
        see("240")
        shoot("07-home-on")

        app.tabBars.buttons["Locations"].tap()
        see("Frankfurt")
        shoot("08-locations")

        app.tabBars.buttons["AI Help"].tap()
        see("What’s wrong?")
        shoot("09-ai-help")
        ask("example.com")
        see("Testing other servers")
        shoot("10-ai-fixing")
        see("Site unblocked", timeout: 30)
        shoot("11-ai-fixed")
        app.buttons["Back"].tap()

        ask("mybank.example")
        see("Still blocked", timeout: 30)
        shoot("12-could-not-fix")
        app.buttons["Talk to a human"].firstMatch.tap()
        let message = app.textFields["Write a message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        message.tap()
        message.typeText("My bank app will not open.\n")
        see("My bank app will not open.")
        shoot("13-support")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Back"].firstMatch.tap()

        app.tabBars.buttons["Home"].tap()
        see("Connected")
        app.buttons["Settings"].tap()
        see("Kill switch")
        XCTAssertEqual(app.switches.element(boundBy: 0).value as? String, "0", "kill switch is off by default")
        shoot("14-settings")

        app.tabBars.buttons["Account"].tap()
        see("Active")
        shoot("15-account")
    }

    /// Closing the price screen must not trap the user, and connecting without a plan asks for one.
    func testNoPlanCannotConnect() {
        app.buttons["Get started"].tap()
        app.buttons["Agree and continue"].tap()
        see("$69.99", timeout: 30)
        app.buttons["Close"].tap()
        see("Not protected")
        app.buttons["Connect"].tap()
        see("One honest price")
        app.buttons["Close"].tap()
        see("Not protected")
    }

    // MARK: Helpers

    private func label(containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func see(_ text: String, timeout: TimeInterval = 10, line: UInt = #line) {
        XCTAssertTrue(label(containing: text).waitForExistence(timeout: timeout), "missing: \(text)", line: line)
    }

    private func tap(_ button: String, shot: String, timeout: TimeInterval = 10, line: UInt = #line) {
        let b = app.buttons[button]
        XCTAssertTrue(b.waitForExistence(timeout: timeout), "missing button: \(button)", line: line)
        shoot(shot)
        b.tap()
    }

    private func ask(_ text: String) {
        let field = app.textFields["Type or paste a link"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(text + "\n")
    }

    private func allowNotifications() {
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
    }

    private func shoot(_ name: String) {
        Thread.sleep(forTimeInterval: name.contains("connecting") || name.contains("fixing") ? 0 : 0.8)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}

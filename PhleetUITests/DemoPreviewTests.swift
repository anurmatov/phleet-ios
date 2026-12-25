import XCTest

final class DemoPreviewTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testPreviewTabsReturnToSetupWithoutSigningIn() {
        let app = XCUIApplication()
        // The normal app, not the scripted backend: no connection has been configured.
        app.launch()
        let preview = app.buttons["Preview demo"]
        XCTAssertTrue(preview.waitForExistence(timeout: 30))
        preview.tap()
        XCTAssertTrue(app.staticTexts["Sample planner"].waitForExistence(timeout: 30))

        AppTabs.selectRuns(in: app)
        XCTAssertTrue(app.staticTexts["Sample release review"].exists)
        AppTabs.selectChat(in: app)
        XCTAssertTrue(app.staticTexts["The release notes are ready for review."].exists)

        app.buttons["Connect server"].tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 30))
        XCTAssertFalse(app.tabBars.buttons[AppTabs.fleetLabel].exists)
        XCTAssertFalse(SignIn.element(in: app, .setupConnect).exists)

        // A fake sign-in must not have landed in the real credential store.
        app.terminate()
        app.launch()
        XCTAssertTrue(preview.waitForExistence(timeout: 30))
    }

    func testSetupAboutShowsVersionAndProjectLinksAndReturnsToSetup() {
        let app = XCUIApplication()
        app.launch()

        openAbout(in: app)
        assertAboutContent(in: app)
        SignIn.element(in: app, .aboutClose).tap()

        XCTAssertTrue(SignIn.element(in: app, .setupScan).waitForExistence(timeout: 30))
        XCTAssertFalse(SignIn.element(in: app, .setupConnect).exists)
    }

    func testConnectedSettingsOpenTheSameAboutScreen() {
        let app = SignIn.launch()
        SignIn.element(in: app, .fleetConnection).tap()
        XCTAssertTrue(SignIn.element(in: app, .connectionDone).waitForExistence(timeout: 30))
        openAbout(in: app)
        assertAboutContent(in: app)
    }

    private func openAbout(in app: XCUIApplication) {
        let about = SignIn.element(in: app, .aboutOpen)
        for _ in 0..<4 where !about.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(about.isHittable)
        about.tap()
    }

    private func assertAboutContent(in app: XCUIApplication) {
        let version = app.staticTexts.matching(
            NSPredicate(format: "label MATCHES %@", #"Version [0-9.]+ \(build [0-9.]+\)"#)
        ).firstMatch
        XCTAssertTrue(version.waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Private connection"].exists)

        let links: [AccessibilityIdentifier] = [.aboutWebsite, .aboutPhoneSetup, .aboutSource, .aboutPrivacy]
        for identifier in links {
            let link = SignIn.element(in: app, identifier)
            for _ in 0..<4 where !link.isHittable {
                app.swipeUp()
            }
            XCTAssertTrue(link.isHittable, "Missing link: \(identifier.identifier)")
        }
    }
}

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
        assertAboutLinks(in: app)
    }

    func testConnectedSettingsShowPublicLinks() {
        let app = SignIn.launch()
        SignIn.element(in: app, .fleetConnection).tap()
        XCTAssertTrue(SignIn.element(in: app, .connectionDone).waitForExistence(timeout: 30))
        assertAboutLinks(in: app)
    }

    private func assertAboutLinks(in app: XCUIApplication) {
        for label in ["Phleet website", "Phone setup guide", "GitHub repository", "Privacy Policy"] {
            let link = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
            for _ in 0..<4 where !link.isHittable {
                app.swipeUp()
            }
            XCTAssertTrue(link.isHittable, "Missing link: \(label)")
        }
    }
}

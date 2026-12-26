import XCTest

final class ActivitySmokeTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    func testWorkingAgentsFilterBothModesAndLiveToolCanExpand() {
        let app = SignIn.launch(extraArguments: [LaunchArguments.scriptedActivity])
        let open = element(AccessibilityIdentifier.activityOpen.identifier, in: app)
        XCTAssertTrue(open.waitForExistence(timeout: 30))
        open.tap()

        let builder = app.buttons["activity.working.scripted-builder"]
        let planner = app.buttons["activity.working.scripted-planner"]
        XCTAssertTrue(builder.waitForExistence(timeout: 15))
        XCTAssertTrue(planner.exists)

        let plan = element("activity.card.2", in: app)
        let build = element("activity.card.1", in: app)
        XCTAssertTrue(plan.waitForExistence(timeout: 10))
        builder.tap()
        let filtered = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: plan)
        wait(for: [filtered], timeout: 10)
        XCTAssertTrue(build.waitForExistence(timeout: 10))
        XCTAssertTrue(planner.exists, "the strip is not filtered")
        builder.tap()
        XCTAssertTrue(plan.waitForExistence(timeout: 10))

        builder.tap()
        app.segmentedControls.buttons["Live stream"].tap()
        let tool = app.buttons["activity.stream.tool"].firstMatch
        XCTAssertTrue(tool.waitForExistence(timeout: 15))
        XCTAssertTrue(element("activity.stream.result", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(builder.exists)
        XCTAssertEqual(tool.value as? String, "Collapsed")
        tool.tap()
        XCTAssertEqual(tool.value as? String, "Expanded")
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}

import XCTest

final class MediaSmokeTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    func testReactionsAndAnimatedMediaOnTheReadersOwnMessage() {
        let app = openMedia()
        XCTAssertTrue(element("avatar.photo", in: app).waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["attachment.gif.image"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.buttons["attachment.gif.playback"].label, "Pause GIF")

        let picker = app.buttons["reaction.open"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10))

        // The reader's own message: no avatar, on the trailing side, with both buttons in one row.
        let entry = element("conversation.entry", in: app)
        XCTAssertFalse(entry.descendants(matching: .any)["avatar.initials"].exists)
        XCTAssertGreaterThan(element("conversation.messageBody", in: app).frame.minX, app.frame.midX)
        let reply = app.buttons["conversation.reply"].firstMatch
        XCTAssertTrue(reply.exists)
        XCTAssertEqual(picker.frame.midY, reply.frame.midY, accuracy: 2)
        XCTAssertGreaterThan(picker.frame.minX, app.frame.midX)

        picker.tap()
        let emoji = app.buttons["reaction.pick.👍"]
        XCTAssertTrue(emoji.waitForExistence(timeout: 10))
        emoji.tap()
        let chip = app.buttons["reaction.chip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(chip.frame.minX, app.frame.midX)
        chip.tap()
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: chip)
        wait(for: [gone], timeout: 10)
    }

    func testReducedMotionGIFStartsPausedAndCanPlay() {
        let app = openMedia(extra: [LaunchArguments.scriptedReduceMotion])
        XCTAssertTrue(app.buttons["attachment.gif.image"].waitForExistence(timeout: 15))
        let playback = app.buttons["attachment.gif.playback"]
        XCTAssertEqual(playback.label, "Play GIF")
        playback.tap()
        let playing = expectation(for: NSPredicate(format: "label == %@", "Pause GIF"), evaluatedWith: playback)
        wait(for: [playing], timeout: 10)
    }

    private func openMedia(extra: [String] = []) -> XCUIApplication {
        let app = SignIn.launch(extraArguments: [LaunchArguments.scriptedMedia] + extra)
        AppTabs.selectChat(in: app)
        let row = app.descendants(matching: .any)
            .matching(identifier: AccessibilityIdentifier.chatAgent.identifier)
            .matching(NSPredicate(format: "label CONTAINS %@", "Scripted builder"))
            .firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        return app
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}

import XCTest

/// Sign in, choose an agent, open its thread, send, and see a terminal — end to end, against the
/// in-app scripted backend.
///
/// The double is selected by a launch argument rather than a build gate, so this drives the app
/// exactly as built. No network, no secret, and every value it types is obviously synthetic.
final class ConversationSmokeTests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// An agent whose chat was turned off after the list was read says so in words, and offers
    /// to try again once it is turned back on, rather than spinning.
    func testAnAgentWhoseChatIsOffSaysWhereToTurnItOn() throws {
        let app = SignIn.launch()
        openThread(with: "Scripted quiet", in: app)

        let said = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Chat is off for this agent"))
            .firstMatch
        XCTAssertTrue(said.waitForExistence(timeout: 30), "chat being off was not said")
        XCTAssertTrue(
            element(in: app, .conversationRetry).exists,
            "nothing offers to try again once chat is turned back on"
        )

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Chat off"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testAgentProfileAndLogsStayOnTheConversationStack() {
        let app = launchAndOpenTheThread()
        let info = element(in: app, .conversationAgentInfo)
        let composer = element(in: app, .conversationComposer)
        let health = element(in: app, .agentDetailHealth)

        XCTAssertTrue(info.waitForExistence(timeout: 10))
        info.tap()
        XCTAssertTrue(health.waitForExistence(timeout: 10))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 10), "Back must return to this conversation")

        info.tap()
        let logs = element(in: app, .agentLogOpen)
        if !logs.isHittable { app.swipeUp() }
        XCTAssertTrue(logs.waitForExistence(timeout: 10))
        logs.tap()
        XCTAssertTrue(element(in: app, .agentLogLine).waitForExistence(timeout: 30))
        app.navigationBars.buttons.firstMatch.tap()

        let returnToChat = element(in: app, .agentDetailChat)
        if !returnToChat.isHittable { app.swipeDown() }
        XCTAssertTrue(returnToChat.waitForExistence(timeout: 10), "Back from Logs must return to the profile")
        returnToChat.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 10), "Chat must return to the conversation")

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element(in: app, .chatAgent).waitForExistence(timeout: 10), "No duplicate thread on the stack")
    }

    func testFleetProfileHandsOffToChatAndLeavesFleetAtItsList() {
        let app = SignIn.launch()
        let row = app.descendants(matching: .any)
            .matching(identifier: AccessibilityIdentifier.fleetAgent.identifier)
            .matching(NSPredicate(format: "label CONTAINS %@", "Scripted builder"))
            .firstMatch
        if !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()

        let openChat = element(in: app, .agentDetailChat)
        XCTAssertTrue(openChat.waitForExistence(timeout: 10))
        openChat.tap()
        XCTAssertTrue(element(in: app, .conversationComposer).waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars["Scripted builder"].exists)

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element(in: app, .chatAgent).waitForExistence(timeout: 10))
        AppTabs.selectFleet(in: app)
        XCTAssertTrue(element(in: app, .fleetAgent).waitForExistence(timeout: 10))
        XCTAssertFalse(element(in: app, .agentDetailHealth).exists, "Fleet must not retain the handed-off profile")
    }

    func testSignInOpenThreadSendAndSeeATerminal() throws {
        let app = launchAndOpenTheThread()

        let composer = element(in: app, .conversationComposer)
        composer.tap()
        composer.typeText("hello")

        element(in: app, .conversationSend).tap()

        let entry = element(in: app, .conversationEntry)
        XCTAssertTrue(entry.waitForExistence(timeout: 30), "the message never appeared")

        let reply = element(in: app, .conversationAgentReply)
        XCTAssertTrue(reply.waitForExistence(timeout: 30), "the terminal never rendered")

        // Each side of the thread keeps to its own side of the screen.
        XCTAssertGreaterThan(element(in: app, .conversationMessageBody).frame.minX, app.frame.midX)
        XCTAssertLessThan(element(in: app, .conversationReplyBody).frame.minX, app.frame.midX)

        // The scripted server takes images, so the picker is offered and nothing says otherwise.
        XCTAssertTrue(
            element(in: app, .conversationAttach).exists,
            "the composer offers no way to add an image"
        )
        XCTAssertFalse(
            element(in: app, .conversationMediaUnsupported).exists,
            "images were said to be off on a server that takes them"
        )
        // Nothing is running once the turn has its terminal, so there is nothing to stop.
        XCTAssertFalse(
            element(in: app, .conversationStop).exists,
            "a stop is offered with no turn running"
        )

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Thread"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testSharedLinkRendersACompactPreview() {
        let app = launchAndOpenTheThread()
        element(in: app, .conversationComposer).focusAndType("https://example.invalid/preview")
        element(in: app, .conversationSend).tap()

        let card = app.descendants(matching: .any).matching(identifier: "conversation.linkPreview").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30))
        XCTAssertTrue(card.label.contains("Scripted preview"))
        XCTAssertTrue(card.label.contains("Example"))
        XCTAssertTrue(card.label.contains("A compact card."))
    }

    /// The keyboard follows the person's last intent: up across a send they made with it up,
    /// gone on a tap outside, and **still** gone across a send they made with it down.
    ///
    /// That last case is the one worth having. Restoring focus unconditionally after a send
    /// would re-open a keyboard someone had just dismissed, which is the tap-outside fix
    /// undoing itself one tap later.
    func testARunningTurnCanBeStoppedAndTheStopLeavesNoMessageBehind() throws {
        // The scripted agent keeps this turn running until it is stopped.
        let app = launchAndOpenTheThread(extraArguments: [LaunchArguments.slowTurn])

        element(in: app, .conversationComposer).focusAndType("hello")
        element(in: app, .conversationSend).tap()

        let stop = element(in: app, .conversationStop)
        XCTAssertTrue(stop.waitForExistence(timeout: 30), "a running turn offered no stop")

        let running = XCTAttachment(screenshot: app.screenshot())
        running.name = "Turn running"
        running.lifetime = .keepAlways
        add(running)

        stop.tap()

        // The turn's own terminal is what ends it: the stop goes away and the turn says so.
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: stop)
        wait(for: [gone], timeout: 30)
        let canceled = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Canceled"))
            .firstMatch
        XCTAssertTrue(canceled.waitForExistence(timeout: 30), "the stopped turn never said so")

        // A stop is a submission of its own on the server. It must not show up as a message.
        XCTAssertFalse(
            element(in: app, .conversationMessageUnavailable).exists,
            "the stop appeared in the transcript as a message with no text"
        )
        XCTAssertEqual(
            app.descendants(matching: .any)
                .matching(identifier: AccessibilityIdentifier.conversationMessageBody.identifier)
                .count,
            1,
            "one message was sent, so one message is shown"
        )

        let stopped = XCTAttachment(screenshot: app.screenshot())
        stopped.name = "Turn stopped"
        stopped.lifetime = .keepAlways
        add(stopped)
    }

    func testTheKeyboardFollowsTheLastIntentAcrossASend() throws {
        let app = launchAndOpenTheThread()

        let composer = element(in: app, .conversationComposer)
        composer.tap()
        composer.typeText("hello")

        let keyboard = app.keyboards.element
        guard keyboard.waitForExistence(timeout: 5) else {
            // A simulator attached to the host's hardware keyboard shows no software keyboard,
            // so there is nothing to observe being dismissed. Skipped rather than failed: the
            // absence is the runner's configuration, not the app's behaviour.
            throw XCTSkip("no software keyboard on this simulator")
        }

        element(in: app, .conversationSend).tap()
        XCTAssertTrue(
            element(in: app, .conversationEntry).waitForExistence(timeout: 30),
            "the message never appeared"
        )
        XCTAssertTrue(
            keyboard.exists,
            "the keyboard went away on send, so a burst of messages costs a tap each"
        )

        // Fill the field *before* dismissing: `typeText` needs keyboard focus, so the draft for
        // the keyboard-down send has to be typed while the keyboard is still up.
        composer.tap()
        composer.typeText("again")

        // A coordinate rather than `.tap()` on the scroll view: the tap has to land somewhere
        // outside the composer, and that is true of the point whether or not the container
        // itself reports as hittable.
        tapOutsideTheComposer(in: app)
        wait(
            for: [keyboardGone(keyboard, "a tap outside the composer")],
            timeout: 10
        )

        // The draft survived the dismissal, so this sends with the keyboard down. Waiting on
        // "still absent" would fulfil instantly and prove nothing, so this waits for the send to
        // land — a real settling event — and only then asks whether the keyboard came back.
        let sent = entries(in: app).count
        element(in: app, .conversationSend).tap()
        let landed = expectation(
            for: NSPredicate(format: "count > %d", sent),
            evaluatedWith: entries(in: app)
        )
        landed.expectationDescription = "the second message reaches the transcript"
        wait(for: [landed], timeout: 30)

        XCTAssertFalse(
            keyboard.exists,
            "sending re-opened a keyboard the person had just dismissed"
        )
    }

    /// Scrolling dismisses the keyboard.
    ///
    /// Needs a transcript taller than the viewport, so the scripted backend is asked for a long
    /// reply — against a one-message thread there is nothing to scroll and the assertion would
    /// pass without exercising anything. `.interactively` dismisses on a drag *toward* the
    /// keyboard, so this is a real downward drag rather than a flick.
    func testScrollingDismissesTheKeyboard() throws {
        let app = launchAndOpenTheThread(extraArguments: [LaunchArguments.tallTranscript])

        let composer = element(in: app, .conversationComposer)
        composer.tap()
        composer.typeText("hello")

        let keyboard = app.keyboards.element
        guard keyboard.waitForExistence(timeout: 5) else {
            throw XCTSkip("no software keyboard on this simulator")
        }

        let transcript = element(in: app, .conversationTranscript)
        transcript
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
            .press(
                forDuration: 0.1,
                thenDragTo: keyboard.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)
                )
            )

        wait(for: [keyboardGone(keyboard, "a scroll")], timeout: 10)
    }

    /// The composer grew a line of copy. At the largest text size that line must not push the
    /// send button off the bottom of a real screen — which is a claim only a real viewport can
    /// settle, so it lives here rather than in the `ImageRenderer` suite.
    func testTheSendButtonStaysReachableAtAccessibilitySizes() throws {
        let app = launchAndOpenTheThread(
            extraArguments: [
                "-UIPreferredContentSizeCategoryName",
                "UICTContentSizeCategoryAccessibilityXXXL"
            ]
        )

        let send = element(in: app, .conversationSend)
        XCTAssertTrue(send.waitForExistence(timeout: 30), "the send button never appeared")
        XCTAssertTrue(
            send.isHittable,
            "the composer pushed the send button off the screen at the largest text size"
        )
        XCTAssertTrue(
            element(in: app, .conversationComposer).isHittable,
            "the composer field is not reachable at the largest text size"
        )
    }

    func testMessageFooterOffersDeleteWithConfirmation() {
        let app = launchAndOpenTheThread()
        let composer = element(in: app, .conversationComposer)
        composer.tap()
        composer.typeText("Keep this message")
        element(in: app, .conversationSend).tap()

        XCTAssertTrue(element(in: app, .conversationReplyBody).waitForExistence(timeout: 30))
        let menu = app.buttons.matching(identifier: "conversation.messageActions").firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        XCTAssertEqual(menu.label, "Message actions")
        XCTAssertFalse(app.buttons["conversation.deleteMessage"].exists)
        menu.tap()
        let delete = app.buttons.matching(identifier: "conversation.deleteMessage").firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["conversation.copyText"].exists)
        XCTAssertTrue(app.buttons["conversation.forwardMessage"].exists)
        delete.tap()
        let alert = app.alerts["Delete message?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(element(in: app, .conversationMessageBody).exists)
    }

    func testLocalDictationPreviewsCancelsAndFinishesIntoExistingDraft() {
        let app = SignIn.launch()
        element(in: app, .fleetConnection).tap()
        let local = app.buttons["On-device TinyASR"]
        XCTAssertTrue(local.waitForExistence(timeout: 15))
        local.tap()
        element(in: app, .connectionDone).tap()
        openThread(with: "Scripted builder", in: app)
        let composer = element(in: app, .conversationComposer)
        XCTAssertTrue(composer.waitForExistence(timeout: 30))
        composer.tap()
        composer.typeText("Existing")
        for cancel in [true, false] {
            let mic = element(in: app, .dictationMic)
            XCTAssertTrue(mic.waitForExistence(timeout: 10))
            mic.tap()
            let partial = element(in: app, .dictationPartial)
            let update = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'preview'"), object: partial)
            wait(for: [update], timeout: 15)
            XCTAssertEqual(element(in: app, .dictationCommitted).label, "Live")
            XCTAssertEqual(composer.value as? String, "Existing")
            element(in: app, cancel ? .dictationCancel : .dictationDone).tap()
            XCTAssertTrue(mic.waitForExistence(timeout: 10))
            XCTAssertEqual(composer.value as? String, cancel ? "Existing" : "Existing Live dictation")
        }
        XCTAssertFalse(element(in: app, .conversationMessageBody).exists)
    }

    /// A long press on a message body raises the system edit menu.
    ///
    /// That menu is the observable half of `.textSelection(.enabled)`: it is the selection's own
    /// menu, raised by the same press that places the handles. With the modifier gone the press
    /// selects nothing and no menu appears, which is what makes this fail on removal — unlike
    /// `TranscriptCopyTests`, which passed the whole time selection was absent because it
    /// asserts the copy path rather than the requirement.
    ///
    /// Both sides of the transcript are covered: the agent's reply from the seeded thread, and
    /// the person's own message after a send.
    func testAMessageBodyCanBeSelected() throws {
        // A short thread on purpose. On the seeded one every reply shares an identifier, so
        // `firstMatch` resolves to the *oldest* — which the scroll anchor has put off the top of
        // the screen, so the press cannot land and the test fails without ever reaching the
        // thing it is testing. Keeping selection independent of scroll position also keeps the
        // anchor probe attributable to a single test.
        let app = launchAndOpenTheThread()

        let composer = element(in: app, .conversationComposer)
        composer.tap()
        composer.typeText("a message of my own")
        element(in: app, .conversationSend).tap()

        let mine = element(in: app, .conversationMessageBody)
        XCTAssertTrue(mine.waitForExistence(timeout: 30), "the sent message never rendered")
        mine.press(forDuration: 1.2)
        XCTAssertTrue(
            selectionMenuAppeared(in: app),
            "a long press on the person's own message raised no selection menu"
        )
        dismissAnyMenu(in: app)

        let reply = element(in: app, .conversationReplyBody)
        XCTAssertTrue(reply.waitForExistence(timeout: 30), "no reply body to select")
        reply.press(forDuration: 1.2)
        XCTAssertTrue(
            selectionMenuAppeared(in: app),
            "a long press on an agent reply raised no selection menu"
        )
    }

    /// History as a fresh install reads it from a server that keeps the person's words: their
    /// message, selectable and exactly as typed; a reply whose question is older than the server
    /// keeps, under a plain statement that its text is unavailable; a message sent with no text;
    /// but no forward replay gap. Opened, reopened, and read again by a new process
    /// with nothing local — and on none of those visits is anything sent.
    ///
    /// Scripted, so this is the app reading synthetic events, not a check against a real server.
    func testRestoredHistoryShowsThePersonsOwnWordsAndSendsNothing() throws {
        var app = launchAndOpenTheThread(extraArguments: [LaunchArguments.restoredHistory])
        assertRestoredHistory(in: app, visit: "the first open")

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Restored history"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        let mine = restoredMessage(in: app)
        mine.press(forDuration: 1.2)
        XCTAssertTrue(
            selectionMenuAppeared(in: app),
            "a long press on a restored message raised no selection menu"
        )
        dismissAnyMenu(in: app)

        // Back to the list and into the same thread again.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        openThread(with: "Scripted builder", in: app)
        assertRestoredHistory(in: app, visit: "a reopen")

        // A new process: nothing on the phone, the same history from the server.
        app.terminate()
        app = launchAndOpenTheThread(extraArguments: [LaunchArguments.restoredHistory])
        assertRestoredHistory(in: app, visit: "a relaunch")
    }

    private func restoredMessage(in app: XCUIApplication) -> XCUIElement {
        element(in: app, .conversationMessageBody)
    }

    private func assertRestoredHistory(
        in app: XCUIApplication,
        visit: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let mine = restoredMessage(in: app)
        XCTAssertTrue(
            mine.waitForExistence(timeout: 30),
            "\(visit): the restored message never rendered",
            file: file,
            line: line
        )
        // Plain text, never Markdown: the asterisks are still there.
        for fragment in ["Restored message — ünïcødé 🧭", "with **literal** Markdown"] {
            XCTAssertTrue(
                mine.label.contains(fragment),
                "\(visit): the message reads \"\(mine.label)\", without \"\(fragment)\"",
                file: file,
                line: line
            )
        }
        XCTAssertEqual(
            app.descendants(matching: .any)
                .matching(identifier: AccessibilityIdentifier.conversationMessageBody.identifier)
                .count,
            1,
            "\(visit): the restored message is shown once",
            file: file,
            line: line
        )

        for reply in [
            "Restored reply to a message older than the server keeps.",
            "Restored reply one.",
            "Restored reply two."
        ] {
            XCTAssertTrue(
                app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", reply))
                    .firstMatch.exists,
                "\(visit): the reply \"\(reply)\" is missing",
                file: file,
                line: line
            )
        }

        let unavailable = element(in: app, .conversationMessageUnavailable)
        XCTAssertTrue(
            unavailable.exists,
            "\(visit): a reply with no question shows no reason",
            file: file,
            line: line
        )
        XCTAssertTrue(
            unavailable.label.contains("Message text unavailable"),
            "\(visit): the unavailable text is not said aloud",
            file: file,
            line: line
        )
        XCTAssertTrue(
            element(in: app, .conversationMessageEmpty).exists,
            "\(visit): a message sent with no text is not said as one",
            file: file,
            line: line
        )

        // A backwards page never carries a forward replay gap.
        XCTAssertFalse(element(in: app, .conversationReplayGap).exists, file: file, line: line)

        // The scripted backend answers every submission with this. Its absence is how a UI test
        // can see that reading history sent nothing.
        XCTAssertFalse(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Scripted reply."))
                .firstMatch.exists,
            "\(visit): reading history sent a message",
            file: file,
            line: line
        )
    }

    /// The edit menu a selection raises.
    ///
    /// Checked as a button as well as a menu item: both shapes have surfaced across releases,
    /// and a miss on the element type would read as "selection is broken" when it is not.
    private func selectionMenuAppeared(in app: XCUIApplication) -> Bool {
        if app.menuItems["Copy"].waitForExistence(timeout: 5) { return true }
        return app.buttons["Copy"].exists
    }

    /// A thread taller than the viewport opens on its newest entry.
    ///
    /// Asserted by naming *which* reply is on screen. "Something is visible" would pass at the
    /// top of the thread exactly as readily as at the bottom, which is the bug this covers.
    /// Removing `.defaultScrollAnchor(.bottom)` lands the view at the oldest entry and both
    /// halves invert.
    func testAThreadOpensAtItsNewestEntry() throws {
        let app = launchAndOpenTheThread(extraArguments: [LaunchArguments.tallTranscript])

        let newest = seededReply(29, in: app)
        XCTAssertTrue(newest.waitForExistence(timeout: 30), "the seeded thread never rendered")
        XCTAssertTrue(newest.isHittable, "the thread did not open at its newest entry")

        XCTAssertFalse(
            seededReply(1, in: app).isHittable,
            "the oldest entry is on screen, so the thread opened at the top"
        )

        // #10's "sending keeps the newest entry visible". It lives with the tall fixture rather
        // than in the selection test: on a short thread everything is visible and the assertion
        // would hold with no anchor at all. `waitForExistence` is not enough either — it passes
        // for an entry rendered far below the fold — so the reply that closes the turn has to be
        // hittable.
        let composer = element(in: app, .conversationComposer)
        composer.tap()
        composer.typeText("hello")
        element(in: app, .conversationSend).tap()

        let liveReply = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Scripted reply.")
        ).firstMatch
        guard liveReply.waitForExistence(timeout: 30) else {
            // This has failed intermittently, and the failure alone does not say which of two
            // different things went wrong: the reply was never produced, or it was produced below
            // the fold, where a lazy stack does not build it and so it "does not exist". The
            // element tree settles it — the transcript's entries and their frames are in it —
            // and printing it here puts the answer in the job log instead of in a result bundle.
            return XCTFail(
                "the reply never rendered. Sent messages on screen: "
                    + "\(entries(in: app).count). Element tree:\n\(app.debugDescription)"
            )
        }
        XCTAssertTrue(liveReply.isHittable, "sending did not keep the newest entry visible")
    }

    func testOlderHistoryAndIncomingReplyKeepTheReaderInHistory() throws {
        let app = launchAndOpenTheThread(extraArguments: [LaunchArguments.tallTranscript])
        let newest = seededReply(29, in: app)
        let boundary = seededReply(22, in: app)
        let older = seededReply(21, in: app)
        XCTAssertTrue(newest.waitForExistence(timeout: 30))
        XCTAssertTrue(newest.isHittable)
        XCTAssertFalse(older.exists)

        let transcript = element(in: app, .conversationTranscript)
        for _ in 0..<8 where !older.exists { transcript.swipeDown(velocity: .slow) }
        XCTAssertTrue(older.exists, "scrolling near the top should load the previous page")
        XCTAssertTrue(boundary.isHittable, "prepending history should keep the boundary visible")

        let composer = element(in: app, .conversationComposer)
        composer.tap()
        composer.typeText("reply while reading history")

        // Compare the same viewport before and after sending. The keyboard can cover the
        // history boundary without moving the transcript (as the failed CI recording showed).
        let keyboard = app.keyboards.element
        if keyboard.exists {
            tapOutsideTheComposer(in: app)
            wait(for: [keyboardGone(keyboard, "a transcript tap")], timeout: 10)
        }
        XCTAssertTrue(boundary.isHittable, "the history boundary should be visible before sending")
        element(in: app, .conversationSend).tap()
        let live = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Scripted reply.")
        ).firstMatch
        // The reply lands below the screen, where a lazy stack builds nothing, so there is no element
        // to wait for. What can be seen is that the reader is not taken to it.
        let pulled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true"), object: live
        )
        pulled.isInverted = true
        wait(for: [pulled], timeout: 5)
        XCTAssertTrue(boundary.isHittable, "the live turn must not pull the reader to the bottom")
        for _ in 0..<6 where !live.isHittable { transcript.swipeUp() }
        XCTAssertTrue(live.isHittable, "the live reply was appended to the tail")
    }

    func testSearchJumpsToOlderWindowAndReturnsToLatest() {
        let app = launchAndOpenTheThread(extraArguments: [LaunchArguments.tallTranscript])
        let latest = seededReply(29, in: app)
        XCTAssertTrue(latest.waitForExistence(timeout: 30))
        let target = seededReply(3, in: app)
        XCTAssertFalse(target.exists)
        app.buttons["conversation.search.open"].tap()
        let query = app.textFields["conversation.search.query"]
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        query.tap()
        query.typeText("Seeded reply 3 of")
        app.buttons["conversation.search.submit"].tap()
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        XCTAssertTrue(target.isHittable)
        app.buttons["conversation.search.latest"].tap()
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        XCTAssertTrue(latest.isHittable)
        XCTAssertFalse(target.exists)
    }

    private func seededReply(_ index: Int, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Seeded reply \(index) of 29")
        ).firstMatch
    }

    /// Taps a harmless spot to close an open edit menu before the next interaction.
    private func dismissAnyMenu(in app: XCUIApplication) {
        guard app.menuItems.firstMatch.exists else { return }
        tapOutsideTheComposer(in: app)
    }

    private func entries(in app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any)
            .matching(identifier: AccessibilityIdentifier.conversationEntry.identifier)
    }

    private func tapOutsideTheComposer(in app: XCUIApplication) {
        element(in: app, .conversationTranscript)
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
            .tap()
    }

    // `expectation(for:evaluatedWith:)` is declared as returning `XCTestExpectation`, whatever it
    // hands back at runtime, so that is what this returns. `wait(for:timeout:)` takes those.
    private func keyboardGone(
        _ keyboard: XCUIElement,
        _ after: String
    ) -> XCTestExpectation {
        let gone = expectation(
            for: NSPredicate(format: "exists == false"),
            evaluatedWith: keyboard
        )
        gone.expectationDescription = "the keyboard leaves on \(after)"
        return gone
    }

    /// Signed in through to an open thread with the scripted builder. Shared so each test
    /// asserts its own behaviour rather than repeating the journey.
    private func launchAndOpenTheThread(
        extraArguments: [String] = []
    ) -> XCUIApplication {
        let app = SignIn.launch(extraArguments: extraArguments)
        openThread(with: "Scripted builder", in: app)

        let composer = element(in: app, .conversationComposer)
        XCTAssertTrue(composer.waitForExistence(timeout: 30), "the composer never appeared")
        return app
    }

    /// The Chat tab lists the agents chat is on for; choosing one opens its thread.
    private func openThread(with agent: String, in app: XCUIApplication) {
        AppTabs.selectChat(in: app)

        let row = app.descendants(matching: .any)
            .matching(identifier: AccessibilityIdentifier.chatAgent.identifier)
            .matching(NSPredicate(format: "label CONTAINS %@", agent))
            .firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30), "\(agent) is not on the chat list")
        row.tap()
    }

    private func element(
        in app: XCUIApplication,
        _ identifier: AccessibilityIdentifier
    ) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(identifier: identifier.identifier)
            .firstMatch
    }
}

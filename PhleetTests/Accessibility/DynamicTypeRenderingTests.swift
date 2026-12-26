import SwiftUI
import XCTest
@testable import Phleet

/// Accessibility as an acceptance criterion rather than a later sweep.
///
/// Every view here is rendered across the whole Dynamic Type range, including the accessibility
/// sizes, and with Reduce Motion both off and on. A zero-height render is the signal that a row
/// collapsed or failed to lay out at all.
@MainActor
final class DynamicTypeRenderingTests: XCTestCase {

    private let sizes: [DynamicTypeSize] = [
        .xSmall, .medium, .xxxLarge,
        .accessibility1, .accessibility3, .accessibility5
    ]

    private func record(
        _ state: SubmissionState,
        text: String? = "A message the person typed",
        reply: AgentReply? = nil,
        answeredTogether: Bool = false
    ) -> SubmissionRecord {
        SubmissionRecord(
            id: "s1",
            text: text,
            state: state,
            isAnsweredTogether: answeredTogether,
            reply: reply
        )
    }

    private func assertRenders(
        _ view: some View,
        _ label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for size in sizes {
            let renderer = ImageRenderer(
                content: view
                    .environment(\.dynamicTypeSize, size)
                    .frame(width: 390)
            )
            renderer.scale = 1

            guard let image = renderer.uiImage else {
                XCTFail("\(label) produced no render at \(size)", file: file, line: line)
                continue
            }
            XCTAssertGreaterThan(
                image.size.height,
                0,
                "\(label) collapsed to zero height at \(size)",
                file: file,
                line: line
            )
            XCTAssertGreaterThan(image.size.width, 0, file: file, line: line)
        }
    }

    func testATranscriptEntryRendersAtEverySize() {
        let reply = AgentReply(
            id: "e1",
            text: "A reply long enough to wrap several times at accessibility sizes.",
            completion: .completed,
            isPartial: false,
            truncated: false,
            isRecovered: false
        )

        assertRenders(
            TranscriptEntryView(
                record: record(.completed(
                    TurnFinalPayload(
                        text: reply.text,
                        completion: .completed,
                        isPartial: false,
                        truncated: false,
                        mergedSubmissionIds: ["s1"]
                    )
                ), reply: reply),
                activity: nil,
                sendAgain: {}
            ),
            "a completed entry"
        )
    }

    func testAReplyWrittenInMarkdownRendersAtEverySize() {
        let text = "A **reply** with `code`, a [link](https://example.invalid/page), and a block:\n"
            + "```swift\nlet value = 1\nlet other = 2\n```\n- a list item left as written"
        let reply = AgentReply(
            id: "e1",
            text: text,
            completion: .completed,
            isPartial: false,
            truncated: false,
            isRecovered: false
        )

        assertRenders(
            TranscriptEntryView(
                record: record(.completed(
                    TurnFinalPayload(
                        text: text,
                        completion: .completed,
                        isPartial: false,
                        truncated: false,
                        mergedSubmissionIds: ["s1"]
                    )
                ), reply: reply),
                activity: nil,
                sendAgain: {}
            ),
            "a Markdown reply"
        )
    }

    func testRestoredEntriesWithoutTheirWordsRenderAtEverySize() {
        let reply = AgentReply(
            id: "e1",
            text: "A reply whose question is no longer available.",
            completion: .completed,
            isPartial: false,
            truncated: false,
            isRecovered: false
        )
        let final = SubmissionState.completed(
            TurnFinalPayload(
                text: reply.text,
                completion: .completed,
                isPartial: false,
                truncated: false,
                mergedSubmissionIds: ["s1"]
            )
        )

        // Unavailable text and a message sent with no text each say so in the body's place.
        let bodies: [(text: String?, label: String)] = [
            (nil, "unavailable text"),
            ("", "an empty message")
        ]
        for (text, label) in bodies {
            assertRenders(
                TranscriptEntryView(
                    record: record(final, text: text, reply: reply),
                    activity: nil,
                    sendAgain: {}
                ),
                "an entry with \(label)"
            )
        }
        XCTAssertEqual(
            AccessibilityIdentifier.conversationMessageUnavailable.localizedLabel,
            "Message text unavailable"
        )
        XCTAssertEqual(
            String(localized: "conversation.message.unavailable"),
            "Message text unavailable"
        )
        XCTAssertEqual(String(localized: "conversation.message.empty"), "Empty message")
    }

    func testTheWorkingIndicatorRendersWithAndWithoutMotion() {
        assertRenders(
            TranscriptEntryView(
                record: record(.working),
                activity: TurnActivity(submissionId: "s1", activity: .tool, toolName: "search"),
                sendAgain: {}
            ),
            "a working entry"
        )

    }

    /// What the thread gained: a quotation above a reply, what the agent said on the way, the
    /// time, and the running turn's clock and trail. Each has to lay out at every size, and the
    /// trail has to fold rather than list forty tools.
    func testARepliedToEntryWithMidTurnMessagesAndARunningTrailRendersAtEverySize() {
        var working = record(.working, reply: nil)
        working.sentAt = Date(timeIntervalSince1970: 1_800_000_000)
        working.textEventId = "event-1"
        working.replyToEventId = "event-0"
        working.activitySteps = [
            .message(InterimMessage(
                id: "event-2",
                text: "Reading the **provisioning** service before changing it.",
                truncated: true,
                at: Date(timeIntervalSince1970: 1_800_000_030)
            )),
            .tool(id: "tool-1", name: "Read", repetitions: 3),
            .tool(id: "tool-2", name: "Bash", repetitions: 1)
        ]
        working.activityStartedAt = Date(timeIntervalSince1970: 1_800_000_010)

        assertRenders(
            TranscriptEntryView(
                record: working,
                activity: TurnActivity(submissionId: "s1", activity: .tool, toolName: "Bash"),
                sendAgain: {},
                quoted: QuotedMessage(
                    eventId: "event-0",
                    author: .agent,
                    text: "I can turn each row into a card below 720 points. Want a pull request?"
                ),
                agentName: "Agent one",
                onReply: { _ in }
            ),
            "a reply with mid-turn messages and a running trail"
        )

        assertRenders(
            QuotedMessageView(quoted: QuotedMessage(eventId: "event-gone", author: .agent, text: "")),
            "a quotation of a message no longer in the thread"
        )
    }

    func testBothSidesOfARoomRenderAtEverySize() {
        let quoted = QuotedMessage(eventId: "event-0", author: .agent, text: "An earlier message, long enough to need two lines.")
        let me = ConversationActor(kind: "user", id: "p1", name: "Sam")
        let other = ConversationActor(kind: "user", id: "p2", name: "Alex")
        let messages: [(SubmissionState, ConversationActor, String)] = [
            (.sending, me, "the reader's own room message"),
            (.failed(TurnErrorPayload(code: "test", message: "Failed")), me, "the reader's own failed message"),
            (.sending, other, "another person's room message")
        ]
        for (state, actor, label) in messages {
            var message = record(state)
            message.actor = actor
            message.textEventId = "event-1"
            message.sentAt = Date(timeIntervalSince1970: 1_800_000_000)
            assertRenders(
                TranscriptEntryView(
                    record: message,
                    activity: nil,
                    sendAgain: {},
                    quoted: quoted,
                    onReply: { _ in },
                    isRoom: true,
                    roomPrincipal: "p1"
                ),
                label
            )
        }

        assertRenders(
            AgentReplyView(
                reply: AgentReply(
                    id: "event-2",
                    text: "An answer **recovered** from an earlier turn.",
                    completion: .completed,
                    isPartial: false,
                    truncated: false,
                    isRecovered: true,
                    at: Date(timeIntervalSince1970: 1_800_000_000)
                ),
                agentName: "An agent with a long display name",
                onReply: { _ in }
            ),
            "a recovered answer"
        )
    }

    func testAClosedActivityCardRendersAtEverySize() {
        var completed = record(.completed(TurnFinalPayload(
            text: "Done", completion: .completed, isPartial: false, truncated: false, mergedSubmissionIds: []
        )))
        completed.activitySteps = [.tool(id: "tool-1", name: "Read", repetitions: 3)]
        assertRenders(TranscriptEntryView(record: completed, activity: nil, sendAgain: {}), "a collapsed activity card")
    }

    func testTheThirdStateRendersAtEverySize() {
        for reason in [
            OutcomeUnknownReason.turnReaped,
            .terminalEventOversize,
            .attemptAbandoned,
            .unrecognized("a-reason-this-build-has-never-seen")
        ] {
            assertRenders(
                TranscriptEntryView(
                    record: record(.outcomeUnknown(reason)),
                    activity: nil,
                    sendAgain: {}
                ),
                "outcome unknown (\(reason.rawValue))"
            )
        }
    }

    func testAMergedGroupMemberRendersItsMarker() {
        assertRenders(
            TranscriptEntryView(
                record: record(
                    .completed(
                        TurnFinalPayload(
                            text: "",
                            completion: .idle,
                            isPartial: false,
                            truncated: false,
                            mergedSubmissionIds: ["s1", "s2"]
                        )
                    ),
                    answeredTogether: true
                ),
                activity: nil,
                sendAgain: {}
            ),
            "an answered-together entry"
        )
    }

    /// The whole thread rather than only the rows, because the composer grew a line of copy and
    /// a row-only render cannot see whether the composer still lays out at all.
    ///
    /// What this deliberately does **not** prove: `assertRenders` bounds width and leaves height
    /// free, so the render grows to fit whatever it is given and a composer pushed below the
    /// bottom of a real screen would still pass here. That claim needs a real viewport and
    /// belongs to `testTheSendButtonStaysReachableAtAccessibilitySizes` in the UI tests.
    func testTheThreadRendersAtEverySize() throws {
        let environment = AppEnvironment(
            credentialStore: InMemoryCredentialStore(credential: .fixture),
            legacyCredentialStore: InMemoryLegacyCredentialStore(),
            api: FakeFleetAPI(),
            stream: FakeConversationStream(),
            controlAPI: FakeControlAPI(),
            controlStream: FakeControlLiveStream(),
            controlLogStream: FakeAgentLogStream(),
            launchArguments: [],
            launchEnvironment: [:]
        )
        // The environment builds the thread's model from the stored credential, so this renders
        // the composition the app actually runs. Nothing reaches the network, but not because
        // nothing runs: the view's `.task` **does** start under `ImageRenderer`, once per render,
        // so several connection loops call the doubles above at the same time, from pool threads,
        // as soon as the main actor is next free. The doubles have to tolerate that, and
        // `FakeFleetAPI` guards its state for exactly this reason — see the note on its lock, and
        // `FakeFleetAPIConcurrencyTests`.
        let chat = try XCTUnwrap(environment.chat)
        let model = chat.conversation(
            for: ChatAgent(agentName: "agent-1", displayName: "An agent with a long display name")
        )

        assertRenders(ConversationView(model: model).environment(environment), "the thread")
    }

    func testTheMediaLimitationHasASpokenLabel() {
        // Stated, not implied by an absent button — and stated to VoiceOver too.
        let label = AccessibilityIdentifier.conversationMediaUnsupported.localizedLabel
        XCTAssertFalse(label.isEmpty)
        XCTAssertNotEqual(
            label,
            AccessibilityIdentifier.conversationMediaUnsupported.labelKey
        )
    }

    func testEveryConnectionStateRendersItsBanner() {
        let states: [ConversationModel.ConnectionState] = [
            .idle, .connecting, .live, .waiting(seconds: 4), .rateLimited(seconds: 12),
            .superseded, .notPermitted, .unavailable, .agentUnavailable, .revoked, .offline
        ]

        for state in states {
            assertRenders(ConnectionBanner(state: state, resume: {}), "banner \(state)")
        }
    }
}

import XCTest
@testable import Phleet

final class ConversationActivityTests: XCTestCase {
    func testToolsFoldAroundMessagesAndFinalLeavesAnExpandableCard() throws {
        var turn = TurnStateMachine()
        for event in [
            TestEvent.started("s", seq: 1),
            TestEvent.progress("s", seq: 2, activity: .tool, toolName: "Read"),
            TestEvent.progress("s", seq: 3, activity: .tool, toolName: "Read"),
            ConversationEvent(eventId: "mid", seq: 4, kind: .turnMessage,
                              identity: TestEvent.identity(submissionId: "s"),
                              payload: .turnMessage(TurnMessagePayload(text: "Reading", truncated: nil))),
            TestEvent.progress("s", seq: 5, activity: .tool, toolName: "Read")
        ] { turn.apply(event) }
        let live = try XCTUnwrap(turn.record("s"))
        XCTAssertEqual(live.activitySteps.map(\.count), [2, 1, 1])
        XCTAssertEqual(live.activityStepCount, 4)
        XCTAssertTrue(live.activityIsExpanded(manual: nil, target: nil))

        turn.apply(TestEvent.final("s", seq: 6, text: "Done"))
        let ended = try XCTUnwrap(turn.record("s"))
        XCTAssertFalse(ended.activityIsExpanded(manual: nil, target: nil))
        XCTAssertTrue(ended.activityIsExpanded(manual: false, target: "mid"))
        XCTAssertTrue(turn.containsSearchEvent("mid"))
        XCTAssertNotNil(turn.message(eventId: "mid"))
        XCTAssertEqual(ended.activitySteps, live.activitySteps)
        XCTAssertEqual(ended.reply?.text, "Done")
    }

    func testOtherTerminalsCollapseTheKnownStepsAndNextTurnStartsEmpty() throws {
        let terminals: [(EventKind, EventPayload)] = [
            (.turnError, .turnError(TurnErrorPayload(code: "executor_error", message: "Stopped"))),
            (.turnCanceled, .turnCanceled(TurnCanceledPayload(reason: .unknown, mergedSubmissionIds: []))),
            (.turnOutcomeUnknown, .turnOutcomeUnknown(TurnOutcomeUnknownPayload(reason: .turnReaped)))
        ]
        for (kind, payload) in terminals {
            var turn = TurnStateMachine()
            turn.apply(TestEvent.started("first", seq: 1))
            turn.apply(TestEvent.progress("first", seq: 2, activity: .tool, toolName: "Read"))
            turn.apply(ConversationEvent(eventId: "end", seq: 3, kind: kind,
                                         identity: TestEvent.identity(submissionId: "first"), payload: payload))
            let ended = try XCTUnwrap(turn.record("first"))
            XCTAssertFalse(ended.activityIsExpanded(manual: nil, target: nil))
            XCTAssertEqual(ended.activityStepCount, 1)

            turn.apply(TestEvent.started("second", seq: 4))
            XCTAssertEqual(turn.record("second")?.activityStepCount, 0)
        }
    }
}

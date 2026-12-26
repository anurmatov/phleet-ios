import XCTest
@testable import Phleet

final class RoomTurnTests: XCTestCase {
    func testConcurrentTurnsKeepIndependentActivityAndAgentNames() {
        var machine = TurnStateMachine()
        let first = ConversationActor(kind: "agent", id: "agent-1", name: "First")
        let second = ConversationActor(kind: "agent", id: "agent-2", name: "Second")
        for (seq, actor, submission) in [(1, first, "s1"), (2, second, "s2")] {
            _ = machine.apply(ConversationEvent(
                eventId: "start-\(seq)", seq: seq, kind: .turnStarted,
                identity: EventIdentity(submissionId: submission),
                payload: .turnStarted(TurnStartedPayload()), actor: actor
            ))
            _ = machine.apply(ConversationEvent(
                eventId: "tool-\(seq)", seq: seq + 2, kind: .turnProgress,
                identity: EventIdentity(submissionId: submission),
                payload: .turnProgress(TurnProgressPayload(activity: .tool, toolName: "tool-\(seq)")),
                actor: actor
            ))
        }

        XCTAssertEqual(machine.record("s1")?.actor, first)
        XCTAssertEqual(machine.record("s2")?.actor, second)
        XCTAssertEqual(machine.record("s1")?.roomActivity?.toolName, "tool-1")
        XCTAssertEqual(machine.record("s2")?.roomActivity?.toolName, "tool-2")
        XCTAssertEqual(machine.record("s1")?.state, .working)
        XCTAssertEqual(machine.record("s2")?.state, .working)

        _ = machine.apply(ConversationEvent(
            eventId: "terminal-1", seq: 5, kind: .turnError,
            identity: EventIdentity(submissionId: "s1"),
            payload: .turnError(TurnErrorPayload(code: "test", message: "Failed")), actor: first
        ))
        XCTAssertNil(machine.record("s1")?.roomActivity)
        XCTAssertEqual(machine.record("s2")?.state, .working)
        XCTAssertEqual(machine.record("s2")?.roomActivity?.toolName, "tool-2")
    }

    func testMentionIsScopedAndDoesNotReplaceEarlierText() {
        let mention = RoomMention("Ask @agent-1 and @AG", agents: ["agent-1", "agent-2", "other"])
        XCTAssertEqual(mention?.matches, ["agent-1", "agent-2"])
        XCTAssertEqual(mention?.replacing(with: "agent-2"), "Ask @agent-1 and @agent-2 ")
        XCTAssertNil(RoomMention("mail@ag", agents: ["agent-1"]))
        XCTAssertNil(RoomMention("@ag done", agents: ["agent-1"]))
    }
}

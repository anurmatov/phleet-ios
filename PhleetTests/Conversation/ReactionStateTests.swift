import XCTest
@testable import Phleet

final class ReactionStateTests: XCTestCase {
    private let actor = ConversationActor(kind: "user", id: "person-1", name: "Reader")
    private let message = ConversationEvent(eventId: "message", seq: 1, kind: .submissionText)

    func testOlderSnapshotCannotUndoNewerAddOrRemove() {
        var state = ReactionState()
        state.apply(update("👍", .add), seq: 12)
        state.apply(update("❤️", .remove), seq: 13)
        state.apply(page(through: 10, reactions: [MessageReaction(emoji: "❤️", actors: [actor])]))
        XCTAssertEqual(state.reactions(for: "message").map(\.emoji), ["👍"])
    }

    func testAuthoritativeEmptySnapshotClearsAndStaleCatchUpDeltaIsIgnored() {
        var state = ReactionState()
        state.apply(update("👍", .add), seq: 2)
        XCTAssertEqual(state.reactions(for: "message").count, 1)
        state.apply(page(through: 8, reactions: nil))
        let stale = ConversationEvent(eventId: "delta", seq: 7, kind: .reactionUpdated,
                                      reactionUpdate: update("👍", .add))
        state.apply(CatchUpResponse(events: [stale], nextAfterSeq: 7, hasMore: false))
        state.apply(page(through: 4, reactions: [MessageReaction(emoji: "👍", actors: [actor])]))
        XCTAssertTrue(state.reactions(for: "message").isEmpty)
    }

    func testWireDeltaAndSilentFinal() throws {
        let delta = try ConversationEvent.decode(from: Data("""
        {"eventId":"delta","seq":3,"kind":"reaction.updated","payload":
          {"targetEventId":"message","emoji":"👍","action":"add","actor":{"kind":"user","id":"person-1","name":"Reader"}}}
        """.utf8))
        XCTAssertEqual(delta.kind, .reactionUpdated)
        XCTAssertEqual(delta.reactionUpdate, update("👍", .add))
        let final = try ConversationEvent.decode(from: Data("""
        {"eventId":"done","seq":4,"kind":"turn.final","identity":{"submissionId":"s1"},
         "payload":{"text":"","completion":"completed","reactionOnly":true,"mergedSubmissionIds":["s1"]}}
        """.utf8))
        var transcript = TurnStateMachine()
        transcript.registerLocalSubmission(id: "s1", text: "Hi")
        transcript.apply(ConversationEvent(eventId: "start", seq: 2, kind: .turnStarted,
                                           identity: EventIdentity(submissionId: "s1"), payload: .turnStarted(TurnStartedPayload())))
        XCTAssertTrue(transcript.hasRunningTurn)
        XCTAssertTrue(transcript.apply(final))
        XCTAssertFalse(transcript.hasRunningTurn)
        XCTAssertNil(transcript.record("s1")?.reply)
        XCTAssertTrue(transcript.pendingAnnouncements.isEmpty)
    }

    private func page(through seq: Int, reactions: [MessageReaction]?) -> CatchUpResponse {
        CatchUpResponse(events: [message], nextAfterSeq: 1, hasMore: false,
                        reactions: reactions.map { ["message": $0] } ?? [:], reactionsAsOfSeq: seq)
    }

    private func update(_ emoji: String, _ action: ReactionUpdate.Action) -> ReactionUpdate {
        ReactionUpdate(targetEventId: "message", emoji: emoji, action: action, actor: actor)
    }
}

import XCTest
@testable import Phleet

final class RoomWireTests: XCTestCase {
    func testRoomAndLegacyDirectSummariesShareList() throws {
        let data = Data("""
        {"protocol":"fleet.conversation.v1","conversations":[
          {"conversationId":"room-1","kind":"room","title":"Planning","agents":["agent-1","agent-2"],
           "members":["person-1","person-2"],"muted":true,"nextSeq":21,"retainedFloorSeq":10},
          {"conversationId":"thread-1","agent":"agent-1","externalRef":"main","nextSeq":4},
          {"conversationId":"thread-2","kind":"direct","agent":"agent-2","externalRef":"main","nextSeq":3}
        ]}
        """.utf8)
        let rows = try JSONDecoder().decode(ConversationListResponse.self, from: data).conversations
        XCTAssertEqual(rows.map(\.seenKey), ["room:room-1", "agent-1", "agent-2"])
        XCTAssertEqual(rows.map(\.isRoom), [true, false, false])
        XCTAssertEqual(rows.first?.title, "Planning")
        XCTAssertEqual(rows.first?.members, ["person-1", "person-2"])
        XCTAssertEqual(rows.first?.agents, ["agent-1", "agent-2"])
        XCTAssertEqual(rows.first?.retainedFloorSeq, 10)
        XCTAssertEqual(rows.first?.muted, true)
    }

    func testActorIsOptionalOnEventsAndSearchMatches() throws {
        let room = try ConversationEvent.decode(from: Data("""
        {"eventId":"message","seq":1,"kind":"submission.text","actor":{"kind":"user","id":"p1","name":"Sam"},
         "payload":{"text":"Hi"}}
        """.utf8))
        XCTAssertEqual(room.actor, ConversationActor(kind: "user", id: "p1", name: "Sam"))
        XCTAssertEqual(room.actor?.senderLabel(for: "p2"), "Sam")
        XCTAssertNotEqual(room.actor?.senderLabel(for: "p1"), "Sam")
        let direct = try ConversationEvent.decode(from: Data(
            #"{"eventId":"direct","seq":1,"kind":"submission.text","payload":{"text":"Hi"}}"#.utf8
        ))
        XCTAssertNil(direct.actor)
        let match = try JSONDecoder().decode(ConversationSearchMatch.self, from: Data("""
        {"eventId":"reply","seq":4,"kind":"turn.final","snippet":"Hi","actor":{"kind":"agent","id":"a","name":"Agent A"}}
        """.utf8))
        XCTAssertEqual(match.actor?.name, "Agent A")
    }

    func testRoomWritesAndTargetedCancelEncoding() throws {
        let room = try fields(RoomBody(title: "Planning", memberIds: ["p1"], agentNames: ["agent-1"]))
        XCTAssertEqual(room["protocol"] as? String, ProtocolVersion.current)
        XCTAssertEqual(room["title"] as? String, "Planning")
        XCTAssertEqual(room["memberIds"] as? [String], ["p1"])
        XCTAssertEqual(room["agentNames"] as? [String], ["agent-1"])
        let mute = try fields(MuteRoomBody(muted: false))
        XCTAssertEqual(mute["protocol"] as? String, ProtocolVersion.current)
        XCTAssertEqual(mute["muted"] as? Bool, false)
        let stop = try fields(CancelBody(scope: .current, agent: "agent-2", targetSubmissionId: "turn-2"))
        XCTAssertEqual(stop["scope"] as? String, "current")
        XCTAssertEqual(stop["agent"] as? String, "agent-2")
        XCTAssertEqual(stop["targetSubmissionId"] as? String, "turn-2")
        let direct = try fields(CancelBody(scope: .current))
        XCTAssertNil(direct["agent"])
        XCTAssertNil(direct["targetSubmissionId"])
    }

    func testTitleOnlyPatchOmitsListsEvenWhenDirectoryChanged() throws {
        let original = ConversationSummary(
            conversationId: "room-1", agent: "", externalRef: "", nextSeq: 1,
            kind: "room", title: "Planning", agents: ["agent-1"], members: ["owner", "person-1"]
        )
        let body = RoomBody(title: "New title", memberIds: ["owner"], agentNames: [])
        let patch = try fields(body.omittingUnchanged(
            from: original, selectedMembers: ["owner", "person-1"], selectedAgents: ["agent-1"]
        ))
        XCTAssertEqual(Set(patch.keys), ["protocol", "title"])
        XCTAssertEqual(patch["title"] as? String, "New title")
    }

    func testParticipantPatchOmitsUntouchedTitleAndKeepsExplicitEmptyAgents() throws {
        let original = ConversationSummary(
            conversationId: "room-1", agent: "", externalRef: "", nextSeq: 1,
            kind: "room", title: "Planning", agents: ["agent-1"], members: ["owner"]
        )
        let body = RoomBody(title: "Planning", memberIds: ["owner"], agentNames: [])
        let patch = try fields(body.omittingUnchanged(
            from: original, selectedMembers: ["owner"], selectedAgents: []
        ))
        XCTAssertEqual(Set(patch.keys), ["protocol", "agentNames"])
        XCTAssertEqual(patch["agentNames"] as? [String], [])
    }

    func testRoomPushRoutesByConversationIDAndHasChatFallback() {
        XCTAssertEqual(PushDestination.destination(in: [
            "phleet": ["kind": "room", "conversationId": "room-1"]
        ]), .room(conversationId: "room-1"))
        XCTAssertEqual(PushDestination.destination(in: [
            "phleet": ["kind": "room", "target": ["conversationId": "room-1"]] as [String: Any]
        ]), .room(conversationId: "room-1"))
        XCTAssertEqual(PushDestination.destination(in: ["phleet": ["kind": "room"]]), .chat)
    }

    private func fields<T: Encodable>(_ value: T) throws -> [String: Any] {
        let bytes = try JSONEncoder().encode(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }
}

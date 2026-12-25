import XCTest
@testable import Phleet

/// The chat list beyond names: when a thread was last active, and whether it has moved on since
/// this phone last showed it.
@MainActor
final class ChatListTests: XCTestCase {

    private let builder = ChatAgent(agentName: "builder", displayName: "Builder")
    private let reviewer = ChatAgent(agentName: "reviewer", displayName: "Reviewer")

    private func makeModel(
        chat: FakeFleetAPI,
        preferences: PreferenceStore = InMemoryPreferenceStore(),
        agents: [ChatAgent]? = nil,
        onSeenPositionsChanged: @escaping ([String: Int]) -> Void = { _ in },
        stream: FakeConversationStream = FakeConversationStream()
    ) -> ChatModel {
        let control = FakeControlAPI()
        control.chatAgentsResult = .success(
            ChatAgentList(available: true, agents: agents ?? [builder, reviewer])
        )
        let store = InMemoryCredentialStore(credential: .fixture)
        let tokens = AccessTokenHolder(credentialStore: store, clock: TestClock()) { _ in
            MintTokenResponse(accessToken: "access-token-1", expiresInSeconds: 900)
        }
        return ChatModel(
            api: control,
            connection: .unsignedFixture,
            chatAPI: chat,
            tokens: tokens,
            preferences: preferences,
            onSeenPositionsChanged: onSeenPositionsChanged
        ) { agent, limits in
            ConversationModel(
                api: chat,
                stream: stream,
                tokens: tokens,
                origin: ControlConnection.unsignedFixture.origin,
                agent: agent,
                clientInstanceId: "instance-1",
                limits: limits
            )
        }
    }

    private func threads(_ summaries: [ConversationSummary]) -> FakeFleetAPI {
        let chat = FakeFleetAPI()
        chat.conversationsResults = [
            .success(ConversationListResponse(
                conversations: summaries,
                protocolVersion: ProtocolVersion.current
            ))
        ]
        return chat
    }

    func testAgentsAreOrderedByActivityThenCaseInsensitiveNameAndAgentID() async {
        let alpha = ChatAgent(agentName: "a-agent", displayName: "TEAM")
        let zeta = ChatAgent(agentName: "z-agent", displayName: "team")
        let writer = ChatAgent(agentName: "writer", displayName: "Author")
        let planner = ChatAgent(agentName: "planner", displayName: "Planner")
        let chat = threads([
            summary(builder, time: 100),
            summary(reviewer, time: 200),
            summary(zeta, time: 100),
            summary(alpha, time: 100),
            summary(writer, time: nil),
        ])
        let model = makeModel(chat: chat, agents: [zeta, planner, writer, builder, alpha, reviewer])

        await model.load()

        XCTAssertEqual(model.orderedAgents.map(\.agentName),
                       ["reviewer", "builder", "a-agent", "z-agent", "writer", "planner"])
    }

    func testLiveReplyPromotesAnAgentAndOlderSnapshotsDoNotMoveItBack() async throws {
        let older = summary(builder, time: 100)
        let recent = summary(reviewer, time: 200)
        let chat = threads([older, recent])
        let liveReply = ConversationEvent(
            eventId: "reply-1", seq: 41, kind: .turnFinal,
            identity: TestEvent.identity(submissionId: "s1"),
            payload: .turnFinal(TurnFinalPayload(text: "Done", completion: .completed, isPartial: false,
                                                 truncated: false, mergedSubmissionIds: ["s1"])),
            emittedAt: "2026-11-12T10:00:00Z"
        )
        let stream = FakeConversationStream(scripts: [[
            .hello(FakeConversationStream.hello()),
            .event(liveReply),
            .closed(code: 4409, reason: nil),
        ]])
        let model = makeModel(chat: chat, stream: stream)
        await model.load()
        XCTAssertEqual(model.orderedAgents, [reviewer, builder])
        let conversation = model.conversation(for: builder)

        await conversation.runOnce()
        let replyTime = try XCTUnwrap(liveReply.emittedDate)
        XCTAssertEqual(model.lastActivity(builder), replyTime)
        XCTAssertEqual(model.orderedAgents, [builder, reviewer])

        // A newer REST snapshot can advance the time, but a stale or missing timestamp cannot.
        let newer = replyTime.addingTimeInterval(60)
        for snapshot in [summary(builder, time: newer.timeIntervalSince1970), older, summary(builder, time: nil)] {
            chat.conversationsResults = [.success(.init(conversations: [snapshot, recent],
                                                        protocolVersion: ProtocolVersion.current))]
            await model.load()
            XCTAssertEqual(model.lastActivity(builder), newer)
            XCTAssertEqual(model.orderedAgents, [builder, reviewer])
            XCTAssertTrue(model.conversation(for: builder) === conversation)
        }
    }

    func testAcceptedSendPromotesAnAgentBeforeItsTranscriptEvent() async {
        let chat = threads([summary(builder, time: 100), summary(reviewer, time: 200)])
        let model = makeModel(chat: chat)
        await model.load()
        let conversation = model.conversation(for: builder)
        await conversation.runOnce()

        let sent = await conversation.send("New activity")

        XCTAssertNotNil(sent)
        XCTAssertEqual(model.orderedAgents, [builder, reviewer])
    }

    private func summary(_ agent: ChatAgent, time: TimeInterval?) -> ConversationSummary {
        ConversationSummary(conversationId: "thread-\(agent.agentName)", agent: agent.agentName,
                            externalRef: "main", nextSeq: 1, lastActivityAt: time.map(Date.init(timeIntervalSince1970:)))
    }

    func testAThreadThatHasMovedOnSinceItWasShownIsMarked() async {
        let active = Date(timeIntervalSince1970: 1_700_000_000)
        let chat = threads([
            ConversationSummary(
                conversationId: "c-1",
                agent: "builder",
                externalRef: "main",
                nextSeq: 42,
                lastActivityAt: active
            )
        ])
        let model = makeModel(chat: chat)

        await model.load()

        XCTAssertTrue(model.hasNewActivity(builder))
        XCTAssertEqual(model.lastActivity(builder), active)
        // Never written to: nothing to mark, and no time to show.
        XCTAssertFalse(model.hasNewActivity(reviewer))
        XCTAssertNil(model.lastActivity(reviewer))
    }

    func testReadingAThreadClearsItsMarkUntilItMovesOnAgain() async {
        let chat = threads([
            ConversationSummary(conversationId: "c-1", agent: "builder", externalRef: "main", nextSeq: 42)
        ])
        let model = makeModel(chat: chat)
        await model.load()

        // The newest event is at 41: one less than the position the next will take.
        model.markSeen(builder, position: 41)
        XCTAssertFalse(model.hasNewActivity(builder))

        chat.conversationsResults = [
            .success(ConversationListResponse(
                conversations: [
                    ConversationSummary(conversationId: "c-1", agent: "builder", externalRef: "main", nextSeq: 44)
                ],
                protocolVersion: ProtocolVersion.current
            ))
        ]
        await model.load()

        XCTAssertTrue(model.hasNewActivity(builder))
    }

    func testHowFarAThreadWasReadIsRememberedAndNeverMovesBack() async {
        let preferences = InMemoryPreferenceStore()
        let chat = threads([
            ConversationSummary(conversationId: "c-1", agent: "builder", externalRef: "main", nextSeq: 42)
        ])
        var seenUpdates: [[String: Int]] = []
        let first = makeModel(chat: chat, preferences: preferences, onSeenPositionsChanged: { seenUpdates.append($0) })
        first.markSeen(builder, position: 41)
        first.markSeen(builder, position: 12)

        let second = makeModel(chat: chat, preferences: preferences)
        await second.load()

        XCTAssertEqual(seenUpdates, [["builder": 41]])
        XCTAssertEqual(second.seenPositions, ["builder": 41])
        XCTAssertFalse(second.hasNewActivity(builder))
    }

    func testOnlyTheThreadBothClientsOpenIsCounted() async {
        let chat = threads([
            ConversationSummary(conversationId: "c-9", agent: "builder", externalRef: "another", nextSeq: 90)
        ])
        let model = makeModel(chat: chat)

        await model.load()

        XCTAssertFalse(model.hasNewActivity(builder))
    }

    func testAListThatCouldNotBeReadLeavesTheAgentsListedWithNoMarks() async {
        let chat = FakeFleetAPI()
        chat.conversationsResults = [.failure(FleetAPIError.transport("offline"))]
        let model = makeModel(chat: chat)

        await model.load()

        XCTAssertEqual(model.state, .loaded)
        XCTAssertEqual(model.agents, [builder, reviewer])
        XCTAssertFalse(model.hasNewActivity(builder))
    }

    func testTheRowSaysHowTheAgentIsDoingAndThatThereIsSomethingNew() {
        let down = FleetAgent(agentName: "builder", displayName: "Builder", effectiveStatus: "dead")
        let working = FleetAgent(
            agentName: "builder",
            displayName: "Builder",
            currentTask: "Reviewing pull request 42",
            effectiveStatus: "busy"
        )

        XCTAssertEqual(
            ChatAgentRow.spokenLabel(for: builder, fleetAgent: down, hasNewActivity: true)
                .components(separatedBy: ". ").count,
            3
        )
        XCTAssertEqual(ChatAgentRow.spokenLabel(for: builder), "Builder")
        XCTAssertEqual(
            ChatAgentRow.caption(for: builder, fleetAgent: working),
            "Reviewing pull request 42"
        )
        XCTAssertEqual(
            ChatAgentRow.caption(for: builder, fleetAgent: down),
            AgentHealth.down.localizedLabel
        )
        // Not listed by the fleet: the name, when it differs from what the agent is called.
        XCTAssertEqual(ChatAgentRow.caption(for: builder, fleetAgent: nil), "builder")
    }

    func testConversationSummariesDecodeTheServersShape() throws {
        let json = """
        {"protocol":"\(ProtocolVersion.current)","conversations":[
          {"conversationId":"c-1","agent":"builder","externalRef":"main","nextSeq":41,
           "retainedFloorSeq":12,"lastActivityAt":"2026-11-12T10:00:00+00:00"},
          {"agent":"no id"}
        ]}
        """
        let list = try JSONDecoder().decode(ConversationListResponse.self, from: Data(json.utf8))

        XCTAssertEqual(list.conversations.count, 1)
        XCTAssertEqual(list.conversations.first?.nextSeq, 41)
        XCTAssertNotNil(list.conversations.first?.lastActivityAt)
        // A server from before the line sends none, and the thread is listed all the same.
        XCTAssertNil(list.conversations.first?.lastMessage)
    }

    func testAThreadsNewestMessageDecodesAndALineThatCannotBeReadCostsOnlyTheLine() throws {
        let json = """
        {"protocol":"\(ProtocolVersion.current)","conversations":[
          {"conversationId":"c-1","agent":"builder","externalRef":"main","nextSeq":41,
           "lastMessage":{"from":"agent","text":"Three issues are open.","truncated":true}},
          {"conversationId":"c-2","agent":"writer","externalRef":"main","nextSeq":3,
           "lastMessage":{"from":"user","text":""}},
          {"conversationId":"c-3","agent":"scribe","externalRef":"main","nextSeq":3,
           "lastMessage":"not an object"}
        ]}
        """
        let list = try JSONDecoder().decode(ConversationListResponse.self, from: Data(json.utf8))

        XCTAssertEqual(list.conversations.count, 3)
        XCTAssertEqual(list.conversations[0].lastMessage?.text, "Three issues are open.")
        XCTAssertEqual(list.conversations[0].lastMessage?.isFromUser, false)
        XCTAssertEqual(list.conversations[1].lastMessage?.isFromUser, true)
        XCTAssertNil(list.conversations[2].lastMessage)
    }

    func testAThreadsLineIsOneLineOfItsNewestMessage() {
        XCTAssertNil(ChatModel.line(for: nil))
        XCTAssertEqual(
            ChatModel.line(for: .init(from: "agent", text: "Three issues\n are   open.")),
            "Three issues are open."
        )
        // The person's own message is marked as theirs, whatever the words for that are.
        let mine = ChatModel.line(for: .init(from: "user", text: "and closed?"))
        XCTAssertEqual(mine?.hasSuffix(": and closed?"), true)
        XCTAssertNotEqual(mine, "and closed?")
    }
}

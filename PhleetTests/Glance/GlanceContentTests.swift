import XCTest
@testable import Phleet

/// What the widget shows in each case — decided in the app's code, so it is tested here and the
/// widget only draws it.
final class GlanceContentTests: XCTestCase {

    private func actions(
        _ control: FakeControlAPI,
        chat: FakeFleetAPI = FakeFleetAPI(),
        signedIn: Bool = true,
        seen: [String: Int] = [:]
    ) -> QuickActions {
        QuickActions(
            credentialStore: InMemoryCredentialStore(credential: signedIn ? .fixture : nil),
            controlAPI: control,
            makeChatAPI: { _ in chat },
            newIdentifier: { "id" },
            readSeenPositions: { _ in seen }
        )
    }

    func testAReadFleetShowsHowManyAreWaitingTheOldestAndWhoIsDown() async throws {
        let control = FakeControlAPI()
        control.agentsResult = .success(try ControlFixture.agents())
        control.workflowsResult = .success(try ControlFixture.runs())
        control.registryResult = .success(try ControlFixture.registry())
        let gates = PendingGates.derive(
            runs: try ControlFixture.runs(),
            registry: try ControlFixture.registry()
        )

        let content = await GlanceContent.load(using: actions(control))

        XCTAssertEqual(content.state, .current)
        XCTAssertEqual(content.waitingCount, gates.count)
        XCTAssertNotNil(content.firstWaiting)
        XCTAssertTrue(content.needsAttention)
        XCTAssertFalse(content.needingAttention.isEmpty, "the fixture has an agent that is down")
    }

    func testWithNoSignInTheWidgetSaysSoAndNeverShowsAZero() async {
        let content = await GlanceContent.load(using: actions(FakeControlAPI(), signedIn: false))

        XCTAssertEqual(content, .signedOut)
        XCTAssertFalse(content.needsAttention)
        XCTAssertNil(content.agentsLine)
        XCTAssertFalse(
            content.summaryLine.contains("0"),
            "a zero would read as nothing waiting, when nothing is known"
        )
    }

    func testAFleetThatDidNotAnswerIsNotShownAsAQuietOne() async {
        let control = FakeControlAPI()
        control.agentsResult = .failure(ControlAPIError.transport("offline"))

        let chat = FakeFleetAPI()
        chat.conversationsResults = [.failure(FleetAPIError.transport("offline"))]
        let content = await GlanceContent.load(using: actions(control, chat: chat))

        XCTAssertEqual(content, .unreachable)
        XCTAssertNotEqual(content.waitingLine, GlanceContent(summary: quiet).waitingLine)
    }

    func testEveryFailureThatIsNotSignedOutReadsAsDidNotAnswer() {
        XCTAssertEqual(GlanceContent(failure: .signedOut), .signedOut)
        for failure in [QuickActions.Failure.unreachable, .refused, .agentUnavailable, .tooLong] {
            XCTAssertEqual(GlanceContent(failure: failure), .unreachable)
        }
    }

    private let quiet = QuickActions.FleetSummary(waiting: [], needingAttention: [], agentCount: 3)

    func testAQuietFleetSaysNothingIsWaitingAndThatEveryAgentIsUp() {
        let content = GlanceContent(summary: quiet)

        XCTAssertEqual(content.waitingCount, 0)
        XCTAssertFalse(content.needsAttention)
        XCTAssertEqual(content.summaryLine, content.waitingLine)
        XCTAssertNotNil(content.agentsLine)
    }

    func testTheOneLineFormCarriesTheCountAndHowManyAreDown() {
        let content = GlanceContent(
            summary: QuickActions.FleetSummary(
                waiting: ["Merge approval — example/project · PR #42", "Design approval — example/project · #7"],
                needingAttention: ["Planner"],
                agentCount: 3
            )
        )

        XCTAssertTrue(content.summaryLine.hasPrefix("2 "))
        XCTAssertTrue(content.summaryLine.contains(" · 1 "))
        XCTAssertEqual(content.firstWaiting, "Merge approval — example/project · PR #42")
        XCTAssertTrue(content.agentsLine?.hasSuffix("Planner") == true)
    }

    func testGatesAndUnreadDMsAddUpButAgentsAreSeparate() {
        let content = GlanceContent(summary: QuickActions.FleetSummary(
            waiting: ["Approval"], needingAttention: ["Planner"], agentCount: 3,
            unread: .init(count: 2, latestSender: "Builder")
        ))

        XCTAssertEqual(content.attentionCount, 3)
        XCTAssertEqual(content.unreadLine, "2 unread DMs")
        XCTAssertEqual(content.latestSenderLine, "Latest from Builder")
        XCTAssertTrue(content.summaryLine.hasPrefix("1 "))
        XCTAssertTrue(content.summaryLine.contains(" · 2 unread DMs · 1 "))
    }

    func testARestrictedMemberStillSeesUnreadAgentAnswersUntilRead() async {
        let control = FakeControlAPI()
        control.registryResult = .failure(ControlAPIError.accessDenied)
        let chat = FakeFleetAPI()
        chat.conversationsResults = [.success(ConversationListResponse(conversations: [
            ConversationSummary(conversationId: "thread", agent: "Builder", externalRef: "main", nextSeq: 10),
            ConversationSummary(conversationId: "other", agent: "Planner", externalRef: "other", nextSeq: 20)
        ]))]
        let proactive = ConversationEvent(
            eventId: "direct", seq: 8, kind: .turnRecoveredAnswer,
            payload: .turnRecoveredAnswer(TurnRecoveredAnswerPayload(text: "Private text", truncated: nil, proactive: true))
        )
        chat.catchUpResults = [.success(CatchUpResponse(
            events: [
                TestEvent.final("old", seq: 4), TestEvent.text("s", seq: 5, text: "Hello"),
                TestEvent.progress("s", seq: 6), TestEvent.final("s", seq: 7), proactive,
                TestEvent.final("n", seq: 9, text: "")
            ],
            nextAfterSeq: 9, hasMore: false
        ))]

        let content = await GlanceContent.load(using: actions(control, chat: chat, seen: ["Builder": 4]))

        XCTAssertEqual(content.state, .current)
        XCTAssertFalse(content.gatesAvailable)
        XCTAssertEqual(content.attentionCount, 2)
        XCTAssertEqual(content.summaryLine, "2 unread DMs · Gate status unavailable")
        XCTAssertEqual(content.latestSenderLine, "Latest from Builder")
        XCTAssertNil(content.agentsLine)
        XCTAssertEqual(chat.catchUpCursors, [4])
        XCTAssertFalse(content.summaryLine.contains("Private text"))

        let read = await GlanceContent.load(using: actions(control, chat: chat, seen: ["Builder": 9]))
        XCTAssertEqual(read.attentionCount, 0)
        XCTAssertEqual(read.summaryLine, "0 unread DMs · Gate status unavailable")
        XCTAssertEqual(chat.catchUpCursors, [4], "an already seen thread needs no replay")
    }

    func testFailedConversationListDoesNotShowAnAllClear() async {
        let chat = FakeFleetAPI()
        chat.conversationsResults = [.failure(FleetAPIError.transport("timeout"))]

        await assertUnknownUnreadCount(chat)
    }

    func testFailedChatSessionDoesNotShowAnAllClear() async {
        let chat = FakeFleetAPI()
        chat.conversationsResults = [.success(ConversationListResponse(conversations: [
            ConversationSummary(conversationId: "thread", agent: "Planner", externalRef: "main", nextSeq: 2)
        ]))]
        chat.sessionResults = [.failure(FleetAPIError.transport("timeout"))]

        await assertUnknownUnreadCount(chat)
        XCTAssertTrue(chat.calls.contains(.session))
    }

    private func assertUnknownUnreadCount(_ chat: FakeFleetAPI) async {
        let content = await GlanceContent.load(using: actions(FakeControlAPI(), chat: chat))

        XCTAssertEqual(content.state, .current)
        XCTAssertTrue(content.gatesAvailable)
        XCTAssertEqual(content.waitingCount, 0)
        XCTAssertEqual(content.attentionNumber, "—")
        XCTAssertEqual(content.summaryLine, "Unread DMs unavailable")
    }

    func testWorkflowTimeoutPreservesDownAgentsWithNoUnreadMessages() async throws {
        let control = FakeControlAPI()
        let agents = try ControlFixture.agents()
        control.agentsResult = .success(agents)
        control.workflowsResult = .failure(ControlAPIError.transport("timeout"))

        let content = await GlanceContent.load(using: actions(control))

        let down = agents.filter { $0.health.needsAttention }.sorted(by: FleetAgent.glanceOrder).map(\.title)
        XCTAssertFalse(down.isEmpty)
        XCTAssertEqual(content.state, .current)
        XCTAssertFalse(content.gatesAvailable)
        XCTAssertEqual(content.unread?.count, 0)
        XCTAssertEqual(content.needingAttention, down)
        XCTAssertTrue(content.needsAttention)
        XCTAssertEqual(content.attentionNumber, "—")
        XCTAssertTrue(content.summaryLine.contains("Gate status unavailable"))
        XCTAssertTrue(content.summaryLine.contains("\(down.count) "))
    }

    func testIncompleteReplayShowsALowerBoundNotAnExactZero() {
        let partial = GlanceContent(summary: .init(
            waiting: [], needingAttention: [], agentCount: 0, gatesAvailable: false,
            unread: .init(count: 3, isPartial: true)
        ))
        XCTAssertEqual(partial.attentionNumber, "3+")
        XCTAssertEqual(partial.unreadLine, "3+ unread DMs")

        let unknown = GlanceContent(summary: .init(
            waiting: [], needingAttention: [], agentCount: 0, gatesAvailable: false,
            unread: .init(isPartial: true)
        ))
        XCTAssertFalse(unknown.summaryLine.contains("0"))
    }

    func testAFleetWithNoAgentsSaysNothingAboutAgents() {
        let content = GlanceContent(
            summary: QuickActions.FleetSummary(waiting: [], needingAttention: [], agentCount: 0)
        )
        XCTAssertNil(content.agentsLine)
    }

    func testEveryLineIsWordsFromTheCatalog() {
        let contents = [
            GlanceContent.signedOut,
            .unreachable,
            .example,
            GlanceContent(summary: quiet)
        ]
        for content in contents {
            for line in [content.waitingLine, content.summaryLine, content.agentsLine ?? ""] {
                XCTAssertFalse(line.contains("glance."), "a catalog key was shown as itself: \(line)")
            }
        }
    }

    func testTheExampleNamesNoRealFleet() {
        XCTAssertEqual(GlanceContent.example.state, .current)
        XCTAssertTrue(GlanceContent.example.firstWaiting?.contains("example/") == true)
    }
}

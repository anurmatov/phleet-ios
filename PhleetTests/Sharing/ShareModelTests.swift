import Intents
import XCTest
@testable import Phleet

/// The share sheet's behaviour: who to, what, one send, and what is said when it does not go.
@MainActor
final class ShareModelTests: XCTestCase {

    private let builder = ChatAgent(agentName: "builder", displayName: "Builder")
    private let reviewer = ChatAgent(agentName: "reviewer", displayName: "Reviewer")

    private func makeModel(
        control: FakeControlAPI = FakeControlAPI(),
        chat: FakeFleetAPI = FakeFleetAPI(),
        text: String = "",
        preferences: UserDefaults? = nil,
        suggestedAgentName: String? = nil,
        suggestions: MessageSuggestions? = nil
    ) -> ShareModel {
        var identifiers = ["submission-id", "idempotency-key"]
        let actions = QuickActions(
            credentialStore: InMemoryCredentialStore(credential: .fixture),
            controlAPI: control,
            makeChatAPI: { _ in chat },
            newIdentifier: { identifiers.isEmpty ? "extra" : identifiers.removeFirst() }
        )
        // Empty bytes stand for something that is not an image; anything else passes through.
        return ShareModel(
            actions: actions, text: text, preferences: preferences,
            suggestedAgentName: suggestedAgentName, suggestions: suggestions,
            prepareImage: { $0.isEmpty ? nil : $0 }
        )
    }

    private func listing(_ agents: [ChatAgent]) -> FakeControlAPI {
        let control = FakeControlAPI()
        control.chatAgentsResult = .success(ChatAgentList(available: true, agents: agents))
        return control
    }

    // MARK: - Who to

    func testTheFirstAgentListedIsChosenUntilAnotherIs() async {
        let model = makeModel(control: listing([builder, reviewer]))

        await model.loadAgents()

        XCTAssertEqual(model.agents, .loaded([builder, reviewer]))
        XCTAssertEqual(model.selectedAgent, builder)

        model.selectedAgentName = "reviewer"
        await model.loadAgents()
        XCTAssertEqual(model.selectedAgent, reviewer, "reading the list again keeps the choice")
    }

    func testRecipientsSortByMainDMActivityThenByName() async {
        let planner = ChatAgent(agentName: "planner", displayName: "Planner")
        let editor = ChatAgent(agentName: "editor", displayName: "Editor")
        let reader = ChatAgent(agentName: "reader", displayName: "Reader")
        let chat = FakeFleetAPI()
        func thread(_ agent: ChatAgent, _ seconds: TimeInterval, id: String,
                    kind: String? = nil, externalRef: String = "main") -> ConversationSummary {
            ConversationSummary(conversationId: id, agent: agent.agentName, externalRef: externalRef,
                                nextSeq: 10, lastActivityAt: Date(timeIntervalSince1970: seconds), kind: kind)
        }
        chat.conversationsResults = [.success(.init(conversations: [
            thread(builder, 20, id: "builder"),
            thread(reviewer, 30, id: "reviewer"),
            thread(editor, 20, id: "editor"),
            thread(reader, 80, id: "room", kind: "room"),
            thread(planner, 90, id: "other", externalRef: "other")
        ], protocolVersion: ProtocolVersion.current))]
        let model = makeModel(control: listing([reader, editor, builder, planner, reviewer]), chat: chat)

        await model.loadAgents()

        XCTAssertEqual(model.listedAgents, [reviewer, builder, editor, planner, reader])
        XCTAssertEqual(model.selectedAgent, reviewer)
    }

    func testDelayedActivityDoesNotSelectProvisionallyOrChangeTheRetryRecipient() async throws {
        let suite = "PhleetShareTests.\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }

        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let chat = FakeFleetAPI()
        chat.beforeConversations = { for await _ in gate { break } }
        chat.conversationsResults = [.success(.init(conversations: [
            ConversationSummary(conversationId: "reviewer-thread", agent: reviewer.agentName,
                                externalRef: "main", nextSeq: 3, lastActivityAt: Date(timeIntervalSince1970: 30))
        ], protocolVersion: ProtocolVersion.current))]
        chat.submitResults.insert(.failure(FleetAPIError.transport("offline")), at: 0)
        let model = makeModel(control: listing([builder, reviewer]), chat: chat, text: "hello", preferences: preferences)
        let loading = Task { await model.loadAgents() }
        for _ in 0..<500 where model.listedAgents.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(model.listedAgents, [builder, reviewer])
        XCTAssertNil(model.selectedAgent)
        XCTAssertFalse(model.canSend)

        // A valid remembered choice is available now, before the activity sort.
        preferences.set(builder.agentName, forKey: "share.lastAgentName")
        XCTAssertTrue(model.canSend)
        await model.send()
        XCTAssertEqual(model.sending, .failed(.unreachable))

        preferences.removeObject(forKey: "share.lastAgentName")
        release.finish()
        await loading.value
        XCTAssertEqual(model.listedAgents, [reviewer, builder])
        XCTAssertEqual(model.selectedAgent, builder, "retry must stay with the attempted recipient")
        await model.send()
        XCTAssertEqual(model.sending, .sent(agentName: "Builder"))
        XCTAssertEqual(chat.calls.filter {
            if case .openConversation = $0 { return true }
            return false
        }, Array(repeating: .openConversation(externalRef: "main", agent: "builder", clientInstanceId: "instance-1"),
                 count: 2))
    }

    func testAnUnavailableActivityFeedKeepsTheServerOrderAndAllowsSending() async {
        let chat = FakeFleetAPI()
        chat.conversationsResults = [.failure(FleetAPIError.transport("offline"))]
        let model = makeModel(control: listing([reviewer, builder]), chat: chat, text: "hello")

        await model.loadAgents()

        XCTAssertEqual(model.listedAgents, [reviewer, builder])
        XCTAssertEqual(model.selectedAgent, reviewer)
        XCTAssertTrue(model.canSend)
        await model.send()
        XCTAssertEqual(model.sending, .sent(agentName: "Reviewer"))
    }

    func testSuggestedRecipientOverridesRememberedRecipientWhenStillEligible() async throws {
        let suite = "PhleetShareTests.\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(builder.agentName, forKey: "share.lastAgentName")
        let model = makeModel(control: listing([builder, reviewer]), preferences: preferences,
                              suggestedAgentName: reviewer.agentName)
        await model.loadAgents()
        XCTAssertEqual(model.selectedAgent, reviewer)

        let missing = makeModel(control: listing([builder]), preferences: preferences,
                                suggestedAgentName: reviewer.agentName)
        await missing.loadAgents()
        XCTAssertEqual(missing.selectedAgent, builder)
    }

    func testOnlySuccessfulSendRemembersAnAgentAndMissingAgentFallsBack() async throws {
        let suite = "PhleetShareTests.\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let control = listing([builder, reviewer])
        let chat = FakeFleetAPI()
        chat.submitResults = [.failure(FleetAPIError.transport("offline"))]
        let failed = makeModel(control: control, chat: chat, text: "hello", preferences: preferences)
        await failed.loadAgents()
        failed.selectedAgentName = reviewer.agentName
        await failed.send()
        XCTAssertEqual(failed.sending, .failed(.unreachable))

        let successful = makeModel(control: control, text: "hello", preferences: preferences)
        await successful.loadAgents()
        XCTAssertEqual(successful.selectedAgent, builder)
        successful.selectedAgentName = reviewer.agentName
        await successful.send()

        let reopened = makeModel(control: control, preferences: preferences)
        await reopened.loadAgents()
        XCTAssertEqual(reopened.selectedAgent, reviewer)

        let withoutReviewer = makeModel(control: listing([builder]), preferences: preferences)
        await withoutReviewer.loadAgents()
        XCTAssertEqual(withoutReviewer.selectedAgent, builder)
    }

    func testWithNoAgentToSendToNothingCanBeSent() async {
        let model = makeModel(control: listing([]), text: "look at this")

        await model.loadAgents()

        XCTAssertEqual(model.agents, .loaded([]))
        XCTAssertFalse(model.canSend)
    }

    func testAListThatCouldNotBeReadSaysWhy() async {
        let control = FakeControlAPI()
        control.chatAgentsResult = .failure(ControlAPIError.transport("offline"))
        let model = makeModel(control: control, text: "look at this")

        await model.loadAgents()

        XCTAssertEqual(model.agents, .failed(.unreachable))
        XCTAssertFalse(model.canSend)
    }

    // MARK: - What

    func testSharedTextAndAnAddressBecomeParagraphsInTheOrderGiven() {
        let model = makeModel()

        model.add(texts: ["  A page title  ", "", "https://example.invalid/page"])
        model.add(texts: ["a second share"])

        XCTAssertEqual(
            model.text,
            "A page title\n\nhttps://example.invalid/page\n\na second share"
        )
    }

    func testAnImageThatCannotBeReadOrIsOneTooManyIsCountedNotDroppedSilently() {
        let model = makeModel()

        model.add(image: Data())
        for index in 0..<(ShareModel.maxImages + 1) {
            model.add(image: Data([UInt8(index)]))
        }

        XCTAssertEqual(model.images.count, ShareModel.maxImages)
        XCTAssertEqual(model.skippedImageCount, 2)
    }

    func testNothingToSendMeansNoSend() async {
        let model = makeModel(control: listing([builder]), text: "   ")
        await model.loadAgents()

        XCTAssertFalse(model.canSend)

        model.add(image: Data([1]))
        XCTAssertTrue(model.canSend, "an image alone is something to send")
    }

    // MARK: - Sending

    func testASendGoesOnceToTheChosenAgentsThreadWithItsImages() async {
        let chat = FakeFleetAPI()
        let model = makeModel(control: listing([builder, reviewer]), chat: chat, text: "what is this?")
        await model.loadAgents()
        model.selectedAgentName = "reviewer"
        model.add(image: Data("abc".utf8))

        await model.send()

        XCTAssertEqual(model.sending, .sent(agentName: "Reviewer"))
        XCTAssertFalse(model.canSend, "what was sent is not offered for sending again")
        XCTAssertEqual(
            chat.calls,
            [
                .conversations,
                .openConversation(externalRef: "main", agent: "reviewer", clientInstanceId: "instance-1"),
                .reserveAttachment(
                    conversationId: "conversation-1",
                    byteSize: 3,
                    sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
                ),
                .uploadAttachment(attachmentId: "attachment-1", uploadToken: "upload-token-1", byteCount: 3),
                .submit(
                    conversationId: "conversation-1",
                    submissionId: "submission-id",
                    idempotencyKey: "idempotency-key",
                    text: "what is this?"
                )
            ]
        )
        XCTAssertEqual(chat.submittedAttachments, [[SubmissionAttachmentRef(attachmentId: "attachment-1")]])
    }

    func testAcceptedSendDonatesRecipientMetadataAndSignOutDeletesSuggestions() async throws {
        var donated: [INInteraction] = []
        var deletions = 0
        let suggestions = MessageSuggestions(donate: { donated.append($0) }, deleteAll: { deletions += 1 })
        let model = makeModel(control: listing([builder]), text: "private message", suggestions: suggestions)
        await model.loadAgents()
        XCTAssertTrue(donated.isEmpty)

        await model.send()

        XCTAssertEqual(donated.count, 1)
        let interaction = try XCTUnwrap(donated.first)
        let intent = try XCTUnwrap(interaction.intent as? INSendMessageIntent)
        XCTAssertEqual(interaction.direction, .outgoing)
        XCTAssertEqual(intent.conversationIdentifier, builder.agentName)
        XCTAssertEqual(intent.speakableGroupName?.spokenPhrase, builder.displayName)
        XCTAssertNil(intent.content)

        let chat = FakeFleetAPI()
        chat.submitResults = [.failure(FleetAPIError.transport("offline"))]
        let failed = makeModel(control: listing([builder]), chat: chat, text: "not sent", suggestions: suggestions)
        await failed.loadAgents()
        await failed.send()
        XCTAssertEqual(donated.count, 1)

        let environment = AppEnvironment(
            credentialStore: InMemoryCredentialStore(credential: .fixture),
            legacyCredentialStore: InMemoryLegacyCredentialStore(),
            api: FakeFleetAPI(), stream: FakeConversationStream(),
            controlAPI: FakeControlAPI(), controlStream: FakeControlLiveStream(),
            controlLogStream: FakeAgentLogStream(), pushSystem: FakePushSystem(),
            messageSuggestions: suggestions, launchArguments: [], launchEnvironment: [:]
        )
        await environment.signOut()
        XCTAssertEqual(deletions, 1)
    }

    func testASendThatDidNotCompleteSaysSoAndCanBeTriedByThePerson() async {
        let chat = FakeFleetAPI()
        chat.submitResults = [.failure(FleetAPIError.transport("offline"))]
        let model = makeModel(control: listing([builder]), chat: chat, text: "hello")
        await model.loadAgents()

        await model.send()

        XCTAssertEqual(model.sending, .failed(.unreachable))
        XCTAssertEqual(chat.submissions.count, 1, "not tried again on its own")
        XCTAssertTrue(model.canSend, "the person may send again, with the failure in front of them")
    }

    func testAServerWithImagesOffSendsNothing() async {
        let chat = FakeFleetAPI()
        chat.reserveResults = [.failure(FleetAPIError.unexpectedStatus(404))]
        let model = makeModel(control: listing([builder]), chat: chat, text: "what is this?")
        await model.loadAgents()
        model.add(image: Data("abc".utf8))

        await model.send()

        XCTAssertEqual(model.sending, .failed(.imagesUnsupported))
        XCTAssertTrue(chat.submissions.isEmpty, "the words are not sent without their image")
    }

    func testAnAgentWhoseChatWasTurnedOffIsSaidAsThat() async {
        let chat = FakeFleetAPI()
        chat.openResults = [
            .failure(FleetAPIError.refused(.agentUnavailable, status: 409, message: nil))
        ]
        let model = makeModel(control: listing([builder]), chat: chat, text: "hello")
        await model.loadAgents()

        await model.send()

        XCTAssertEqual(model.sending, .failed(.agentUnavailable))
    }

    func testEveryFailureHasWordsOfItsOwn() {
        let failures: [QuickActions.Failure] = [
            .signedOut, .unreachable, .agentUnavailable, .tooLong, .imagesUnsupported, .refused
        ]
        let messages = failures.map(\.localizedMessage)

        XCTAssertEqual(Set(messages).count, failures.count)
        for (failure, message) in zip(failures, messages) {
            XCTAssertNotEqual(message, failure.messageKey, "\(failure.messageKey) is missing")
        }
    }
}

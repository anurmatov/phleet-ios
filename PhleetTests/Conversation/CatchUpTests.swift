import XCTest
@testable import Phleet

/// The attach sequence, catch-up paging, and the cursor rules — driven through the model with
/// scripted doubles, so request *ordering* and request *values* are both assertable.
@MainActor
final class CatchUpTests: XCTestCase {

    private let origin = URL(string: "https://server.invalid")!

    private func makeModel(
        api: FakeFleetAPI,
        stream: FakeConversationStream,
        limits: SessionLimits = .documentedDefaults,
        identifiers: [String] = [],
        room: ConversationSummary? = nil,
        recordSleep: @escaping (Double) -> Void = { _ in }
    ) -> ConversationModel {
        let store = InMemoryCredentialStore(
            credential: DeviceCredential(
                origin: "https://server.invalid",
                deviceId: "device-1",
                deviceSecret: "secret-1",
                clientInstanceId: "instance-1"
            )
        )
        let tokens = AccessTokenHolder(credentialStore: store, clock: TestClock()) { credential in
            try await api.mintToken(
                origin: URL(string: credential.origin)!,
                deviceId: credential.deviceId,
                deviceSecret: credential.deviceSecret
            )
        }

        var remaining = identifiers
        return ConversationModel(
            api: api,
            stream: stream,
            tokens: tokens,
            origin: origin,
            agent: ChatAgent(agentName: "agent-1", displayName: "Agent one"),
            clientInstanceId: "instance-1",
            limits: limits,
            room: room,
            clock: TestClock(),
            newIdentifier: {
                remaining.isEmpty ? ClientIdentifier.random() : remaining.removeFirst()
            },
            randomFraction: { 0 },
            sleep: { seconds in recordSleep(seconds) }
        )
    }

    private func open(nextSeq: Int, retainedFloorSeq: Int = 12) -> OpenConversationResponse {
        OpenConversationResponse(
            conversationId: "conversation-1",
            nextSeq: nextSeq,
            retainedFloorSeq: retainedFloorSeq,
            protocolVersion: ProtocolVersion.current
        )
    }

    private func page(
        events: [ConversationEvent] = [],
        nextAfterSeq: Int,
        hasMore: Bool = false,
        gap: CatchUpGap? = nil
    ) -> CatchUpResponse {
        CatchUpResponse(
            gap: gap,
            events: events,
            nextAfterSeq: nextAfterSeq,
            hasMore: hasMore,
            protocolVersion: ProtocolVersion.current
        )
    }

    private func closingScript(
        _ events: [ConversationEvent] = [],
        code: Int = 4409,
        nextSeq: Int = 41
    ) -> [ConversationStreamEvent] {
        [.hello(FakeConversationStream.hello(nextSeq: nextSeq))]
            + events.map { ConversationStreamEvent.event($0) }
            + [.closed(code: code, reason: nil)]
    }

    private func searchHit(_ seq: Int) -> ConversationSearchMatch {
        let event = TestEvent.text("search-\(seq)", seq: seq, text: "Match")
        return ConversationSearchMatch(
            seq: seq, eventId: event.eventId, kind: "submission.text", emittedAt: nil, snippet: "Match"
        )
    }

    func testLiveDeletionClearsDraftAndQuoteAndSurvivesReconnect() async throws {
        let api = FakeFleetAPI()
        let original = TestEvent.text("first", seq: 40, text: "Original", eventId: "original")
        let reply = ConversationEvent(
            eventId: "reply", seq: 41, kind: .submissionText, identity: EventIdentity(submissionId: "second"),
            payload: .submissionText(SubmissionTextPayload(text: "Reply", replyToEventId: "original"))
        )
        let deletion = try JSONDecoder().decode(ConversationEvent.self, from: Data("""
        {"kind":"event.deleted","eventId":"notice","seq":42,
         "payload":{"conversationId":"conversation-1","eventId":"original","seq":40}}
        """.utf8))
        XCTAssertEqual(deletion.kind, .eventDeleted)
        XCTAssertEqual(deletion.deletion?.seq, 40)
        api.openResults = [.success(open(nextSeq: 42)), .success(open(nextSeq: 43))]
        api.historyResults = [.success(page(events: [original, reply], nextAfterSeq: 41))]
        api.catchUpResults = [
            .success(page(nextAfterSeq: 41)), .success(page(nextAfterSeq: 41)),
            .success(page(events: [original, deletion], nextAfterSeq: 42))
        ]
        let stream = FakeConversationStream(scripts: [
            closingScript(nextSeq: 42), closingScript([deletion], nextSeq: 42), closingScript(nextSeq: 43)
        ])
        let model = makeModel(api: api, stream: stream)
        var invalidations = 0
        model.onMessageDeleted = { invalidations += 1 }
        _ = await model.runOnce()
        let message = try XCTUnwrap(model.machine.message(eventId: "original"))
        model.startReply(to: message)
        _ = await model.runOnce()
        XCTAssertNil(model.replyingTo)
        XCTAssertNil(model.machine.message(eventId: "original"))
        let record = try XCTUnwrap(model.machine.record("second"))
        XCTAssertEqual(model.machine.quoted(for: record)?.isDeleted, true)
        XCTAssertEqual(model.lastAppliedSeq, 42)
        _ = await model.runOnce()
        XCTAssertEqual(invalidations, 1)
        XCTAssertNil(model.machine.message(eventId: "original"))
        var replay = model.machine
        replay.prependHistory([original])
        XCTAssertNil(replay.message(eventId: "original"))
        XCTAssertEqual(replay.message(eventId: "reply")?.text, "Reply")
    }

    func testLocalDeletePreservesMessageOnFailureAndKeepsTurnClosedOnSuccess() async throws {
        let api = FakeFleetAPI()
        let prompt = TestEvent.text("first", seq: 40, text: "Question")
        let final = TestEvent.final("first", seq: 41, text: "Answer")
        api.openResults = [.success(open(nextSeq: 42))]
        api.historyResults = [.success(page(events: [prompt, final], nextAfterSeq: 41))]
        let model = makeModel(api: api, stream: FakeConversationStream(scripts: [closingScript(nextSeq: 42)]))
        _ = await model.runOnce()
        model.startReply(to: try XCTUnwrap(model.machine.message(eventId: final.eventId)))
        for error in [FleetAPIError.refused(.unauthorized, status: 403, message: nil), .transport("offline")] {
            api.deletionError = error
            await model.deleteMessage(final.eventId)
            XCTAssertNotNil(model.deleteFailure)
            XCTAssertNotNil(model.machine.message(eventId: final.eventId))
            XCTAssertNotNil(model.replyingTo)
            model.deleteFailure = nil
        }
        api.deletionError = nil
        await model.deleteMessage(final.eventId)
        XCTAssertNil(model.replyingTo)
        XCTAssertNil(model.machine.message(eventId: final.eventId))
        XCTAssertEqual(model.machine.record("first")?.text, "Question")
        XCTAssertFalse(model.machine.hasRunningTurn)
        var replay = model.machine
        replay.prependHistory([TestEvent.text("earlier", seq: 39, text: "Older")])
        XCTAssertNil(replay.message(eventId: final.eventId))
    }

    func testDeleteVisibilityUsesRoleAndMessageAuthor() {
        let me = ConversationActor(kind: "user", id: "reader", name: "Reader")
        let own = QuotedMessage(eventId: "one", author: .you, text: "", actor: me)
        let direct = QuotedMessage(eventId: "two", author: .you, text: "")
        let answer = QuotedMessage(eventId: "three", author: .agent, text: "")
        XCTAssertTrue(own.canDelete(owner: false, inRoom: true, principalID: "reader"))
        XCTAssertFalse(own.canDelete(owner: false, inRoom: true, principalID: "other"))
        XCTAssertFalse(direct.canDelete(owner: false, inRoom: true, principalID: nil))
        XCTAssertTrue(direct.canDelete(owner: false, inRoom: false, principalID: nil))
        XCTAssertFalse(answer.canDelete(owner: false, inRoom: false, principalID: "reader"))
        XCTAssertTrue(answer.canDelete(owner: true, inRoom: false, principalID: "reader"))
        XCTAssertTrue(own.canDelete(owner: true, inRoom: true, principalID: "other"))
    }

    func testPermalinkWaitsForOpenAndUsesDetachedHistoryOnlyForMissingEvents() async {
        let api = FakeFleetAPI()
        let live = TestEvent.text("recent", seq: 900, text: "Live")
        let old = TestEvent.text("old", seq: 40, text: "Older")
        api.openResults = [.success(open(nextSeq: 901))]
        api.historyResults = [.success(page(events: [live], nextAfterSeq: 900))]
        let model = makeModel(api: api, stream: FakeConversationStream(scripts: [closingScript(nextSeq: 901)]))
        model.pendingMessageID = live.eventId
        model.openPendingMessage()
        XCTAssertEqual(model.pendingMessageID, live.eventId)
        _ = await model.runOnce()
        model.openPendingMessage()
        await model.searchTask?.value
        XCTAssertEqual(model.highlightedEventID, live.eventId)
        XCTAssertNil(model.pendingMessageID)
        XCTAssertNil(model.detachedHistory)

        api.onEventWindow = { id in
            XCTAssertEqual(id, old.eventId)
            return CatchUpResponse(events: [old], nextAfterSeq: 40, hasMore: false, hasOlder: true, hasNewer: true)
        }
        model.pendingMessageID = old.eventId
        model.openPendingMessage()
        await model.searchTask?.value
        XCTAssertEqual(model.highlightedEventID, old.eventId)
        XCTAssertEqual(model.detachedHistory?.hasNewer, true)
        XCTAssertEqual(model.lastAppliedSeq, 900)

        api.onEventWindow = nil
        model.pendingMessageID = "expired"
        model.openPendingMessage()
        await model.searchTask?.value
        XCTAssertTrue(model.messageUnavailable)
        XCTAssertTrue(model.displayedTranscript.containsSearchEvent(old.eventId))
        model.jumpToLatest()
        XCTAssertTrue(model.displayedTranscript.containsSearchEvent(live.eventId))
    }

    func testDetachedSearchPagesWithoutMovingLiveCursor() async {
        let api = FakeFleetAPI()
        api.openResults = [.success(open(nextSeq: 901))]
        api.historyResults = [
            .success(page(events: [TestEvent.text("live", seq: 900, text: "Live")], nextAfterSeq: 900)),
            .success(page(events: [TestEvent.text("earlier", seq: 49, text: "Earlier")], nextAfterSeq: 49))
        ]
        api.searchResults = [ConversationSearchResponse(protocolVersion: nil, matches: [searchHit(50)], hasMore: false)]
        api.onWindow = { seq in
            XCTAssertEqual(seq, 50)
            return CatchUpResponse(
                events: [TestEvent.text("search-50", seq: 50, text: "Match")],
                nextAfterSeq: 50, hasMore: true, hasOlder: true, hasNewer: true
            )
        }
        api.catchUpResults = [
            .success(page(nextAfterSeq: 900)),
            .success(page(events: [TestEvent.text("middle", seq: 51, text: "Middle")],
                          nextAfterSeq: 51, hasMore: true)),
            .success(page(events: [TestEvent.text("live", seq: 900, text: "Live")], nextAfterSeq: 900))
        ]
        let stream = FakeConversationStream(scripts: [[.hello(FakeConversationStream.hello())]])
        stream.finishesAfterScript = false
        let attached = expectation(description: "stream attached")
        stream.onAttach = { _ in attached.fulfill() }
        let model = makeModel(api: api, stream: stream)
        let connection = Task { await model.runOnce() }
        await fulfillment(of: [attached], timeout: 2)

        model.searchMessages("Match")
        await model.searchTask?.value
        XCTAssertEqual(model.highlightedEventID, searchHit(50).eventId)
        XCTAssertEqual(model.displayedTranscript.orderedRecords.map(\.id), ["search-50"])
        stream.push([.event(TestEvent.text("background", seq: 901, text: "Arrived in the background"))],
                    finishing: true)
        _ = await connection.value
        XCTAssertEqual(model.lastAppliedSeq, 901)
        XCTAssertEqual(model.displayedTranscript.orderedRecords.map(\.id), ["search-50"])
        model.pageDetachedHistory(older: true)
        await model.searchTask?.value
        XCTAssertEqual(api.historyCursors, [901, 50])
        XCTAssertEqual(model.displayedTranscript.orderedRecords.map(\.id), ["earlier", "search-50"])
        model.pageDetachedHistory(older: false)
        await model.searchTask?.value
        XCTAssertEqual(model.displayedTranscript.orderedRecords.map(\.id), ["earlier", "search-50", "middle"])
        model.pageDetachedHistory(older: false)
        await model.searchTask?.value
        XCTAssertEqual(api.catchUpCursors, [900, 50, 51])
        XCTAssertEqual(model.lastAppliedSeq, 901)
        XCTAssertNil(model.detachedHistory)
        XCTAssertEqual(model.displayedTranscript.orderedRecords.map(\.id),
                       ["earlier", "search-50", "middle", "live", "background"])
    }

    func testDelayedWindowCannotOverrideNewerSearchIntent() async {
        for action in ["close", "empty", "newer", "latest"] {
            let api = FakeFleetAPI()
            api.openResults = [.success(open(nextSeq: 901))]
            api.historyResults = [.success(page(
                events: [TestEvent.text("search-900", seq: 900, text: "Live match")], nextAfterSeq: 900
            ))]
            api.searchResults = [
                ConversationSearchResponse(protocolVersion: nil, matches: [searchHit(900), searchHit(50)], hasMore: false),
                ConversationSearchResponse(protocolVersion: nil, matches: [], hasMore: false)
            ]
            let entered = expectation(description: "window started: \(action)")
            let (release, continuation) = AsyncStream<Void>.makeStream()
            api.onWindow = { _ in
                entered.fulfill()
                // Return a response even when the awaiting request has been cancelled.
                for await _ in release { break }
                return CatchUpResponse(
                    events: [TestEvent.text("search-50", seq: 50, text: "Obsolete")],
                    nextAfterSeq: 50, hasMore: false
                )
            }
            let model = makeModel(api: api, stream: FakeConversationStream())
            _ = await model.runOnce()
            model.searchMessages("Match")
            await model.searchTask?.value
            model.moveSearchMatch(by: 1)
            let obsolete = model.searchTask
            await fulfillment(of: [entered], timeout: 2)
            switch action {
            case "close": model.closeSearch()
            case "empty": model.searchMessages("no such match")
            case "newer": model.moveSearchMatch(by: -1)
            default: model.jumpToLatest()
            }
            continuation.finish()
            await obsolete?.value
            await model.searchTask?.value
            XCTAssertNil(model.detachedHistory, action)
            XCTAssertEqual(model.highlightedEventID, action == "newer" ? searchHit(900).eventId : nil)
            XCTAssertFalse(model.isSearching)
        }
    }

    func testQueuedMatchNavigationCannotStartAfterClosingOrReplacingSearch() async {
        for replace in [false, true] {
            let api = FakeFleetAPI()
            api.openResults = [.success(open(nextSeq: 901))]
            api.historyResults = [.success(page(
                events: [TestEvent.text("search-900", seq: 900, text: "Live match")], nextAfterSeq: 900
            ))]
            api.searchResults = [
                ConversationSearchResponse(protocolVersion: nil, matches: [searchHit(900), searchHit(50)], hasMore: false)
            ]
            api.onWindow = { _ in
                XCTFail("Cancelled queued navigation must not start a request")
                throw FleetAPIError.transport("unexpected window")
            }
            let model = makeModel(api: api, stream: FakeConversationStream())
            _ = await model.runOnce()
            model.searchMessages("Match")
            await model.searchTask?.value
            model.moveSearchMatch(by: 1)
            let queued = model.searchTask
            if replace { model.searchMessages("replacement with no results") }
            else { model.closeSearch() }
            await queued?.value
            await model.searchTask?.value
            XCTAssertNil(model.detachedHistory)
            XCTAssertNil(model.highlightedEventID)
            XCTAssertFalse(model.isSearching)
        }
    }

    func testPromptAndLongReplyInOneSubmissionAreDistinctSearchTargets() async {
        let api = FakeFleetAPI()
        let prompt = TestEvent.text("same", seq: 899, text: "Keyword in prompt")
        let reply = TestEvent.final("same", seq: 900, text: String(repeating: "Keyword in long reply. ", count: 80))
        api.openResults = [.success(open(nextSeq: 901))]
        api.historyResults = [.success(page(events: [prompt, reply], nextAfterSeq: 900))]
        api.searchResults = [ConversationSearchResponse(
            protocolVersion: nil,
            matches: [reply, prompt].map {
                ConversationSearchMatch(seq: $0.seq ?? 0, eventId: $0.eventId, kind: $0.kind.rawValue,
                                        emittedAt: nil, snippet: "Keyword")
            },
            hasMore: false
        )]
        let model = makeModel(api: api, stream: FakeConversationStream())
        _ = await model.runOnce()
        model.searchMessages("Keyword")
        await model.searchTask?.value
        XCTAssertEqual(model.highlightedEventID, reply.eventId)
        model.moveSearchMatch(by: 1)
        await model.searchTask?.value
        XCTAssertEqual(model.highlightedEventID, prompt.eventId)
        XCTAssertNil(model.detachedHistory)
        XCTAssertEqual(model.machine.entries, [.submission("same")])
    }

    func testCancelledMatchPaginationClearsLoadingState() async {
        let api = FakeFleetAPI()
        let first = searchHit(10)
        let entered = expectation(description: "pagination started")
        let (release, continuation) = AsyncStream<Void>.makeStream()
        api.onSearch = { _, before in
            if before == nil {
                return ConversationSearchResponse(protocolVersion: nil, matches: [first], hasMore: true)
            }
            XCTAssertEqual(before, 10)
            entered.fulfill()
            for await _ in release { break }
            return ConversationSearchResponse(protocolVersion: nil, matches: [], hasMore: false)
        }
        let model = makeModel(api: api, stream: FakeConversationStream())
        _ = await model.runOnce()
        model.searchMessages("Match")
        await model.searchTask?.value
        model.moveSearchMatch(by: 1)
        let obsolete = model.searchTask
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertTrue(model.isSearching)
        model.jumpToLatest()
        XCTAssertFalse(model.isSearching)
        continuation.finish()
        await obsolete?.value
        XCTAssertTrue(model.hasOlderMatches, "stale pagination must not replace search state")
    }

    // MARK: - Attach order

    func testTheStreamIsAttachedAndHelloReceivedBeforeCatchUpIsIssued() async {
        let api = FakeFleetAPI()
        let stream = FakeConversationStream(scripts: [closingScript()])
        let model = makeModel(api: api, stream: stream)

        _ = await model.runOnce()

        // Catch-up-then-attach leaves an interval between the read and the upgrade in which
        // appended events belong to neither, and the client cannot tell a quiet interval from a
        // lossy one.
        let openIndex = api.calls.firstIndex { if case .openConversation = $0 { return true } else { return false } }
        let catchUpIndex = api.calls.firstIndex { if case .catchUp = $0 { return true } else { return false } }

        XCTAssertNotNil(openIndex)
        XCTAssertNotNil(catchUpIndex)
        XCTAssertLessThan(openIndex!, catchUpIndex!)
        XCTAssertEqual(stream.attaches.count, 1)
    }

    // MARK: - The two cursors

    func testColdStartSendsTheColdStartCursorExplicitly() async {
        let api = FakeFleetAPI()
        api.openResults = [.success(open(nextSeq: 1, retainedFloorSeq: 0))]
        let stream = FakeConversationStream(scripts: [closingScript(nextSeq: 1)])
        let model = makeModel(api: api, stream: stream)

        _ = await model.runOnce()

        XCTAssertEqual(api.catchUpCursors.first, 0)
        XCTAssertEqual(
            api.catchUpCursors.first,
            CatchUpCursor.coldStart,
            "not the recovery floor, not a negative value, and not omitted"
        )
    }

    func testAnInterruptedInitialReadKeepsItsSnapshotAndCatchesUpAcrossARefreshedFloor() async {
        let api = FakeFleetAPI()
        api.openResults = [.success(open(nextSeq: 900)), .success(open(nextSeq: 904))]
        api.historyResults = [
            .failure(FleetAPIError.transport("interrupted")),
            .success(page(events: [TestEvent.text("snapshot", seq: 899, text: "snapshot")], nextAfterSeq: 899))
        ]
        api.catchUpResults = [
            .success(page(events: [TestEvent.text("later", seq: 903, text: "later")], nextAfterSeq: 903))
        ]
        let stream = FakeConversationStream(scripts: [closingScript(nextSeq: 904), closingScript(nextSeq: 904)])
        let model = makeModel(api: api, stream: stream)

        _ = await model.runOnce()
        XCTAssertTrue(stream.attaches.isEmpty)
        XCTAssertTrue(api.catchUpCursors.isEmpty)
        _ = await model.runOnce()
        _ = await model.runOnce()

        XCTAssertEqual(api.historyCursors, [900, 900])
        XCTAssertEqual(stream.attachFloors, [903, 903])
        XCTAssertEqual(api.catchUpCursors, [899, 903])
        XCTAssertEqual(model.machine.orderedRecords.map(\.id), ["snapshot", "later"])
    }

    func testFailedForwardReadReconnectsWithoutSkippingBufferedEvents() async {
        let api = FakeFleetAPI()
        api.openResults = [.success(open(nextSeq: 904)), .success(open(nextSeq: 905))]
        // The first open sees an earlier snapshot; its forward read fails on the later attach.
        api.openResults.insert(.success(open(nextSeq: 900)), at: 0)
        let intervening = (900...904).map { (seq: Int) in
            TestEvent.text("s-\(seq)", seq: seq, text: "Event \(seq)")
        }
        api.historyResults = [
            .failure(FleetAPIError.transport("snapshot read interrupted")),
            .success(page(nextAfterSeq: 899))
        ]
        api.catchUpResults = [
            .failure(FleetAPIError.transport("forward read interrupted")),
            .success(page(events: intervening, nextAfterSeq: 904))
        ]
        let stream = FakeConversationStream(scripts: [
            [.hello(FakeConversationStream.hello(nextSeq: 904))],
            closingScript([intervening[4]], nextSeq: 905)
        ])
        stream.finishesAfterScript = false
        let model = makeModel(api: api, stream: stream)
        api.onCatchUp = { _ in
            stream.push([.event(intervening[4])])
        }

        let snapshotRetry = await model.runOnce()
        XCTAssertEqual(snapshotRetry, .retry)
        let forwardRetry = await model.runOnce()
        XCTAssertEqual(forwardRetry, .retry, "a failed read must leave even an open socket")
        XCTAssertEqual(model.lastAppliedSeq, 899)
        XCTAssertTrue(model.machine.orderedRecords.isEmpty)
        stream.finishesAfterScript = true
        _ = await model.runOnce()

        XCTAssertEqual(stream.attachFloors, [903, 904])
        XCTAssertEqual(api.catchUpCursors, [899, 899])
        XCTAssertEqual(model.lastAppliedSeq, 904)
        XCTAssertEqual(model.machine.orderedRecords.map(\.id), (900...904).map { "s-\($0)" })
    }

    func testTailPageRestoresRunningTurnAndPrependFillsItsOriginalRow() async {
        let api = FakeFleetAPI()
        api.openResults = [.success(open(nextSeq: 901))]
        let interim = ConversationEvent(
            eventId: "interim-900", seq: 900, kind: .turnMessage,
            identity: TestEvent.identity(submissionId: "running"),
            payload: .turnMessage(TurnMessagePayload(text: "Working on it.", truncated: nil))
        )
        api.historyResults = [
            .success(page(events: [TestEvent.progress("running", seq: 899), interim],
                          nextAfterSeq: 900, hasMore: true)),
            .success(page(events: [TestEvent.text("running", seq: 897, text: "Please check."),
                                   TestEvent.started("running", seq: 898)], nextAfterSeq: 898))
        ]
        let stream = FakeConversationStream(scripts: [closingScript(nextSeq: 901)])
        let model = makeModel(api: api, stream: stream)
        _ = await model.runOnce()

        XCTAssertTrue(model.canStop)
        XCTAssertEqual(model.machine.record("running")?.interim.map(\.text), ["Working on it."])
        await model.loadOlderHistory()

        XCTAssertTrue(model.canStop)
        XCTAssertEqual(model.machine.entries, [.submission("running")])
        XCTAssertEqual(model.machine.record("running")?.text, "Please check.")
        XCTAssertEqual(model.machine.record("running")?.interim.map(\.text), ["Working on it."])
    }

    func testQuoteToInterimMessageIsOneShotSoTheCardCanCollapseAndTheTailCanFollow() async throws {
        let api = FakeFleetAPI()
        api.openResults = [.success(open(nextSeq: 903))]
        let interim = ConversationEvent(
            eventId: "mid", seq: 900, kind: .turnMessage,
            identity: TestEvent.identity(submissionId: "s"),
            payload: .turnMessage(TurnMessagePayload(text: "Working on it.", truncated: nil))
        )
        api.historyResults = [.success(page(
            events: [TestEvent.started("s", seq: 899), interim, TestEvent.final("s", seq: 902)],
            nextAfterSeq: 902
        ))]
        let model = makeModel(api: api, stream: FakeConversationStream(scripts: [closingScript(nextSeq: 903)]))
        _ = await model.runOnce()
        let record = try XCTUnwrap(model.machine.record("s"))

        model.jumpToQuote("mid")

        XCTAssertNil(model.highlightedEventID)
        XCTAssertEqual(model.scrollTargetEventID, "mid")
        XCTAssertFalse(model.canFollowLive)
        XCTAssertTrue(record.activityIsExpanded(manual: false, target: model.scrollTargetEventID))

        let revision = model.searchScrollRevision
        model.finishQuoteScroll(revision: revision)

        XCTAssertEqual(model.searchScrollRevision, revision, "clearing the quote must not jump to the bottom")
        XCTAssertNil(model.scrollTargetEventID)
        XCTAssertFalse(record.activityIsExpanded(manual: false, target: model.scrollTargetEventID))
        XCTAssertTrue(model.canFollowLive, "bottom geometry can restore following after the jump")
    }

    func testAFreshConversationAttachesAtZeroWithoutUnderflow() async {
        for nextSeq in [0, 1] {
            let api = FakeFleetAPI()
            api.openResults = [.success(open(nextSeq: nextSeq, retainedFloorSeq: 0))]
            let stream = FakeConversationStream(scripts: [closingScript(nextSeq: nextSeq)])
            let model = makeModel(api: api, stream: stream)

            _ = await model.runOnce()
            XCTAssertEqual(stream.attachFloors, [0])
        }
    }

    func testEveryAttachUsesAFloorDerivedFromItsOwnOpenResponse() async {
        let api = FakeFleetAPI()
        api.openResults = [
            .success(open(nextSeq: 900)),
            .success(open(nextSeq: 950))
        ]
        let stream = FakeConversationStream(scripts: [
            closingScript(code: 4500, nextSeq: 900),
            closingScript(code: 4409, nextSeq: 950)
        ])
        let model = makeModel(api: api, stream: stream)

        await model.run()

        XCTAssertEqual(stream.attachFloors, [899, 949])
    }

    // MARK: - Paging

    func testCatchUpPagesWhileHasMoreIsTrue() async {
        let api = FakeFleetAPI()
        api.catchUpResults = [
            .success(page(events: [TestEvent.started("s1", seq: 1)], nextAfterSeq: 1, hasMore: true)),
            .success(page(events: [TestEvent.progress("s1", seq: 2)], nextAfterSeq: 2, hasMore: true)),
            .success(page(events: [TestEvent.final("s1", seq: 3, merged: ["s1"])], nextAfterSeq: 3))
        ]
        let stream = FakeConversationStream(scripts: [closingScript()])
        let model = makeModel(api: api, stream: stream)

        _ = await model.runOnce()

        XCTAssertEqual(api.catchUpCursors, [0, 1, 2])
        XCTAssertTrue(model.machine.record("s1")?.state.isTerminal == true)
        XCTAssertEqual(model.lastAppliedSeq, 3)
    }

    func testAnEventOnTheStreamAndInCatchUpIsAppliedOnce() async {
        let shared = TestEvent.final("s1", seq: 41, merged: ["s1"], eventId: "shared-event")
        let api = FakeFleetAPI()
        api.catchUpResults = [.success(page(events: [shared], nextAfterSeq: 41))]
        let stream = FakeConversationStream(scripts: [closingScript([shared])])
        let model = makeModel(api: api, stream: stream)

        _ = await model.runOnce()

        XCTAssertEqual(model.machine.orderedRecords.compactMap(\.reply).count, 1)
    }

    func testReplyAttachmentsSurviveCatchUpAndStream() async throws {
        func reply(kind: String, seq: Int, type: String) throws -> ConversationEvent {
            let json = """
            {"protocol":"\(ProtocolVersion.current)","eventId":"\(kind)","seq":\(seq),"kind":"\(kind)",
             "identity":{"conversationId":"conversation-1","submissionId":"s1"},
             "payload":{"text":"","completion":"completed","mergedSubmissionIds":["s1"],"attachments":[
                 {"attachmentId":"\(kind)","kind":"file","contentType":"\(type)"}
             ]}}
            """
            return try ConversationEvent.decode(from: Data(json.utf8))
        }

        for finalOnStream in [false, true] {
            let final = try reply(kind: "turn.final", seq: finalOnStream ? 42 : 41, type: "video/mp4")
            let recovered = try reply(kind: "turn.recovered_answer", seq: finalOnStream ? 41 : 42, type: "audio/mpeg")
            let api = FakeFleetAPI()
            api.catchUpResults = [.success(page(
                events: [TestEvent.text("s1", seq: 40, text: "Send a file"), finalOnStream ? recovered : final],
                nextAfterSeq: 41
            ))]
            let stream = FakeConversationStream(scripts: [closingScript([finalOnStream ? final : recovered])])
            let model = makeModel(api: api, stream: stream)

            _ = await model.runOnce()

            XCTAssertEqual(model.machine.record("s1")?.reply?.attachments.map(\.presentation), [.video])
            let recoveredFiles = model.machine.entries.flatMap { entry -> [AttachmentDescriptor] in
                if case .recoveredAnswer(let answer) = entry { return answer.attachments }
                return []
            }
            XCTAssertEqual(recoveredFiles.map(\.presentation), [.audio])
        }
    }

    func testAGapIsRenderedAndNeverDropped() async {
        let api = FakeFleetAPI()
        api.catchUpResults = [
            .success(page(
                nextAfterSeq: 20,
                gap: CatchUpGap(fromSeq: 1, toSeq: 19, retainedFloorSeq: 20)
            ))
        ]
        let stream = FakeConversationStream(scripts: [closingScript()])
        let model = makeModel(api: api, stream: stream)

        _ = await model.runOnce()

        let gaps = model.machine.entries.filter {
            if case .systemLine(let line) = $0 { return line.kind == .replayGap }
            return false
        }
        XCTAssertEqual(gaps.count, 1, "silent history loss is the failure the person cannot detect")
    }

    // MARK: - Restored history

    func testAMultipageHistoryLargerThanTheStreamBufferRestoresEveryMessageOnce() async {
        // 80 submissions, four durable events each: 320 retained, well over the 256 slots the
        // stream's tail replays into — so the floor rule is exercised by the size that breaks it.
        let count = 80
        var history: [ConversationEvent] = []
        for index in 0..<count {
            let id = "durable-\(index)"
            let seq = index * 4 + 1
            history += [
                TestEvent.text(id, seq: seq, text: "Message \(index)"),
                TestEvent.accepted(id, .ran, seq: seq + 1),
                TestEvent.started(id, seq: seq + 2),
                TestEvent.final(id, seq: seq + 3, text: "Reply \(index)", merged: [id])
            ]
        }
        let nextSeq = history.count + 1
        let api = FakeFleetAPI()
        api.openResults = [.success(open(nextSeq: nextSeq, retainedFloorSeq: 1))]
        api.historyResults = [
            .success(page(events: Array(history.suffix(100)), nextAfterSeq: 320, hasMore: true)),
            .success(page(events: Array(history[120..<220]) + [history[219], history[220]],
                          nextAfterSeq: 220, hasMore: true)),
            .success(page(events: Array(history[20..<120]), nextAfterSeq: 120, hasMore: true)),
            .success(page(events: Array(history.prefix(20)), nextAfterSeq: 20))
        ]
        api.catchUpResults = [.success(page(nextAfterSeq: 320))]
        let live = Array(history.suffix(6)) + [
            TestEvent.text("durable-live", seq: nextSeq, text: "Said while reading")
        ]
        let stream = FakeConversationStream(scripts: [
            closingScript(live, code: 4409, nextSeq: nextSeq)
        ])
        let model = makeModel(api: api, stream: stream)

        await model.run()

        XCTAssertEqual(stream.attachFloors, [nextSeq - 1], "the live-tail floor, not a history cursor")
        XCTAssertEqual(stream.attaches.count, 1, "no reconnect loop")
        XCTAssertEqual(api.catchUpCursors, [320])
        XCTAssertEqual(api.historyCursors, [321])
        XCTAssertTrue(api.calls.contains(.history(conversationId: "conversation-1", beforeSeq: 321, limit: 100)))
        XCTAssertEqual(model.machine.orderedRecords.first?.id, "durable-55")
        let announcements = model.machine.pendingAnnouncements
        for _ in 0..<4 { await model.loadOlderHistory() }
        XCTAssertEqual(api.historyCursors, [321, 221, 121, 21])
        XCTAssertFalse(model.hasOlderHistory)
        XCTAssertEqual(model.lastAppliedSeq, 321)
        XCTAssertEqual(model.machine.pendingAnnouncements, announcements)
        let records = model.machine.orderedRecords
        XCTAssertEqual(records.map(\.id), (0..<count).map { "durable-\($0)" } + ["durable-live"])
        XCTAssertEqual(
            records.map { $0.text ?? "<unavailable>" },
            (0..<count).map { "Message \($0)" } + ["Said while reading"]
        )
        XCTAssertEqual(records.compactMap(\.reply).count, count, "no reply twice")
        XCTAssertTrue(api.submissions.isEmpty, "reading history sends nothing")
    }

    func testRestoredHistoryReadsTheSameOnReopenAndOnAFreshModelAndSendsNothing() async throws {
        let history = try ProtocolFixture.events("restored-human-text")
        let api = FakeFleetAPI()
        // The last scripted result repeats, so every read returns all of it again: a reopen and a
        // fresh model both see the whole history, overlapping what was already applied.
        api.catchUpResults = [.success(page(events: history, nextAfterSeq: 30))]

        let first = makeModel(api: api, stream: FakeConversationStream(scripts: [closingScript()]))
        _ = await first.runOnce()
        let restored = first.machine.orderedRecords
        XCTAssertEqual(restored.count, 6)
        XCTAssertEqual(restored.map(\.text).compactMap { $0 }.count, 5, "one is unavailable")

        _ = await first.runOnce()
        XCTAssertEqual(first.machine.orderedRecords, restored, "reopening adds nothing")

        // A model built from nothing — another phone, or this one after a relaunch.
        let fresh = makeModel(api: api, stream: FakeConversationStream(scripts: [closingScript()]))
        _ = await fresh.runOnce()
        XCTAssertEqual(fresh.machine.orderedRecords, restored)
        XCTAssertEqual(fresh.machine.entries, first.machine.entries)

        // The restored `outcome_unknown` keeps its explicit-only resend: with no send of this
        // device's behind it, there is nothing to send again.
        XCTAssertEqual(fresh.machine.record("durable-6")?.state, .outcomeUnknown(.attemptAbandoned))
        let again = await fresh.sendAgain(after: "durable-6")
        XCTAssertNil(again)
        XCTAssertTrue(api.submissions.isEmpty, "history was read three times and nothing was sent")
    }

    func testHistoryBeneathTheRetainedFloorKeepsItsRepliesWithTheirTextUnavailable() async {
        let api = FakeFleetAPI()
        api.catchUpResults = [
            .success(page(
                events: [
                    TestEvent.final("durable-legacy", seq: 20, text: "Kept.", merged: ["durable-legacy"])
                ],
                nextAfterSeq: 20,
                gap: CatchUpGap(fromSeq: 1, toSeq: 19, retainedFloorSeq: 20)
            ))
        ]
        let model = makeModel(api: api, stream: FakeConversationStream(scripts: [closingScript()]))

        _ = await model.runOnce()

        XCTAssertEqual(model.machine.entries.map(\.id), ["system:gap:20", "submission:durable-legacy"])
        XCTAssertNil(model.machine.record("durable-legacy")?.text)
        XCTAssertEqual(model.machine.record("durable-legacy")?.reply?.text, "Kept.")
    }

    // MARK: - A send and its durable row

    /// What a compatible server appends for one accepted submission, under its own id.
    private func durableTurn(
        at acceptedSeq: Int,
        text: String = "hello",
        endingWith terminal: ConversationEvent? = nil
    ) -> [ConversationEvent] {
        [
            TestEvent.text("durable-1", seq: acceptedSeq, text: text),
            TestEvent.accepted("durable-1", .ran, seq: acceptedSeq + 1),
            TestEvent.started("durable-1", seq: acceptedSeq + 2),
            terminal ?? TestEvent.final(
                "durable-1",
                seq: acceptedSeq + 3,
                text: "Hi.",
                merged: ["durable-1"]
            )
        ]
    }

    private func receipt(_ submissionId: String, acceptedSeq: Int?) -> SubmissionAcceptedResponse {
        SubmissionAcceptedResponse(
            submissionId: submissionId,
            acceptedSeq: acceptedSeq,
            protocolVersion: ProtocolVersion.current
        )
    }

    func testDeletionRetiresEchoWithoutSubmissionTextInEitherReceiptOrder() async throws {
        let deletion = try ConversationEvent.decode(from: Data("""
        {"kind":"event.deleted","eventId":"notice","seq":45,
         "payload":{"conversationId":"conversation-1","eventId":"missed","seq":41}}
        """.utf8))

        for receiptFirst in [true, false] {
            let api = FakeFleetAPI()
            api.submitResults = [.success(receipt("local-1", acceptedSeq: 41))]
            if !receiptFirst {
                // The retry returns the receipt only after the live deletion.
                api.submitResults.insert(.failure(FleetAPIError.transport("response lost")), at: 0)
            }
            api.catchUpResults = [
                .success(page(nextAfterSeq: 40)),
                .success(page(events: receiptFirst ? [deletion] : [], nextAfterSeq: receiptFirst ? 45 : 40))
            ]
            let stream = FakeConversationStream(scripts: [
                closingScript(), closingScript(receiptFirst ? [] : [deletion])
            ])
            let model = makeModel(api: api, stream: stream, identifiers: ["local-1", "key-1"])
            _ = await model.runOnce()
            _ = await model.send("hello")
            XCTAssertNotNil(model.machine.record("local-1"))
            _ = await model.runOnce()
            if !receiptFirst {
                XCTAssertNotNil(model.machine.record("local-1"), "no receipt yet to identify the echo")
                await model.retrySend(submissionId: "local-1")
            }
            XCTAssertEqual(model.lastAppliedSeq, 45)
            XCTAssertNil(model.machine.record("local-1"))
            XCTAssertTrue(model.machine.entries.isEmpty)
            var replay = model.machine
            replay.prependHistory([TestEvent.text("older", seq: 39, text: "hello")])
            XCTAssertEqual(replay.entries, [.submission("older")])
            XCTAssertNil(replay.record("local-1"))
        }
    }

    func testASendJoinsItsDurableRowWhenItsReceiptArrivesFirst() async {
        let api = FakeFleetAPI()
        api.submitResults = [.success(receipt("local-1", acceptedSeq: 41))]
        api.catchUpResults = [
            .success(page(nextAfterSeq: 40)),
            .success(page(events: durableTurn(at: 41), nextAfterSeq: 44))
        ]
        let stream = FakeConversationStream(scripts: [closingScript()])
        let model = makeModel(api: api, stream: stream, identifiers: ["local-1", "key-1"])

        _ = await model.runOnce()
        _ = await model.send("hello")
        XCTAssertEqual(model.machine.orderedRecords.map(\.id), ["local-1"])

        _ = await model.runOnce()

        XCTAssertEqual(model.machine.entries, [.submission("durable-1")], "one message, not two")
        XCTAssertEqual(model.machine.record("durable-1")?.text, "hello")
        XCTAssertEqual(model.machine.record("durable-1")?.reply?.text, "Hi.")
        XCTAssertEqual(api.submissions.count, 1)
    }

    func testARetryAfterALostResponseJoinsTheRowThatAlreadyArrivedWithTheSameIds() async {
        let api = FakeFleetAPI()
        api.submitResults = [
            .failure(FleetAPIError.transport("response lost")),
            .success(receipt("local-1", acceptedSeq: 41))
        ]
        api.catchUpResults = [
            .success(page(nextAfterSeq: 40)),
            .success(page(events: durableTurn(at: 41), nextAfterSeq: 44))
        ]
        let stream = FakeConversationStream(scripts: [closingScript()])
        let model = makeModel(api: api, stream: stream, identifiers: ["local-1", "key-1"])

        _ = await model.runOnce()
        _ = await model.send("hello")
        _ = await model.runOnce()

        // The request did land; nothing has said so yet. The send stays unconfirmed — not
        // matched to the row by its text, and not dropped.
        XCTAssertEqual(model.sendFailure, .notKnownToHaveHappened)
        XCTAssertEqual(model.machine.orderedRecords.map(\.id), ["local-1", "durable-1"])

        await model.retrySend(submissionId: "local-1")

        XCTAssertNil(model.sendFailure)
        XCTAssertEqual(model.machine.entries, [.submission("durable-1")])
        XCTAssertEqual(api.submissions.count, 2)
        XCTAssertEqual(api.submissions[1].submissionId, "local-1", "no new execution identifiers")
        XCTAssertEqual(api.submissions[1].idempotencyKey, "key-1")
    }

    func testAnAlreadyDurableRetryRetiresTheEchoWithoutInventingASeq() async {
        let api = FakeFleetAPI()
        api.submitResults = [
            .failure(FleetAPIError.transport("response lost")),
            .success(receipt("local-1", acceptedSeq: nil))
        ]
        api.catchUpResults = [
            .success(page(nextAfterSeq: 40)),
            .success(page(events: durableTurn(at: 41), nextAfterSeq: 44))
        ]
        let stream = FakeConversationStream(scripts: [closingScript()])
        let model = makeModel(api: api, stream: stream, identifiers: ["local-1", "key-1"])

        _ = await model.runOnce()
        _ = await model.send("hello")
        _ = await model.runOnce()
        await model.retrySend(submissionId: "local-1")

        XCTAssertNil(model.sendFailure, "a 202 is a success")
        XCTAssertEqual(model.machine.entries, [.submission("durable-1")])
        XCTAssertEqual(model.machine.localSubmissionId(for: "durable-1"), "durable-1")
    }

    func testSendAgainOnAJoinedRowSendsThisDevicesMessageAsANewSubmission() async {
        let api = FakeFleetAPI()
        api.submitResults = [
            .success(receipt("local-1", acceptedSeq: 41)),
            .success(receipt("local-2", acceptedSeq: 50))
        ]
        api.catchUpResults = [
            .success(page(nextAfterSeq: 40)),
            .success(page(
                events: durableTurn(
                    at: 41,
                    endingWith: TestEvent.outcomeUnknown("durable-1", seq: 44)
                ),
                nextAfterSeq: 44
            ))
        ]
        let stream = FakeConversationStream(scripts: [closingScript()])
        let model = makeModel(
            api: api,
            stream: stream,
            identifiers: ["local-1", "key-1", "local-2", "key-2"]
        )

        _ = await model.runOnce()
        _ = await model.send("hello")
        _ = await model.runOnce()
        XCTAssertEqual(model.machine.record("durable-1")?.state, .outcomeUnknown(.attemptAbandoned))

        // The row on screen is the durable one; the tap still reaches what this device sent.
        let again = await model.sendAgain(after: "durable-1")

        XCTAssertEqual(again?.submissionId, "local-2")
        XCTAssertEqual(api.submissions.map { $0.submissionId }, ["local-1", "local-2"])
        XCTAssertEqual(api.submissions.map { $0.idempotencyKey }, ["key-1", "key-2"])
        XCTAssertEqual(api.submissions.map { $0.text }, ["hello", "hello"])
        XCTAssertEqual(
            model.machine.record("durable-1")?.state,
            .outcomeUnknown(.attemptAbandoned),
            "still uncertain: a second send does not resolve the first"
        )
    }

    // MARK: - Limits

    func testTheClientNeverRequestsALimitAboveTheServerMaximum() async {
        let api = FakeFleetAPI()
        let limits = SessionLimits(
            inboundTextBytes: 32768,
            catchUpLimitDefault: 5000,
            catchUpLimitMax: 100,
            identifierMaxLength: 128,
            outboundBufferEvents: 256
        )
        let stream = FakeConversationStream(scripts: [closingScript()])
        let model = makeModel(api: api, stream: stream, limits: limits)

        _ = await model.runOnce()

        XCTAssertEqual(api.catchUpLimits, [100])
    }

    func testAnOverMaximumLimitIsSurfacedRatherThanRetriedIdentically() async {
        let api = FakeFleetAPI()
        api.catchUpResults = [
            .failure(FleetAPIError.refused(.unsupportedKind, status: 400, message: nil))
        ]
        let stream = FakeConversationStream(scripts: [closingScript()])
        let model = makeModel(api: api, stream: stream)

        _ = await model.runOnce()

        // The server does not clamp, by design, and clamping client-side would convert a
        // detectable fault into silent partial history.
        XCTAssertEqual(api.catchUpCursors.count, 1)
        XCTAssertTrue(model.clientDefects.contains("catchUp.limit"))
    }

    // MARK: - invalid_cursor

    func testAnInvalidCursorResetsToTheRecoveryFloorAndCatchesUpAgain() async {
        let api = FakeFleetAPI()
        api.openResults = [.success(open(nextSeq: 900, retainedFloorSeq: 20))]
        api.catchUpResults = [
            .failure(FleetAPIError.refused(.invalidCursor, status: 400, message: nil)),
            .success(page(nextAfterSeq: 30))
        ]
        let stream = FakeConversationStream(scripts: [closingScript(nextSeq: 900)])
        let model = makeModel(api: api, stream: stream)

        _ = await model.runOnce()

        XCTAssertEqual(api.catchUpCursors, [899, 19])
        XCTAssertEqual(model.invalidCursorRecoveries, 1, "never a silent continuation")
    }

    func testTheRecoveryFloorDoesNotUnderflowOnAFreshConversation() async {
        let api = FakeFleetAPI()
        api.openResults = [.success(open(nextSeq: 1, retainedFloorSeq: 0))]
        api.catchUpResults = [
            .failure(FleetAPIError.refused(.invalidCursor, status: 400, message: nil)),
            .success(page(nextAfterSeq: 0))
        ]
        let stream = FakeConversationStream(scripts: [closingScript(nextSeq: 1)])
        let model = makeModel(api: api, stream: stream)

        _ = await model.runOnce()

        XCTAssertEqual(api.catchUpCursors, [0, 0])
        XCTAssertTrue(
            model.clientDefects.isEmpty,
            "the guard is what stops the recovery attempt answering with a second invalid_cursor"
        )
    }

    // MARK: - The bounded buffer

    func testOverflowDiscardsTheBufferAndIssuesExactlyOneExtraRound() async {
        let limits = SessionLimits(
            inboundTextBytes: 32768,
            catchUpLimitDefault: 200,
            catchUpLimitMax: 1000,
            identifierMaxLength: 128,
            outboundBufferEvents: 4
        )
        let api = FakeFleetAPI()
        let stream = FakeConversationStream(scripts: [[
            .hello(FakeConversationStream.hello())
        ]])
        stream.finishesAfterScript = false

        var model: ConversationModel?

        // Frames only reach the buffer while a catch-up is genuinely in flight: once the client
        // is live it applies them directly. So they go on the wire from inside the catch-up call,
        // and the catch-up is held open until the overflow has actually happened — gated on the
        // observable count rather than on a guessed number of yields.
        var pushed = false
        api.onCatchUp = { _ in
            guard !pushed else { return }
            pushed = true
            stream.push(
                (1...5).map { .event(TestEvent.progress("s1", seq: $0)) }
                    + [.closed(code: 4409, reason: nil)],
                finishing: true
            )
        }
        api.catchUpGate = { !pushed || (model?.liveBufferOverflows ?? 0) > 0 }

        let created = makeModel(api: api, stream: stream, limits: limits)
        model = created
        _ = await created.runOnce()

        XCTAssertEqual(created.liveBufferOverflows, 1, "five frames overflowed a buffer of four")
        XCTAssertEqual(created.catchUpRounds, 2, "one initial round plus the one the overflow owes")
        XCTAssertEqual(
            api.catchUpCursors,
            [0, 0],
            "the extra round is issued from lastApplied, and the floor does not move, so it terminates"
        )
    }

    // MARK: - Sending

    func testARetriedSendReusesTheSameIdentifiers() async {
        let api = FakeFleetAPI()
        api.submitResults = [.failure(FleetAPIError.transport("dropped"))]
        let stream = FakeConversationStream(scripts: [closingScript()])
        let model = makeModel(api: api, stream: stream, identifiers: ["s-1", "k-1"])

        _ = await model.runOnce()
        let submission = await model.send("hello")
        XCTAssertEqual(model.sendFailure, .notKnownToHaveHappened)

        await model.retrySend(submissionId: try! XCTUnwrap(submission?.submissionId))

        // A non-2xx never means "did not happen"; it means "not known to have happened", and a
        // fresh id on retry is how one message becomes two turns.
        XCTAssertEqual(api.submissions.count, 2)
        XCTAssertEqual(api.submissions[0].submissionId, api.submissions[1].submissionId)
        XCTAssertEqual(api.submissions[0].idempotencyKey, api.submissions[1].idempotencyKey)
    }

    func testSendAgainIssuesNewIdentifiers() async {
        let api = FakeFleetAPI()
        let stream = FakeConversationStream(scripts: [closingScript()])
        let model = makeModel(
            api: api,
            stream: stream,
            identifiers: ["s-1", "k-1", "s-2", "k-2"]
        )

        _ = await model.runOnce()
        let first = await model.send("hello")
        let second = await model.sendAgain(after: try! XCTUnwrap(first?.submissionId))

        // The single exception to the reuse rule, and it exists only behind an explicit tap.
        XCTAssertEqual(first?.submissionId, "s-1")
        XCTAssertEqual(second?.submissionId, "s-2")
        XCTAssertNotEqual(first?.idempotencyKey, second?.idempotencyKey)
    }

    func testTheComposerBlocksTextOverTheByteLimitAndCountsBytesNotCharacters() async {
        let api = FakeFleetAPI()
        let stream = FakeConversationStream(scripts: [closingScript()])
        let model = makeModel(api: api, stream: stream)
        _ = await model.runOnce()

        // Four bytes per character, so the byte count is four times the character count. A
        // character-based check would let this through.
        let oversize = String(repeating: "🙂", count: 8193)
        XCTAssertEqual(oversize.utf8.count, 32772)
        XCTAssertGreaterThan(oversize.utf8.count, 32768)
        XCTAssertFalse(model.isWithinInboundLimit(oversize))

        let before = api.submissions.count
        let submission = await model.send(oversize)
        XCTAssertNil(submission)
        XCTAssertEqual(model.sendFailure, .tooLarge)
        XCTAssertEqual(api.submissions.count, before, "nothing is sent")
    }

    func testAServerSideTooLargeIsHandledWithoutDuplicatingTheSubmission() async {
        let api = FakeFleetAPI()
        api.submitResults = [
            .failure(FleetAPIError.refused(.payloadTooLarge, status: 413, message: nil))
        ]
        let stream = FakeConversationStream(scripts: [closingScript()])
        let model = makeModel(api: api, stream: stream)

        _ = await model.runOnce()
        _ = await model.send("within the local limit")

        XCTAssertEqual(model.sendFailure, .tooLarge)
        XCTAssertEqual(api.submissions.count, 1, "no retry, no duplicate")
    }

    func testAnIdempotencyConflictIsSurfacedRatherThanWorkedAround() async {
        let api = FakeFleetAPI()
        api.submitResults = [
            .failure(FleetAPIError.refused(.idempotencyConflict, status: 409, message: nil))
        ]
        let stream = FakeConversationStream(scripts: [closingScript()])
        let model = makeModel(api: api, stream: stream)

        _ = await model.runOnce()
        _ = await model.send("hello")

        XCTAssertEqual(model.sendFailure, .idempotencyConflict)
        XCTAssertTrue(model.clientDefects.contains("submission.idempotencyKey"))
        XCTAssertEqual(api.submissions.count, 1)
    }

    // MARK: - A failed open does not end the loop

    func testAFailedOpenRetriesRatherThanEndingTheReconnectLoop() async {
        // `openConversation` sets the connection state on its way out, so a cycle that inferred
        // "retryable" from that state afterwards could only ever answer one way — and one
        // transport error would leave the app permanently disconnected with no path back but
        // relaunching. The only caller is a view's `.task`.
        let api = FakeFleetAPI()
        api.openResults = [
            .failure(FleetAPIError.transport("dropped")),
            .success(open(nextSeq: 41)),
            .success(open(nextSeq: 41))
        ]
        let stream = FakeConversationStream(scripts: [
            closingScript(code: 4500),
            closingScript(code: 4409)
        ])
        let model = makeModel(api: api, stream: stream)

        await model.run()

        XCTAssertEqual(stream.attaches.count, 2, "the loop survived a failed open")
        XCTAssertEqual(model.connectionState, .superseded)
    }

    func testA503OnOpenRetriesRatherThanEndingTheReconnectLoop() async {
        let api = FakeFleetAPI()
        api.openResults = [
            .failure(FleetAPIError.refused(.runtimeBusy, status: 503, message: nil)),
            .success(open(nextSeq: 41))
        ]
        let stream = FakeConversationStream(scripts: [closingScript(code: 4409)])
        let model = makeModel(api: api, stream: stream)

        await model.run()

        XCTAssertEqual(stream.attaches.count, 1)
        XCTAssertEqual(model.connectionState, .superseded)
    }

    func testARateLimitedOpenWaitsTheNamedDelayAndThenRetries() async {
        let api = FakeFleetAPI()
        api.openResults = [
            .failure(FleetAPIError.rateLimited(retryAfterSeconds: 12)),
            .success(open(nextSeq: 41))
        ]
        let stream = FakeConversationStream(scripts: [closingScript(code: 4409)])

        var slept: [Double] = []
        let model = makeModel(api: api, stream: stream, recordSleep: { slept.append($0) })

        await model.run()

        XCTAssertEqual(slept.first, 12, "the delay the server named, not a backoff interval")
        XCTAssertEqual(stream.attaches.count, 1)
    }

    func testARefusalThatAskingAgainCannotChangeStopsTheLoop() async {
        let api = FakeFleetAPI()
        api.openResults = [
            .failure(FleetAPIError.refused(.conversationNotFound, status: 404, message: nil))
        ]
        let stream = FakeConversationStream(scripts: [closingScript(code: 4409)])
        let model = makeModel(api: api, stream: stream)

        await model.run()

        XCTAssertEqual(stream.attaches.count, 0)
        XCTAssertEqual(model.connectionState, .unavailable)
    }

    // MARK: - One thread per agent

    func testTheThreadIsOpenedAsMainWithThisModelsAgent() async {
        // "main" with the agent's name is the convention the dashboard shares: the same person
        // opening it from the browser gets the same conversation.
        let api = FakeFleetAPI()
        let stream = FakeConversationStream(scripts: [closingScript()])
        let model = makeModel(api: api, stream: stream)

        _ = await model.runOnce()

        XCTAssertEqual(
            api.calls.first { if case .openConversation = $0 { return true } else { return false } },
            .openConversation(externalRef: "main", agent: "agent-1", clientInstanceId: "instance-1")
        )
    }

    func testChatTurnedOffForTheAgentIsSaidAsItselfAndNotRetried() async {
        let api = FakeFleetAPI()
        api.openResults = [
            .failure(FleetAPIError.refused(.agentUnavailable, status: 409, message: nil))
        ]
        let stream = FakeConversationStream(scripts: [closingScript(code: 4409)])
        var slept: [Double] = []
        let model = makeModel(api: api, stream: stream, recordSleep: { slept.append($0) })

        await model.run()

        XCTAssertEqual(model.connectionState, .agentUnavailable)
        XCTAssertEqual(stream.attaches.count, 0)
        XCTAssertTrue(slept.isEmpty, "asking again cannot turn chat on, so nothing waits to")
        XCTAssertEqual(
            api.calls.filter { if case .openConversation = $0 { return true } else { return false } }.count,
            1
        )
    }

    func testTryingAgainAfterChatIsTurnedBackOnOpensTheThread() async {
        let api = FakeFleetAPI()
        api.openResults = [
            .failure(FleetAPIError.refused(.agentUnavailable, status: 409, message: nil)),
            .success(open(nextSeq: 41))
        ]
        let stream = FakeConversationStream(scripts: [closingScript(code: 4409)])
        let model = makeModel(api: api, stream: stream)

        await model.run()
        XCTAssertEqual(model.connectionState, .agentUnavailable)

        await model.resumeManually()

        XCTAssertEqual(stream.attaches.count, 1)
        XCTAssertEqual(model.connectionState, .superseded)
    }

    func testAMessageToAnAgentWhoseChatWasTurnedOffSaysSo() async {
        let api = FakeFleetAPI()
        api.submitResults = [
            .failure(FleetAPIError.refused(.agentUnavailable, status: 409, message: nil))
        ]
        let stream = FakeConversationStream(scripts: [closingScript()])
        let model = makeModel(api: api, stream: stream)

        _ = await model.runOnce()
        _ = await model.send("hello")

        XCTAssertEqual(model.sendFailure, .agentUnavailable)
        XCTAssertEqual(api.submissions.count, 1, "not retried: asking again cannot change it")
    }

    // MARK: - Close handling

    func testA4413MidSessionReconnectsAndCatchesUp() async {
        let api = FakeFleetAPI()
        let stream = FakeConversationStream(scripts: [
            closingScript([TestEvent.started("s1", seq: 41)], code: 4413),
            closingScript(code: 4409)
        ])
        let model = makeModel(api: api, stream: stream)

        await model.run()

        XCTAssertEqual(model.lastCloseAction, .disarm)
        XCTAssertEqual(stream.attaches.count, 2)
        XCTAssertGreaterThanOrEqual(api.catchUpCursors.count, 2, "the reconnect catches up")
    }

    func testA4413OnTheFirstFrameReattachesAtAFloorFromAFreshOpen() async {
        let api = FakeFleetAPI()
        api.openResults = [
            .success(open(nextSeq: 900)),
            .success(open(nextSeq: 1200))
        ]
        let stream = FakeConversationStream(scripts: [
            // No frame applied between hello and the close: the attach floor was wrong, not the
            // client slow. Reattaching at the same floor would loop forever.
            [.hello(FakeConversationStream.hello(nextSeq: 900)), .closed(code: 4413, reason: nil)],
            closingScript(code: 4409, nextSeq: 1200)
        ])
        let model = makeModel(api: api, stream: stream)

        await model.run()

        XCTAssertEqual(stream.attachFloors, [899, 1199])
        XCTAssertNotEqual(stream.attachFloors[0], stream.attachFloors[1])
    }

    func testSupersededCloseWinsOverDelayedCatchUpFailure() async {
        await assertCloseWinsOverDelayedCatchUpFailure(code: 4409, expected: .superseded)
    }

    func testForbiddenCloseWinsOverDelayedCatchUpFailure() async {
        await assertCloseWinsOverDelayedCatchUpFailure(code: 4403, expected: .notPermitted)
    }

    private func assertCloseWinsOverDelayedCatchUpFailure(
        code: Int, expected: ConversationModel.ConnectionState
    ) async {
        let api = FakeFleetAPI()
        api.catchUpResults = [
            .failure(FleetAPIError.transport("read interrupted")),
            .success(page(nextAfterSeq: 0))
        ]
        // A second attach terminates even if the regression is present.
        let stream = FakeConversationStream(scripts: [[.hello(FakeConversationStream.hello())]])
        stream.finishesAfterScript = false
        let model = makeModel(api: api, stream: stream)
        api.onCatchUp = { _ in stream.push([.closed(code: code, reason: nil)], finishing: true) }
        api.catchUpGate = { [weak model] in model?.lastCloseAction != nil }

        await model.run()

        XCTAssertEqual(api.catchUpCursors, [0])
        XCTAssertEqual(stream.attaches.count, 1)
        XCTAssertEqual(model.connectionState, expected)
    }

    func testA4409DisarmsAndPerformsNoFurtherAttempts() async {
        let api = FakeFleetAPI()
        let stream = FakeConversationStream(scripts: [closingScript(code: 4409)])
        let model = makeModel(api: api, stream: stream)

        await model.run()

        XCTAssertEqual(stream.attaches.count, 1, "zero reconnect attempts after a supersede")
        XCTAssertEqual(model.connectionState, .superseded)
    }

    func testA4403IsTerminalWithNoReconnect() async {
        let api = FakeFleetAPI()
        let stream = FakeConversationStream(scripts: [closingScript(code: 4403)])
        let model = makeModel(api: api, stream: stream)

        await model.run()

        XCTAssertEqual(stream.attaches.count, 1)
        XCTAssertEqual(model.connectionState, .notPermitted)
    }

    func testRoom4403RefreshesListAndDisarmsFurtherAttaches() async {
        let room = ConversationSummary(conversationId: "room-1", agent: "", externalRef: "",
                                       nextSeq: 1, kind: "room", title: "Planning")
        let api = FakeFleetAPI()
        api.conversationsResults = [.success(ConversationListResponse(conversations: [room]))]
        let stream = FakeConversationStream(scripts: [[.closed(code: 4403, reason: nil)]])
        let model = makeModel(api: api, stream: stream, room: room)
        var refreshes = 0
        model.onRoomUnavailable = { refreshes += 1 }

        await model.run()
        await model.run()

        XCTAssertEqual(stream.attaches.count, 1)
        XCTAssertEqual(model.connectionState, .notPermitted)
        XCTAssertTrue(model.roomUnavailable)
        XCTAssertEqual(refreshes, 1)
    }

    func testTokenExpiryMidStreamReconnectsAndRendersTheTerminalExactlyOnce() async {
        let terminal = TestEvent.final("s1", seq: 42, merged: ["s1"], eventId: "terminal-once")
        let api = FakeFleetAPI()
        api.catchUpResults = [
            .success(page(nextAfterSeq: 0)),
            // The reconnect's catch-up carries the terminal the dropped connection missed.
            .success(page(events: [TestEvent.started("s1", seq: 41), terminal], nextAfterSeq: 42))
        ]
        let stream = FakeConversationStream(scripts: [
            [.hello(FakeConversationStream.hello()), .closed(code: 4401, reason: nil)],
            // And the live stream repeats it, which dedupe absorbs.
            closingScript([terminal], code: 4409)
        ])
        let model = makeModel(api: api, stream: stream)

        await model.run()

        XCTAssertEqual(stream.attaches.count, 2)
        XCTAssertEqual(
            model.machine.orderedRecords.compactMap(\.reply).count,
            1,
            "the terminal is rendered exactly once, with no duplicate entry"
        )
        XCTAssertGreaterThanOrEqual(api.mintCallCount, 1)
    }

    // MARK: - Cursor

    func testTheCursorIsWrittenWithReadNeverAboveDelivered() async {
        let api = FakeFleetAPI()
        api.catchUpResults = [.success(page(nextAfterSeq: 30))]
        let stream = FakeConversationStream(scripts: [closingScript()])
        let model = makeModel(api: api, stream: stream)

        _ = await model.runOnce()

        let cursors = api.calls.compactMap { call -> (Int, Int?)? in
            if case .cursor(_, let delivered, let read) = call { return (delivered, read) }
            return nil
        }
        XCTAssertFalse(cursors.isEmpty)
        for (delivered, read) in cursors {
            XCTAssertLessThanOrEqual(read ?? 0, delivered)
        }
    }
}

import Foundation
import XCTest
@testable import Phleet

final class ActivityFeedTests: XCTestCase {
    private func cardJSON(_ id: Int64, rev: Int, status: String) -> String {
        """
        {"id":\(id),"kind":"turn","origin":"relay","agent":"planner","sender":"builder","title":null,
         "status":"\(status)","lastStep":"Read","stepCount":3,"rev":\(rev),"namespace":"example",
         "workflowId":"review","runId":"run-1","startedAt":"2026-12-25T19:00:00+00:00",
         "updatedAt":"2026-12-25T19:00:04.1234567+00:00","endedAt":null}
        """
    }

    private func item(_ id: Int64, rev: Int, status: String) throws -> ActivityItem {
        try JSONDecoder().decode(ActivityItem.self, from: Data(cardJSON(id, rev: rev, status: status).utf8))
    }

    func testDecodesAnExactServerPageAndSocketFrame() throws {
        let json = cardJSON(4_000_000_000, rev: 3, status: "running")
        let page = try JSONDecoder().decode(ActivityPage.self, from: Data("""
        {"items":[\(json)],"nextBefore":4000000000}
        """.utf8))
        XCTAssertEqual(page.nextBefore, 4_000_000_000)
        XCTAssertEqual(page.items.first?.lastStep, "Read")
        XCTAssertEqual(page.items.first?.sender, "builder")
        XCTAssertNil(page.items.first?.title)
        XCTAssertEqual(ActivityFrame.decode(Data("""
        {"type":"item","item":\(json)}
        """.utf8)), page.items.first.map(ActivityFrame.item))
        XCTAssertNil(ActivityFrame.decode(Data(#"{"type":"future"}"#.utf8)))
    }

    func testReconnectReplacesMissingActiveCardsAndKeepsOnlyNewerFrames() throws {
        var state = ActivityFeedState(query: ActivityQuery())
        state.replace(active: [try item(20, rev: 1, status: "running")], feed: [], nextBefore: nil)
        XCTAssertEqual(state.pinned.map(\.id), [20])

        state.replace(active: [try item(25, rev: 5, status: "running")],
                      feed: [try item(21, rev: 3, status: "done")], nextBefore: 21)
        state.apply(try item(25, rev: 4, status: "failed"))
        XCTAssertEqual(state.pinned.map(\.id), [25])
        XCTAssertNil(state.cards[20])

        state.apply(try item(25, rev: 6, status: "failed"))
        XCTAssertTrue(state.pinned.isEmpty)
        XCTAssertEqual(state.feed.map(\.id), [25, 21])
    }

    func testExpandedStepsAppendBySequenceAndIgnoreAnOlderSnapshot() throws {
        var detail = ActivityDetail()
        func page(_ rev: Int, from seq: Int) throws -> ActivityStepsPage {
            try JSONDecoder().decode(ActivityStepsPage.self, from: Data("""
            {"item":\(cardJSON(25, rev: rev, status: "running")),
             "steps":[{"seq":\(seq),"kind":"tool","text":"Read","truncated":false,"at":"2026-12-25T19:00:00+00:00"}],
             "turns":[],"nextAfter":null}
            """.utf8))
        }
        detail.apply(try page(4, from: 0))
        detail.apply(try page(5, from: 1))
        detail.apply(try page(3, from: 2))
        XCTAssertEqual(detail.steps.map(\.seq), [0, 1])
        XCTAssertEqual(detail.item?.rev, 5)
    }

    @MainActor
    func testReconnectReadsPastOldPageCountToFindTheOfflineCompletion() async throws {
        let client = ReconnectingActivityReader()
        let running = try item(101, rev: 1, status: "running")
        let completed = try item(101, rev: 2, status: "done")
        let old = try (102...200).reversed().map { try item(Int64($0), rev: 1, status: "done") }
        let newer = try item(201, rev: 1, status: "done")
        client.readPage = { [unowned client] filter, before in
            if filter == .active {
                return ActivityPage(items: client.opens == 1 ? [running] : [], nextBefore: nil)
            }
            if client.opens == 1 { return ActivityPage(items: old + [running], nextBefore: 101) }
            if before == nil { return ActivityPage(items: [newer] + old, nextBefore: 102) }
            XCTAssertEqual(before, 102)
            return ActivityPage(items: [completed], nextBefore: nil)
        }
        let model = ActivityModel(client: client)
        let run = Task { await model.follow(ActivityQuery()) }
        defer { run.cancel(); client.disconnect() }
        guard await reached({ !model.refreshing }) else { return XCTFail("Initial feed did not load") }
        XCTAssertEqual(model.state.pinned.map(\.id), [101])
        client.disconnect()

        guard await reached({ client.opens == 2 && !model.refreshing }) else {
            return XCTFail("Reconnect did not complete")
        }
        XCTAssertTrue(model.state.pinned.isEmpty)
        XCTAssertEqual(model.state.feed.first, newer)
        XCTAssertEqual(model.state.feed.last, completed)
    }

    @MainActor
    func testDelayedOldExpansionCannotBlockTheBufferedTerminalStepRead() async throws {
        let client = ReconnectingActivityReader()
        let running = try item(7, rev: 1, status: "running")
        let completed = try item(7, rev: 2, status: "done")
        let first = ActivityStep(seq: 0, kind: "tool", text: "Read", truncated: false, at: running.startedAt)
        let last = ActivityStep(seq: 1, kind: "result", text: "Done", truncated: false, at: running.updatedAt)
        client.readPage = { _, _ in ActivityPage(items: [running], nextBefore: nil) }
        client.bufferedOnReconnect = completed
        let oldPage = ActivityStepsPage(item: running, steps: [first], turns: [], nextAfter: nil)
        let finalPage = ActivityStepsPage(item: completed, steps: [last], turns: [], nextAfter: nil)
        var delayed: CheckedContinuation<ActivityStepsPage, Never>?
        client.readSteps = { [unowned client] id, after in
            XCTAssertEqual(id, running.id)
            if client.opens == 1 {
                return await withCheckedContinuation { delayed = $0 }
            }
            return after == -1 ? oldPage : finalPage
        }
        let model = ActivityModel(client: client)
        let run = Task { await model.follow(ActivityQuery()) }
        defer { delayed?.resume(returning: oldPage); run.cancel(); client.disconnect() }
        guard await reached({ !model.refreshing }) else { return XCTFail("Initial feed did not load") }
        let expansion = Task { await model.setExpanded(running.id, true) }
        guard await reached({ delayed != nil }) else { return XCTFail("Initial detail request did not start") }
        client.disconnect()

        guard await reached({ model.details[running.id]?.item?.rev == completed.rev }) else {
            return XCTFail("The buffered terminal did not read the final step while the old request was pending")
        }
        XCTAssertEqual(model.details[running.id]?.steps, [first, last])
        delayed?.resume(returning: oldPage)
        delayed = nil
        await expansion.value
        XCTAssertEqual(model.details[running.id]?.steps, [first, last])
    }

    private func step(_ id: Int64, _ seq: Int, kind: String = "tool", status: String = "running") -> ActivityStreamEntry {
        ActivityStreamEntry(
            itemId: id, seq: seq, kind: kind, text: "Read", truncated: false,
            at: "2026-01-01T00:00:00Z", agent: "planner", itemKind: "turn",
            origin: "relay", status: status, title: nil, namespace: nil, workflowId: nil, runId: nil
        )
    }

    func testDecodesStepFramesAndDeduplicatesChronologicallyByCompositeIdentity() throws {
        let first = step(1, 0)
        let second = step(2, 0, kind: "result")
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(second), encoding: .utf8))
        XCTAssertEqual(ActivityFrame.decode(Data("""
        {"type":"step","step":\(json)}
        """.utf8)), .step(second))
        XCTAssertNil(ActivityFrame.decode(Data("""
        {"type":"future","step":\(json)}
        """.utf8)))

        var state = ActivityStreamState(query: ActivityQuery())
        state.append(ActivityStreamPage(entries: [second, first], nextBefore: "opaque"), cards: [:])
        state.apply(second, card: nil)
        XCTAssertEqual(state.chronological.map(\.id), [first.id, second.id])
        XCTAssertEqual(state.nextBefore, "opaque")
    }

    func testWorkingStripCombinesBusyAgentsAndRunningCardsOncePerAgent() throws {
        let busy = FleetAgent(agentName: "Planner", displayName: "Planner", effectiveStatus: "busy", avatarVersion: "0123456789ab")
        let busyOnly = FleetAgent(agentName: "builder", currentTask: "Build", effectiveStatus: "busy")
        let idle = FleetAgent(agentName: "idle", effectiveStatus: "idle")
        let running = try item(1, rev: 1, status: "running")
        let alsoRunning = try item(2, rev: 1, status: "running")
        let strip = WorkingAgent.list(cards: [running, alsoRunning], agents: [busy, busyOnly, idle])
        XCTAssertEqual(strip.map(\.id), ["builder", "Planner"])
        XCTAssertEqual(strip.map(\.doing), ["Build", "Read"])
        XCTAssertEqual(strip.last?.avatarVersion, "0123456789ab")
        XCTAssertNotNil(strip.last?.since)
        XCTAssertTrue(ActivityQuery(agent: strip.last?.id).matches(running))
        XCTAssertFalse(ActivityQuery(agent: strip.first?.id).matches(running))
    }

    @MainActor
    func testLoadingOlderReplaysLateResultAndRemovalFromActiveAfterPageMerge() async throws {
        let reader = ReconnectingActivityReader()
        let running = try item(1, rev: 1, status: "running")
        let done = try item(1, rev: 2, status: "done")
        let newest = step(2, 2)
        let pendingPage = ActivityStreamPage(entries: [step(1, 0), step(2, 0)], nextBefore: "older")
        let lateResult = step(2, 1, kind: "result")
        var pending: CheckedContinuation<ActivityStreamPage, Never>?
        reader.readPage = { _, _ in ActivityPage(items: [running], nextBefore: nil) }
        reader.readStream = { query, before in
            XCTAssertEqual(query.filter, .active)
            if let before {
                XCTAssertEqual(before, "cursor+opaque")
                return await withCheckedContinuation { pending = $0 }
            }
            return ActivityStreamPage(entries: [newest], nextBefore: "cursor+opaque")
        }
        let model = ActivityModel(client: reader)
        let follow = Task { await model.follow(ActivityQuery(filter: .active), mode: .stream) }
        defer { pending?.resume(returning: pendingPage); follow.cancel(); reader.disconnect() }
        guard await reached({ !model.refreshing }) else { return XCTFail("Stream did not open") }

        let load = Task { await model.loadMore() }
        guard await reached({ pending != nil }) else { return XCTFail("Older page did not start") }
        reader.emit(.step(lateResult))
        reader.emit(.item(done))
        await Task.yield()
        pending?.resume(returning: pendingPage)
        pending = nil
        await load.value

        let expected = [step(2, 0).id, lateResult.id, newest.id]
        guard await reached({ model.stream.chronological.map(\.id) == expected }) else {
            return XCTFail("Late result or status frame was lost")
        }
        XCTAssertEqual(model.stream.nextBefore, "older")
    }

    @MainActor
    func testErrorsBackfillsAStoredToolWhenOnlyAnUnknownItemFrameArrives() async throws {
        for bufferDuringSnapshot in [false, true] {
            let reader = ReconnectingActivityReader()
            let running = try item(7, rev: 1, status: "running")
            let unknown = try item(7, rev: 2, status: "unknown")
            let stored = ActivityStep(seq: 0, kind: "tool", text: "Read", truncated: false, at: running.startedAt)
            reader.readPage = { _, _ in ActivityPage(items: [running], nextBefore: nil) }
            reader.readStream = { [unowned reader] query, before in
                XCTAssertEqual(query.filter, .errors)
                XCTAssertNil(before)
                if bufferDuringSnapshot { reader.emit(.item(unknown)) }
                return ActivityStreamPage(entries: [], nextBefore: nil)
            }
            reader.readSteps = { id, after in
                XCTAssertEqual(id, unknown.id)
                XCTAssertEqual(after, -1)
                return ActivityStepsPage(item: unknown, steps: [stored], turns: [], nextAfter: nil)
            }

            let model = ActivityModel(client: reader)
            let follow = Task { await model.follow(ActivityQuery(filter: .errors), mode: .stream) }
            defer { follow.cancel(); reader.disconnect() }
            guard await reached({ !model.refreshing }) else { return XCTFail("Errors stream did not open") }
            if !bufferDuringSnapshot {
                XCTAssertTrue(model.stream.chronological.isEmpty)
                reader.emit(.item(unknown)) // No step frame: the tool was stored while running.
            }
            let expected = ActivityStreamEntry(step: stored, card: unknown)
            guard await reached({ model.stream.chronological == [expected] }) else {
                return XCTFail("Stored tool was not backfilled")
            }
            XCTAssertNil(model.stream.nextBefore, "backfill must not change the stream cursor")
        }
    }

    @MainActor
    func testStreamRESTPreservesTheOpaqueCursorAndOwnerHeaders() async throws {
        let origin = try XCTUnwrap(URL(string: "https://activity.example.invalid"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ActivityStreamProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let credential = DeviceCredential(origin: origin.absoluteString, deviceId: "device",
                                          deviceSecret: "test-secret", clientInstanceId: "test")
        let tokens = AccessTokenHolder(credentialStore: InMemoryCredentialStore(credential: credential)) { _ in
            MintTokenResponse(accessToken: "test-bearer", expiresInSeconds: 900)
        }
        let client = ActivityClient(tokens: tokens, connection: ControlConnection(origin: origin, serviceToken: nil),
                                    session: session)
        let query = ActivityQuery(filter: .relays, agent: "planner")
        let first = try await client.stream(query, before: nil)
        XCTAssertEqual(first.entries.first?.itemId, 4_000_000_000)
        XCTAssertEqual(first.nextBefore, "opaque+cursor/&")
        let older = try await client.stream(query, before: first.nextBefore)
        XCTAssertTrue(older.entries.isEmpty)
        XCTAssertNil(older.nextBefore)
    }

    @MainActor
    private func reached(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @MainActor
    func testMemberIsRefusedBeforeAnyFeedStepsOrSocketRequest() async throws {
        let origin = try XCTUnwrap(URL(string: "https://activity.example.invalid"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ActivityMemberProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let credential = DeviceCredential(origin: origin.absoluteString, deviceId: "device",
                                          deviceSecret: "test-secret", clientInstanceId: "test")
        let tokens = AccessTokenHolder(credentialStore: InMemoryCredentialStore(credential: credential)) { _ in
            MintTokenResponse(accessToken: "test-bearer", expiresInSeconds: 900)
        }
        var reported: SessionRole?
        let client = ActivityClient(tokens: tokens, connection: ControlConnection(origin: origin, serviceToken: nil),
                                    session: session, onSessionRole: { reported = $0 })

        for operation in [
            { try await client.checkOwner() },
            { _ = try await client.page(ActivityQuery()) },
            { _ = try await client.stream(ActivityQuery(), before: "opaque") },
            { _ = try await client.steps(1, after: -1) },
            { _ = try await client.open() }
        ] as [() async throws -> Void] {
            do {
                try await operation()
                XCTFail("The member should be refused")
            } catch ActivityAccessError.notOwner {
                XCTAssertEqual(reported, .member)
            }
        }
    }
}

@MainActor
private final class ReconnectingActivityReader: ActivityReading {
    var opens = 0
    var readPage: (ActivityFilter, Int64?) -> ActivityPage = { _, _ in
        ActivityPage(items: [], nextBefore: nil)
    }
    var readSteps: ((Int64, Int) async -> ActivityStepsPage)?
    var readStream: ((ActivityQuery, String?) async -> ActivityStreamPage)?
    var bufferedOnReconnect: ActivityItem?
    private var continuation: AsyncThrowingStream<ActivityFrame, Error>.Continuation?

    func open() async throws -> ActivitySocket {
        opens += 1
        let (frames, continuation) = AsyncThrowingStream<ActivityFrame, Error>.makeStream()
        self.continuation = continuation
        if opens == 2, let bufferedOnReconnect { continuation.yield(.item(bufferedOnReconnect)) }
        return ActivitySocket(frames: frames, close: { continuation.finish() })
    }

    func checkOwner() async throws {}

    func emit(_ frame: ActivityFrame) { continuation?.yield(frame) }

    func disconnect() { continuation?.finish() }

    func stream(_ query: ActivityQuery, before: String?) async throws -> ActivityStreamPage {
        guard let readStream else { throw URLError(.resourceUnavailable) }
        return await readStream(query, before)
    }

    func page(_ query: ActivityQuery, before: Int64?) async throws -> ActivityPage {
        readPage(query.filter, before)
    }

    func steps(_ id: Int64, after: Int) async throws -> ActivityStepsPage {
        guard let readSteps else { throw URLError(.resourceUnavailable) }
        return await readSteps(id, after)
    }
}

private final class ActivityMemberProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.path == "/api/auth/session",
              request.value(forHTTPHeaderField: "Authorization") == "Bearer test-bearer" else {
            XCTFail("Attempted an Activity request without owner confirmation")
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"signedIn":true,"role":"member"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}


private final class ActivityStreamProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-bearer")
        let body: String
        if url.path == "/api/auth/session" {
            body = #"{"signedIn":true,"role":"owner"}"#
        } else {
            XCTAssertEqual(url.path, "/api/activity/stream")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertTrue(query.contains(URLQueryItem(name: "filter", value: "relays")))
            XCTAssertTrue(query.contains(URLQueryItem(name: "agent", value: "planner")))
            XCTAssertTrue(query.contains(URLQueryItem(name: "limit", value: "100")))
            if let before = query.first(where: { $0.name == "before" }) {
                XCTAssertEqual(before.value, "opaque+cursor/&")
                XCTAssertTrue(url.absoluteString.contains("%2B"))
                body = #"{"entries":[],"nextBefore":null}"#
            } else {
                body = """
                {"entries":[{"itemId":4000000000,"seq":2,"kind":"tool","text":"Read","truncated":false,
                "at":"2026-01-01T00:00:00Z","agent":"planner","itemKind":"turn","origin":"relay","status":"running"}],
                "nextBefore":"opaque+cursor/&"}
                """
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

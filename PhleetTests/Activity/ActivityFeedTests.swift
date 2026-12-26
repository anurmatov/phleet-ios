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
        """.utf8)), page.items.first)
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
        let client = ActivityClient(tokens: tokens, connection: ControlConnection(origin: origin, serviceToken: nil),
                                    session: session)

        for operation in [
            { try await client.checkOwner() },
            { _ = try await client.page(ActivityQuery()) },
            { _ = try await client.steps(1, after: -1) },
            { _ = try await client.open() }
        ] as [() async throws -> Void] {
            do {
                try await operation()
                XCTFail("The member should be refused")
            } catch ActivityAccessError.notOwner {
                // The test transport's only successful path is the session check.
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
    var bufferedOnReconnect: ActivityItem?
    private var continuation: AsyncThrowingStream<ActivityItem, Error>.Continuation?

    func open() async throws -> ActivitySocket {
        opens += 1
        let (frames, continuation) = AsyncThrowingStream<ActivityItem, Error>.makeStream()
        self.continuation = continuation
        if opens == 2, let bufferedOnReconnect { continuation.yield(bufferedOnReconnect) }
        return ActivitySocket(frames: frames, close: { continuation.finish() })
    }

    func disconnect() { continuation?.finish() }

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

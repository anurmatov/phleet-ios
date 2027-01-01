import XCTest
@testable import Phleet

final class MessageForwardingTests: XCTestCase {
    func testForwardedSubmissionSplitsNoteAndSurvivesReplayUntilDeletion() throws {
        let event = try ConversationEvent.decode(from: Data(#"""
        {"eventId":"e","seq":4,"kind":"submission.text","identity":{"submissionId":"s"},
         "payload":{"text":"Check?\n\nBuild passed","forwarded":{"fromKind":"agent","fromName":"agent1","note":"Check?"}}}
        """#.utf8))
        var machine = TurnStateMachine()
        machine.apply(event)
        let record = try XCTUnwrap(machine.record("s"))
        let forward = try XCTUnwrap(record.forwarded)
        XCTAssertEqual(forward.fromName, "agent1")
        XCTAssertEqual(forward.note, "Check?")
        XCTAssertEqual(forward.body(try XCTUnwrap(record.text)), "Build passed")
        XCTAssertEqual(forward.body("Check?"), "")
        XCTAssertEqual(forward.body(""), "")
        XCTAssertEqual(forward.body("Check? later"), "Check? later")
        machine.deleteMessage("e")
        machine.prependHistory([event])
        XCTAssertNil(machine.record("s")?.forwarded)
        XCTAssertNil(machine.record("s")?.text)
    }

    func testOptionalForwardMetadataDoesNotLoseWordsOrFiles() throws {
        for metadata in ["null", "4", #"{"fromName":" "}"#, #"{"fromKind":"user","fromName":"Sam","note":3}"#] {
            let event = try ConversationEvent.decode(from: Data("""
            {"eventId":"e","kind":"submission.text","payload":{"text":"","attachments":[{"attachmentId":"a"}],
             "forwarded":\(metadata)}}
            """.utf8))
            guard case .submissionText(let payload) = event.payload else { return XCTFail() }
            XCTAssertEqual(payload.text, "")
            XCTAssertEqual(payload.attachments.first?.attachmentId, "a")
            XCTAssertNil(payload.forwarded?.note)
            XCTAssertEqual(payload.forwarded?.fromName, metadata.contains("Sam") ? "Sam" : nil)
        }
    }

    func testForwardRequestAndRefusals() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ForwardProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let api = URLSessionFleetAPIClient(session: session, serviceToken: nil)
        let origin = try XCTUnwrap(URL(string: "https://chat.example.invalid"))
        func send(_ destination: String, note: String) async throws -> SubmissionAcceptedResponse {
            let body = ForwardBody(submissionId: "s_1", sourceConversationId: "src", sourceEventId: "e", note: note)
            return try await api.forward(origin: origin, accessToken: "test", conversationId: destination, body: body)
        }
        let receipt = try await send("room", note: " Check this \n")
        XCTAssertEqual(receipt.acceptedSeq, 9)
        for (code, status) in ForwardProtocol.errors {
            do {
                _ = try await send(code, note: "  ")
                XCTFail("Expected refusal")
            } catch let error as FleetAPIError {
                XCTAssertEqual(error, .refused(ProtocolErrorCode(rawValue: code), status: status, message: nil))
            }
        }
    }

    @MainActor
    func testRetryKeepsIDUntilNoteOrDestinationChanges() async {
        let almostFull = String(repeating: "a", count: 999)
        XCTAssertEqual(MessageForwarding.limitedNote(almostFull + "😀"), almostFull)
        XCTAssertEqual(MessageForwarding.limitedNote(almostFull + "bc"), almostFull + "b")
        let state = MessageForwarding()
        state.source = .init(id: "e", conversationID: "src", preview: "Hello", attachmentCount: 1)
        state.target = .agent("agent1")
        var requests: [ForwardBody] = []
        for attempt in 0...3 {
            if attempt == 2 { state.note = "Please check" }
            if attempt == 3 { state.target = .room("room") }
            let task = state.send(resolve: { _ in "destination" }, valid: { true }) { _, body in
                requests.append(body)
                if attempt < 3 { throw FleetAPIError.transport("offline") }
            }
            XCTAssertTrue(state.isSending)
            XCTAssertNil(state.send(resolve: { _ in "duplicate" }, valid: { true }, post: { _, _ in XCTFail() }))
            await task?.value
            if attempt < 3 {
                XCTAssertNotNil(state.failure)
                XCTAssertNotNil(state.source)
            }
        }
        XCTAssertEqual(requests.count, 4)
        XCTAssertEqual(requests.first, requests.dropFirst().first)
        XCTAssertEqual(Set(requests.map(\.submissionId)).count, 3)
        XCTAssertTrue(state.confirmed)
        XCTAssertNil(state.source)
    }

    @MainActor
    func testDisappearanceOrSourceDeletionWhileOpeningPreventsPost() async {
        for disappears in [true, false] {
            let state = MessageForwarding()
            state.source = .init(id: "e", conversationID: "src", preview: "Hello", attachmentCount: 0)
            state.target = .agent("agent1")
            var deleted = false
            let task = state.send { _ in
                if disappears { state.clear() } else { deleted = true }
                return "opened"
            } valid: {
                !deleted
            } post: { _, _ in
                XCTFail("Must not forward after dismissal or deletion")
            }
            await task?.value
            XCTAssertNil(state.source)
            XCTAssertFalse(state.isSending)
            XCTAssertFalse(state.confirmed)
        }
    }
}

private final class ForwardProtocol: URLProtocol {
    static let errors = [
        "event_not_found": 404, "conversation_not_found": 404, "agent_unavailable": 409,
        "attachment_gone": 410, "attachment_limit": 409, "payload_too_large": 413,
        "idempotency_conflict": 409, "internal": 507
    ]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let target = url.deletingLastPathComponent().lastPathComponent
        XCTAssertEqual(url.path, "/v1/conversations/\(target)/forwards")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test")
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 512)
            while true {
                let n = stream.read(&buffer, maxLength: 512)
                if n <= 0 { break }
                data.append(contentsOf: buffer.prefix(n))
            }
        }
        var expected = ["protocol": ProtocolVersion.current, "submissionId": "s_1",
                        "sourceConversationId": "src", "sourceEventId": "e"]
        if target == "room" { expected["note"] = "Check this" }
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: data), expected)
        let code = Self.errors[target]
        let body = code == nil
            ? #"{"protocol":"fleet.conversation.v1","submissionId":"s_1","acceptedSeq":9}"#
            : "{\"code\":\"\(target)\"}"
        let response = HTTPURLResponse(url: url, statusCode: code ?? 202, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

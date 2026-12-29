import XCTest
@testable import Phleet

final class MessageDeletionTransportTests: XCTestCase {
    func testDeleteRequestAndRefusals() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MessageDeletionProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let api = URLSessionFleetAPIClient(session: session, serviceToken: nil)
        let origin = try XCTUnwrap(URL(string: "https://chat.example.invalid"))
        func delete(_ id: String) async throws {
            try await api.deleteMessage(origin: origin, accessToken: "test-token",
                                        conversationId: "room-1", eventId: id)
        }
        try await delete("message-1")
        try await delete("gone")
        do {
            try await delete("other")
            XCTFail("A forbidden message must stay visible")
        } catch FleetAPIError.refused(.unauthorized, 403, _) {}
        do {
            try await delete("missing")
            XCTFail("A missing conversation is not an already-deleted message")
        } catch FleetAPIError.refused(.conversationNotFound, 404, _) {}
    }
}

private final class MessageDeletionProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        XCTAssertNil(request.httpBody)
        XCTAssertNil(url.query)
        XCTAssertEqual(url.deletingLastPathComponent().path, "/v1/conversations/room-1/events")
        let status: Int
        let body: String
        switch url.lastPathComponent {
        case "message-1": (status, body) = (204, "")
        case "gone": (status, body) = (404, #"{"code":"event_not_found"}"#)
        case "other": (status, body) = (403, #"{"code":"unauthorized"}"#)
        case "missing": (status, body) = (404, #"{"code":"conversation_not_found"}"#)
        default: (status, body) = (400, "")
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: Data(body.utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

import XCTest
@testable import Phleet

final class ReactionTransportTests: XCTestCase {
    func testMutationRoutesAndAuthoritativeSnapshot() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReactionURLProtocol.self]
        let api = URLSessionFleetAPIClient(session: URLSession(configuration: configuration), serviceToken: nil)
        let origin = try XCTUnwrap(URL(string: "https://server.invalid"))
        let added = try await api.setReaction(origin: origin, accessToken: "sample", conversationId: "room-1",
                                              eventId: "message-1", emoji: "👍", add: true)
        XCTAssertEqual(added.reactions.first?.actors.first?.id, "person-1")
        XCTAssertEqual(added.reactionsAsOfSeq, 6)
        let removed = try await api.setReaction(origin: origin, accessToken: "sample", conversationId: "room-1",
                                                eventId: "message-1", emoji: "👍", add: false)
        XCTAssertTrue(removed.reactions.isEmpty)
        XCTAssertEqual(removed.reactionsAsOfSeq, 7)
    }
}

private final class ReactionURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(url.path, "/v1/conversations/room-1/events/message-1/reactions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sample")
        let response: String
        if request.httpMethod == "PUT" {
            XCTAssertNil(url.query)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            response = """
            {"protocol":"fleet.conversation.v1","eventId":"message-1","reactionsAsOfSeq":6,
             "reactions":[{"emoji":"👍","actors":[{"kind":"user","id":"person-1","name":"Reader"}]}]}
            """
        } else {
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertTrue(url.absoluteString.contains("%F0%9F%91%8D"))
            XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                           [URLQueryItem(name: "emoji", value: "👍")])
            response = #"{"protocol":"fleet.conversation.v1","eventId":"message-1","reactions":[],"reactionsAsOfSeq":7}"#
        }
        let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                   headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

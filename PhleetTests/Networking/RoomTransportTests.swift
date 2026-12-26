import XCTest
@testable import Phleet

final class RoomTransportTests: XCTestCase {
    func testRoomMutationsAndTargetedStopUseExpectedRoutes() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RoomURLProtocol.self]
        let api = URLSessionFleetAPIClient(session: URLSession(configuration: configuration), serviceToken: nil)
        let origin = try XCTUnwrap(URL(string: "https://server.invalid"))
        let body = RoomBody(title: "Planning", memberIds: ["person-1"], agentNames: ["agent-1"])

        let created = try await api.saveRoom(origin: origin, accessToken: "sample", id: nil, body: body)
        XCTAssertEqual(created.room.id, "room-1")
        let edited = try await api.saveRoom(origin: origin, accessToken: "sample", id: created.room.id, body: body)
        XCTAssertEqual(edited.room.title, "Planning")
        try await api.muteRoom(origin: origin, accessToken: "sample", id: edited.room.id,
                               body: MuteRoomBody(muted: true))
        let stopped = try await api.cancel(
            origin: origin, accessToken: "sample", conversationId: edited.room.id,
            body: CancelBody(scope: .current, agent: "agent-1", targetSubmissionId: "s1")
        )
        XCTAssertEqual(stopped.protocolVersion, ProtocolVersion.current)
        try await api.closeRoom(origin: origin, accessToken: "sample", id: edited.room.id)
    }
}

private final class RoomURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sample")

        let status: Int
        let response: String?
        switch (request.httpMethod, url.path) {
        case ("POST", "/v1/rooms"), ("PATCH", "/v1/rooms/room-1"):
            status = request.httpMethod == "POST" ? 201 : 200
            response = """
            {"protocol":"fleet.conversation.v1","room":{"conversationId":"room-1","kind":"room","title":"Planning"}}
            """
        case ("PUT", "/v1/rooms/room-1/mute"), ("DELETE", "/v1/rooms/room-1"):
            status = 204
            response = nil
        case ("POST", "/v1/conversations/room-1:cancel"):
            status = 202
            response = #"{"protocol":"fleet.conversation.v1","accepted":true}"#
        default:
            XCTFail("Unexpected room request")
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }

        let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                   headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        if let response { client?.urlProtocol(self, didLoad: Data(response.utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

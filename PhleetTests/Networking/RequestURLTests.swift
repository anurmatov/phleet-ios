import XCTest
@testable import Phleet

/// The access token appears in no URL anywhere.
///
/// Asserted against the real URL builders rather than against a double: the doubles are handed
/// the token as a parameter and never build a URL at all, so asserting on them would prove
/// nothing about the code that ships.
final class RequestURLTests: XCTestCase {

    private let origin = URL(string: "https://server.invalid")!
    private let token = "a-token-value-that-must-never-reach-a-url"

    private var routeURLs: [URL] {
        get throws {
            [
                try URLSessionFleetAPIClient.routeURL(origin: origin, path: "/v1/session"),
                try URLSessionFleetAPIClient.routeURL(origin: origin, path: "/v1/conversations"),
                try URLSessionFleetAPIClient.routeURL(
                    origin: origin,
                    path: "/v1/conversations/conversation-1/events",
                    query: [
                        URLQueryItem(name: "afterSeq", value: "10"),
                        URLQueryItem(name: "limit", value: "200")
                    ]
                ),
                try URLSessionFleetAPIClient.routeURL(
                    origin: origin,
                    path: "/v1/conversations/conversation-1/submissions"
                ),
                try URLSessionFleetAPIClient.routeURL(
                    origin: origin,
                    path: "/v1/conversations/conversation-1/cursor"
                )
            ]
        }
    }

    func testNoRouteURLCarriesTheToken() throws {
        for url in try routeURLs {
            XCTAssertFalse(
                url.absoluteString.contains(token),
                "\(url.path) must carry the token in a header, never in a URL"
            )
            XCTAssertNil(url.user)
            XCTAssertNil(url.password)
            XCTAssertNil(url.fragment)
        }
    }

    func testTheStreamURLCarriesTheClientInstanceIdAndNotTheToken() throws {
        let url = try XCTUnwrap(
            URLSessionConversationStream.streamURL(
                origin: origin,
                conversationId: "conversation-1",
                clientInstanceId: "instance-1",
                afterSeq: 899
            )
        )
        let components = try XCTUnwrap(
            URLComponents(url: url, resolvingAgainstBaseURL: false)
        )
        let query = Dictionary(
            uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value) }
        )

        // Required on the upgrade, and validated before anything else server-side.
        XCTAssertEqual(query["clientInstanceId"], "instance-1")
        XCTAssertEqual(query["afterSeq"], "899")
        XCTAssertFalse(url.absoluteString.contains(token))
        XCTAssertEqual(components.scheme, "wss")
    }

    func testTheCatchUpURLSendsBothParametersExplicitly() throws {
        let url = try URLSessionFleetAPIClient.routeURL(
            origin: origin,
            path: "/v1/conversations/conversation-1/events",
            query: [
                URLQueryItem(name: "afterSeq", value: "0"),
                URLQueryItem(name: "limit", value: "200")
            ]
        )
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let names = (components.queryItems ?? []).map(\.name)

        XCTAssertEqual(names, ["afterSeq", "limit"])
    }

    func testHistorySendsOnlyTheBackwardCursorAndLimit() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HistoryURLProtocol.self]
        let transport = URLSession(configuration: configuration)
        defer { transport.invalidateAndCancel() }
        let api = URLSessionFleetAPIClient(session: transport, serviceToken: nil)
        let page = try await api.history(
            origin: origin, accessToken: "sample", conversationId: "conversation-1",
            beforeSeq: 42, limit: 100
        )
        XCTAssertEqual(page.nextAfterSeq, 41)
        XCTAssertTrue(page.hasMore)
        XCTAssertNil(page.gap)
    }

    func testConversationSearchEncodesSpecialCharactersAndPaginates() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SearchURLProtocol.self]
        let transport = URLSession(configuration: configuration)
        defer { transport.invalidateAndCancel() }
        let api = URLSessionFleetAPIClient(session: transport, serviceToken: nil)
        let page = try await api.searchConversation(
            origin: origin, accessToken: "sample", conversationId: "thread",
            query: "a + & # 🧭", beforeSeq: 50, limit: 20
        )
        XCTAssertEqual(page.matches.first?.eventId, "event-49")
        XCTAssertEqual(page.matches.first?.snippet, "Preview")
        XCTAssertTrue(page.hasMore)
        let window = try await api.window(
            origin: origin, accessToken: "sample", conversationId: "thread", aroundSeq: 49, limit: 100
        )
        XCTAssertEqual(window.nextAfterSeq, 51)
        XCTAssertEqual(window.hasOlder, true)
        XCTAssertEqual(window.hasNewer, false)
        let byID = try await api.window(
            origin: origin, accessToken: "sample", conversationId: "thread", aroundEventId: "event-49", limit: 50
        )
        XCTAssertEqual(byID, window)
    }

    func testAChatRequestCarriesTheTokenAndTheProxysServiceTokenInHeadersOnly() throws {
        let url = try URLSessionFleetAPIClient.routeURL(origin: origin, path: "/v1/conversations")
        let request = URLSessionFleetAPIClient.request(
            url: url,
            method: "POST",
            accessToken: token,
            serviceToken: AccessServiceToken(clientId: "client-id-1", clientSecret: "client-secret-1")
        )

        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + token)
        // The chat service is behind the same address and the same proxy as the orchestrator.
        XCTAssertEqual(
            request.value(forHTTPHeaderField: ControlRequest.accessClientIdHeader),
            "client-id-1"
        )
        XCTAssertEqual(
            request.value(forHTTPHeaderField: ControlRequest.accessClientSecretHeader),
            "client-secret-1"
        )
        let target = try XCTUnwrap(request.url?.absoluteString)
        for secret in [token, "client-id-1", "client-secret-1"] {
            XCTAssertFalse(target.contains(secret))
        }
    }

    func testAChatRequestWithNoProxySendsNoServiceTokenHeaders() throws {
        let request = URLSessionFleetAPIClient.request(
            url: try URLSessionFleetAPIClient.routeURL(origin: origin, path: "/v1/session"),
            method: "GET",
            accessToken: token,
            serviceToken: nil
        )
        XCTAssertNil(request.value(forHTTPHeaderField: ControlRequest.accessClientIdHeader))
        XCTAssertNil(request.value(forHTTPHeaderField: ControlRequest.accessClientSecretHeader))
        XCTAssertEqual(request.httpMethod, "GET")
    }

    func testAnOriginWithAPathKeepsIt() throws {
        let nested = URL(string: "https://server.invalid/fleet/")!
        let url = try URLSessionFleetAPIClient.routeURL(origin: nested, path: "/v1/session")
        XCTAssertEqual(url.path, "/fleet/v1/session")
    }
}

private final class HistoryURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sample")
        XCTAssertEqual(url.path, "/v1/conversations/conversation-1/events")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, [
            URLQueryItem(name: "beforeSeq", value: "42"), URLQueryItem(name: "limit", value: "100")
        ])
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(
            #"{"protocol":"fleet.conversation.v1","events":[],"gap":null,"nextAfterSeq":41,"hasMore":true}"#.utf8
        ))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class SearchURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sample")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let body: String
        switch url.path {
        case "/v1/conversations/thread/search":
            XCTAssertTrue(url.absoluteString.contains("%2B"))
            XCTAssertEqual(query, [
                URLQueryItem(name: "q", value: "a + & # 🧭"),
                URLQueryItem(name: "limit", value: "20"),
                URLQueryItem(name: "beforeSeq", value: "50")
            ])
            body = #"{"protocol":"fleet.conversation.v1","matches":[{"seq":49,"eventId":"event-49","kind":"submission.text","snippet":"Preview"}],"hasMore":true}"#
        case "/v1/conversations/thread/events":
            let byID = query.last?.value == "50"
            XCTAssertEqual(query, [
                byID ? URLQueryItem(name: "aroundEventId", value: "event-49") : URLQueryItem(name: "aroundSeq", value: "49"),
                URLQueryItem(name: "limit", value: byID ? "50" : "100")
            ])
            body = #"{"protocol":"fleet.conversation.v1","events":[],"nextAfterSeq":51,"hasOlder":true,"hasNewer":false}"#
        default:
            XCTFail("Unexpected route")
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

import XCTest
@testable import Phleet

final class LinkPreviewTransportTests: XCTestCase {
    func testDecodesTheUnversionedResponseAndEncodesTheSharedURL() async throws {
        let api = makeClient()
        let origin = try XCTUnwrap(URL(string: "https://server.invalid"))
        let url = try XCTUnwrap(URL(string: "https://example.invalid/story?tag=a+b&mode=full"))
        let preview = await api.linkPreview(origin: origin, accessToken: "sample", url: url)
        XCTAssertEqual(preview?.url, url)
        XCTAssertEqual(preview?.canonicalUrl?.absoluteString, "https://example.invalid/story")
        XCTAssertEqual(preview?.title, "Example")
        XCTAssertEqual(preview?.description, "Summary")
        XCTAssertEqual(preview?.siteName, "Source")
        XCTAssertEqual(preview?.imageUrl?.absoluteString, "https://example.invalid/photo.jpg")
    }

    func testNoContentErrorsAndInvalidJSONAreSilent() async throws {
        let api = makeClient()
        let origin = try XCTUnwrap(URL(string: "https://server.invalid"))
        for scenario in ["empty", "refused", "offline", "malformed"] {
            let url = try XCTUnwrap(URL(string: "https://example.invalid/\(scenario)"))
            let preview = await api.linkPreview(origin: origin, accessToken: "sample", url: url)
            XCTAssertNil(preview, scenario)
        }
    }

    private func makeClient() -> URLSessionFleetAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PreviewURLProtocol.self]
        return URLSessionFleetAPIClient(session: URLSession(configuration: configuration), serviceToken: nil)
    }
}

private final class PreviewURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let route = request.url!
        let query = URLComponents(url: route, resolvingAgainstBaseURL: false)?.queryItems
        let shared = query?.first?.value ?? ""
        XCTAssertEqual(route.path, "/v1/link-preview")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sample")
        XCTAssertEqual(query?.map(\.name), ["url"])

        let status: Int
        let body: String
        switch URL(string: shared)?.lastPathComponent {
        case "story":
            XCTAssertEqual(shared, "https://example.invalid/story?tag=a+b&mode=full")
            XCTAssertTrue(route.absoluteString.contains("a%2Bb"))
            status = 200
            body = """
            {"url":"\(shared)","canonicalUrl":"https://example.invalid/story","title":"Example",
             "description":"Summary","siteName":"Source","imageUrl":"https://example.invalid/photo.jpg"}
            """
        case "empty":
            status = 204
            body = ""
        case "refused":
            status = 401
            body = ""
        case "offline":
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        default:
            status = 200
            body = "not JSON"
        }
        let response = HTTPURLResponse(url: route, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

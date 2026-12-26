import XCTest
import UIKit
@testable import Phleet

@MainActor
final class AvatarAndGIFTests: XCTestCase {
    private let origin = URL(string: "https://server.invalid")!

    func testMotionPreferenceStartsAtFrameZeroAndAllowsExplicitPlayback() throws {
        let frames = try XCTUnwrap(GIFFrames(ScriptedBackend.mediaGIF))
        XCTAssertEqual(frames.count, 2)
        XCTAssertNotNil(frames.frame(0, maxPixels: 12))
        XCTAssertNotNil(frames.frame(1, maxPixels: 12))
        var playback = GIFPlayback(reduceMotion: true)
        XCTAssertFalse(playback.isPlaying)
        playback.toggle()
        XCTAssertTrue(playback.isPlaying)
        playback.toggle()
        XCTAssertFalse(playback.isPlaying)
        playback.updateReduceMotion(false)
        XCTAssertTrue(playback.isPlaying)
        playback.updateReduceMotion(true)
        XCTAssertFalse(playback.isPlaying)
    }

    func testScriptedGIFIsAvailableThroughBothHistoryAndCatchUp() async throws {
        let backend = ScriptedBackend(scriptedMedia: true)
        let opened = try await backend.openConversation(
            origin: origin, accessToken: "sample", externalRef: "main",
            agent: "agent-1", clientInstanceId: "instance"
        )
        let history = try await backend.history(
            origin: origin, accessToken: "sample", conversationId: opened.conversationId,
            beforeSeq: opened.nextSeq, limit: 1
        )
        let catchUp = try await backend.catchUp(
            origin: origin, accessToken: "sample", conversationId: opened.conversationId,
            afterSeq: opened.nextSeq - 2, limit: 1
        )
        XCTAssertEqual(catchUp.events, history.events)
        XCTAssertEqual(catchUp.nextAfterSeq, opened.nextSeq - 1)
        let event = try XCTUnwrap(catchUp.events.first)
        guard case .submissionText(let payload) = event.payload else { return XCTFail("missing GIF message") }
        XCTAssertEqual(payload.attachments.first?.contentType, "image/gif")

        let atHead = try await backend.catchUp(
            origin: origin, accessToken: "sample", conversationId: opened.conversationId,
            afterSeq: catchUp.nextAfterSeq, limit: 1
        )
        XCTAssertTrue(atHead.events.isEmpty)
        XCTAssertEqual(atHead.nextAfterSeq, catchUp.nextAfterSeq)
    }

    func testAuthenticatedRoomAvatarRevalidatesAndEvictsOnSignOut() async throws {
        let bytes = Data([1, 2, 3])
        var requests: [URLRequest] = []
        let store = makeStore { request in
            requests.append(request)
            let status = requests.count == 1 ? 200 : 304
            return (status == 200 ? bytes : Data(), Self.response(request, status: status, etag: "\"one\""))
        }
        let locator = AvatarLocator(id: "person-1", kind: "user", version: "0123456789ab", roomID: "room-1")
        await store.load(locator)
        await store.load(locator)
        XCTAssertEqual(store.data(for: locator), bytes)
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Authorization") }, ["Bearer sample", "Bearer sample"])
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "CF-Access-Client-Id"), "proxy-id")
        XCTAssertEqual(requests.first?.url?.path, "/v1/conversations/room-1/avatars/user/person-1")
        XCTAssertEqual(requests.first?.url?.query, "v=0123456789ab")
        XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"one\"")
        store.evict()
        await store.load(locator)
        XCTAssertNil(store.data(for: locator))
        XCTAssertEqual(requests.count, 2)
    }

    func testProfileResizesAndUsesAuthenticatedRawPutThenDelete() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let source = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 400), format: format)
            .pngData { context in
                UIColor.blue.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 800, height: 400))
            }
        let jpeg = try XCTUnwrap(ImagePreparation.avatarJPEG(from: source))
        XCTAssertLessThanOrEqual(jpeg.count, 512 * 1024)
        XCTAssertEqual(UIImage(data: jpeg)?.cgImage?.width, 256)
        XCTAssertEqual(UIImage(data: jpeg)?.cgImage?.height, 128)
        var requests: [URLRequest] = []
        let store = makeStore { request in
            requests.append(request)
            let upload = request.httpMethod == "PUT"
            return (upload ? Data(#"{"avatarVersion":"0123456789ab"}"#.utf8) : Data(),
                    Self.response(request, status: upload ? 200 : 204))
        }
        let version = try await store.updateProfile(jpeg: jpeg)
        XCTAssertEqual(version, "0123456789ab")
        let removed = try await store.updateProfile(jpeg: nil)
        XCTAssertNil(removed)
        XCTAssertEqual(requests.map(\.httpMethod), ["PUT", "DELETE"])
        XCTAssertEqual(requests.map { $0.url?.path }, ["/api/avatars/me", "/api/avatars/me"])
        XCTAssertEqual(requests.first?.httpBody, jpeg)
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "Content-Type"), "image/jpeg")
        XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer sample")
    }

    private func makeStore(send: @escaping (URLRequest) async throws -> (Data, URLResponse)) -> AvatarStore {
        let credential = DeviceCredential(origin: origin.absoluteString, deviceId: "device",
                                          deviceSecret: "sample-secret", clientInstanceId: "instance")
        let tokens = AccessTokenHolder(credentialStore: InMemoryCredentialStore(credential: credential),
                                       clock: TestClock()) { _ in
            MintTokenResponse(accessToken: "sample", expiresInSeconds: 900)
        }
        return AvatarStore(origin: origin, tokens: tokens,
                           serviceToken: AccessServiceToken(clientId: "proxy-id", clientSecret: "proxy-secret"),
                           send: send)
    }

    private static func response(_ request: URLRequest, status: Int, etag: String? = nil) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                        headerFields: etag.map { ["ETag": $0] })!
    }
}

import Observation
import XCTest
import UIKit
@testable import Phleet

@MainActor
final class AvatarAndGIFTests: XCTestCase {
    private let origin = URL(string: "https://server.invalid")!

    /// Set and read on the main actor only.
    private final class Flag: @unchecked Sendable {
        var isSet = false
    }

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

    func testAuthenticatedRoomAvatarIsReadOncePerVersionAndEvictedOnSignOut() async throws {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 4)).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        }
        var requests: [URLRequest] = []
        let store = makeStore { request in
            requests.append(request)
            return (picture, Self.response(request, status: 200))
        }
        let locator = AvatarLocator(id: "person-1", kind: "user", version: "0123456789ab", roomID: "room-1")
        XCTAssertNil(store.image(for: locator))
        await store.load(locator)
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer sample")
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "CF-Access-Client-Id"), "proxy-id")
        XCTAssertEqual(requests.first?.url?.path, "/v1/conversations/room-1/avatars/user/person-1")
        XCTAssertEqual(requests.first?.url?.query, "v=0123456789ab")
        XCTAssertEqual(store.data(for: locator), picture)
        let image = try XCTUnwrap(store.image(for: locator))

        // A version already here is neither asked for nor announced to the views showing it.
        let redrawn = Flag()
        withObservationTracking {
            _ = store.image(for: locator)
        } onChange: {
            redrawn.isSet = true
        }
        await store.load(locator)
        XCTAssertFalse(redrawn.isSet, "a hit redraws every avatar")
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(store.image(for: locator) === image, "the picture was decoded again")

        store.evict()
        await store.load(locator)
        XCTAssertNil(store.image(for: locator))
        XCTAssertNil(store.data(for: locator))
        XCTAssertEqual(requests.count, 1)
    }

    func testANewAvatarVersionIsReadAndBytesThatAreNoPictureAreNotAskedForAgain() async {
        var requests = 0
        let store = makeStore { request in
            requests += 1
            return (Data([1, 2, 3]), Self.response(request, status: 200))
        }
        var locator = AvatarLocator(id: "person-1", kind: "user", version: "one")
        await store.load(locator)
        await store.load(locator)
        XCTAssertEqual(requests, 1)
        XCTAssertNotNil(store.data(for: locator))
        XCTAssertNil(store.image(for: locator))

        locator.version = "two"
        XCTAssertNil(store.data(for: locator), "an old picture stood in for a new version")
        await store.load(locator)
        XCTAssertEqual(requests, 2)
    }

    func testTheAvatarLeastRecentlyShownIsTheOneDropped() async {
        let store = makeStore { request in (Data([1]), Self.response(request, status: 200)) }
        func locator(_ index: Int) -> AvatarLocator {
            AvatarLocator(id: "person-\(index)", kind: "user", version: "one")
        }
        for index in 0..<48 { await store.load(locator(index)) }
        await store.load(locator(0))
        await store.load(locator(48))
        XCTAssertNotNil(store.data(for: locator(0)))
        XCTAssertNil(store.data(for: locator(1)))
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

    private static func response(_ request: URLRequest, status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
    }
}

import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import Phleet

@MainActor
final class SharedItemsTests: XCTestCase {
    private func sampleImage() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }

    func testImageObjectAndRawData() async throws {
        let image = sampleImage()
        let object = NSItemProvider(item: image, typeIdentifier: UTType.image.identifier)
        let objectBytes = await SharedItems.imageData(from: object)
        XCTAssertNotNil(UIImage(data: try XCTUnwrap(objectBytes)))

        let png = try XCTUnwrap(image.pngData())
        let data = NSItemProvider(item: png as NSData, typeIdentifier: UTType.png.identifier)
        let rawBytes = await SharedItems.imageData(from: data)
        XCTAssertEqual(rawBytes, png)
    }

    func testImageURLAndFileURLProvider() async throws {
        let png = try XCTUnwrap(sampleImage().pngData())
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: file) }
        try png.write(to: file)

        let image = NSItemProvider(item: file as NSURL, typeIdentifier: UTType.image.identifier)
        let imageBytes = await SharedItems.imageData(from: image)
        XCTAssertEqual(imageBytes, png)

        let fileProvider = NSItemProvider(item: file as NSURL, typeIdentifier: UTType.fileURL.identifier)
        let fileBytes = await SharedItems.fileImageData(from: fileProvider)
        XCTAssertEqual(fileBytes, png)
    }

    func testEmptyImageRepresentationFallsBackToFileURLWithoutSkipping() async throws {
        let png = try XCTUnwrap(sampleImage().pngData())
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: file) }
        try png.write(to: file)

        let provider = NSItemProvider(item: file as NSURL, typeIdentifier: UTType.fileURL.identifier)
        provider.registerDataRepresentation(forTypeIdentifier: UTType.image.identifier, visibility: .all) { completion in
            completion(Data(), nil)
            return nil
        }
        let model = ShareModel(actions: QuickActions(
            credentialStore: InMemoryCredentialStore(credential: .fixture),
            controlAPI: FakeControlAPI(),
            makeChatAPI: { _ in FakeFleetAPI() },
            newIdentifier: { "share-test" }
        ))

        await SharedItems.load(providers: [provider], into: model)

        XCTAssertEqual(model.images.count, 1)
        XCTAssertEqual(model.skippedImageCount, 0)
    }

    func testSharedGIFPrefersOriginalBytesAndUploadsAsGIF() async {
        let gif = ScriptedBackend.mediaGIF
        let provider = NSItemProvider(item: sampleImage(), typeIdentifier: UTType.image.identifier)
        provider.registerDataRepresentation(forTypeIdentifier: UTType.gif.identifier, visibility: .all) { completion in
            completion(gif, nil)
            return nil
        }
        let chat = FakeFleetAPI()
        let model = gifModel(chat: chat)
        await model.loadAgents()

        await SharedItems.load(providers: [provider], into: model)
        XCTAssertEqual(model.images, [gif])
        await model.send()

        XCTAssertEqual(model.sending, .sent(agentName: "Agent One"))
        XCTAssertEqual(chat.reservedFiles.map(\.contentType), ["image/gif"])
        XCTAssertEqual(chat.reservedFiles.map(\.fileName), ["image.gif"])
        XCTAssertEqual(chat.uploadedFiles.map(\.contentType), ["image/gif"])
        XCTAssertEqual(chat.uploadedFiles.map(\.data), [gif])
    }

    func testOversizedSharedGIFIsRejectedBeforeConversionOrUpload() async {
        let oversized = ScriptedBackend.mediaGIF + Data(count: ImagePreparation.maxBytes)
        let provider = NSItemProvider(item: oversized as NSData, typeIdentifier: UTType.gif.identifier)
        let chat = FakeFleetAPI()
        let model = gifModel(chat: chat)
        await model.loadAgents()
        let recipientLookupCalls = chat.calls

        await SharedItems.load(providers: [provider], into: model)
        XCTAssertTrue(model.skippedOversizedGIF)
        XCTAssertTrue(model.images.isEmpty)
        XCTAssertFalse(model.canSend)
        await model.send()
        XCTAssertEqual(chat.calls, recipientLookupCalls, "rejecting the GIF must not open, upload or submit")
    }

    private func gifModel(chat: FakeFleetAPI) -> ShareModel {
        let control = FakeControlAPI()
        control.chatAgentsResult = .success(ChatAgentList(
            available: true, agents: [ChatAgent(agentName: "agent-1", displayName: "Agent One")]
        ))
        return ShareModel(actions: QuickActions(
            credentialStore: InMemoryCredentialStore(credential: .fixture),
            controlAPI: control,
            makeChatAPI: { _ in chat },
            newIdentifier: { "share-test" }
        ), prepareImage: { _ in
            XCTFail("Original GIF data must not be converted to JPEG")
            return nil
        })
    }

    func testEmptyUnreadableAndNonImageItems() async {
        let empty = NSItemProvider(item: NSData(), typeIdentifier: UTType.image.identifier)
        let emptyBytes = await SharedItems.imageData(from: empty)
        XCTAssertNil(emptyBytes)

        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        let unreadable = NSItemProvider(item: missing as NSURL, typeIdentifier: UTType.fileURL.identifier)
        let unreadableBytes = await SharedItems.fileImageData(from: unreadable)
        XCTAssertEqual(unreadableBytes, Data(), "recognized images that cannot be read count as skipped")

        let text = missing.deletingPathExtension().appendingPathExtension("txt")
        let nonImage = NSItemProvider(item: text as NSURL, typeIdentifier: UTType.fileURL.identifier)
        let nonImageBytes = await SharedItems.fileImageData(from: nonImage)
        XCTAssertNil(nonImageBytes)
    }
}

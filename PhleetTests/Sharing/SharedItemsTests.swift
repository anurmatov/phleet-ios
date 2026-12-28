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
        XCTAssertEqual(model.skippedCount, 0)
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

    // MARK: - Several photos, Live Photos and videos

    /// Two red frames of 64 by 64, H.264 in an MP4.
    private static let movie = Data(base64Encoded:
        "AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAAMJbW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAAZAAAQAAAQAA"
            + "AAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAA"
            + "Alh0cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAAZAAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAA"
            + "AAAAAAAAAAAAAABAAAAAAEAAAABAAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAAGQAAAAAAABAAAAAAHQbWRpYQAAACBtZGhk"
            + "AAAAAAAAAAAAAAAAAAAoAAAAEABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAABe21p"
            + "bmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAATtzdGJsAAAAu3N0c2QA"
            + "AAAAAAAAAQAAAKthdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAEAAQABIAAAASAAAAAAAAAABDExhdmMgbGlieDI2NAAAAAAA"
            + "AAAAAAAAAAAAAAAAAAAAGP//AAAAMWF2Y0MBQsAK/+EAGGdCwAqmERCbARAAAAMAEAAAAwCg8SJhGAEABmjIQg8sgAAAABBwYXNw"
            + "AAAAAQAAAAEAAAAUYnRydAAAAAAAAAOYAAADmAAAABhzdHRzAAAAAAAAAAEAAAACAAAIAAAAABRzdHNzAAAAAAAAAAEAAAABAAAA"
            + "HHN0c2MAAAAAAAAAAQAAAAEAAAACAAAAAQAAABxzdHN6AAAAAAAAAAAAAAACAAAAJAAAAAoAAAAUc3RjbwAAAAAAAAABAAADOQAA"
            + "AD11ZHRhAAAANW1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAACGlsc3QAAAAIZnJlZQAAADZtZGF0"
            + "AAAAIGWIggIeIxQABQljgACPrHAAFhCTk5OuuuuuuuuuuuvAAAAABkGaHA/wjA=="
    )!

    /// What a video becomes here, in place of an export.
    private static let prepared = Data("prepared".utf8)

    private func makeModel(
        prepareVideo: @escaping (URL) async throws -> Data = { _ in SharedItemsTests.prepared }
    ) -> ShareModel {
        ShareModel(actions: QuickActions(
            credentialStore: InMemoryCredentialStore(credential: .fixture),
            controlAPI: FakeControlAPI(),
            makeChatAPI: { _ in FakeFleetAPI() },
            newIdentifier: { "share-test" }
        ), prepareVideo: prepareVideo)
    }

    private func write(_ data: Data, extension ext: String) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).\(ext)")
        try data.write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return file
    }

    /// A provider that hands over a file, as Photos does.
    private func fileProvider(_ type: UTType, _ file: URL) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerFileRepresentation(
            forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all
        ) { completion in
            completion(file, false, nil)
            return nil
        }
        return provider
    }

    func testSeveralPhotosAreAllAttachedInOrder() async throws {
        let sizes = [8, 16, 24]
        let photos = try sizes.map { side in
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let size = CGSize(width: side, height: side)
            let png = UIGraphicsImageRenderer(size: size, format: format).pngData { context in
                UIColor.red.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
            return fileProvider(.png, try write(png, extension: "png"))
        }
        let model = makeModel()

        await SharedItems.load(providers: photos, into: model)

        XCTAssertEqual(model.images.compactMap { UIImage(data: $0)?.cgImage?.width }, sizes)
        XCTAssertEqual(model.skippedCount, 0)
        XCTAssertFalse(model.isPreparing)
    }

    func testALivePhotoGoesOnceAsItsImage() async throws {
        let png = try write(try XCTUnwrap(sampleImage().pngData()), extension: "png")
        let live = fileProvider(.png, png)
        live.registerFileRepresentation(
            forTypeIdentifier: UTType.quickTimeMovie.identifier, fileOptions: [], visibility: .all
        ) { completion in
            XCTFail("the movie of a Live Photo is not a video to send")
            completion(nil, false, nil)
            return nil
        }
        let model = makeModel()

        await SharedItems.load(providers: [live, live], into: model)

        XCTAssertEqual(model.images.count, 2)
        XCTAssertTrue(model.videos.isEmpty)
        XCTAssertEqual(model.skippedCount, 0)
    }

    func testASharedVideoIsPreparedFromACopyThatIsRemovedAfterwards() async throws {
        let source = try write(Self.movie, extension: "mp4")
        var read: [URL] = []
        let model = makeModel { file in
            XCTAssertEqual(try Data(contentsOf: file), Self.movie)
            read.append(file)
            return Self.prepared
        }

        // As a movie, and as nothing but a file's address.
        await SharedItems.load(providers: [
            fileProvider(.mpeg4Movie, source),
            NSItemProvider(item: source as NSURL, typeIdentifier: UTType.fileURL.identifier)
        ], into: model)

        XCTAssertEqual(model.videos.map(\.data), [Self.prepared, Self.prepared])
        for video in model.videos {
            let preview = try XCTUnwrap(video.preview, "the sheet shows which video it is")
            XCTAssertNotNil(UIImage(data: preview))
        }
        XCTAssertEqual(read.count, 2)
        for copy in read {
            XCTAssertNotEqual(copy, source)
            XCTAssertFalse(FileManager.default.fileExists(atPath: copy.deletingLastPathComponent().path))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(model.skippedCount, 0)
    }

    func testAPhotoAndAVideoAreBothAttachedAndWhatCannotBeIsCounted() async throws {
        let png = try write(try XCTUnwrap(sampleImage().pngData()), extension: "png")
        let movie = try write(Self.movie, extension: "mp4")
        let document = try write(Data("%PDF-1.4".utf8), extension: "pdf")
        let model = makeModel()

        await SharedItems.load(providers: [
            fileProvider(.mpeg4Movie, movie),
            fileProvider(.png, png),
            NSItemProvider(item: document as NSURL, typeIdentifier: UTType.fileURL.identifier),
            fileProvider(.mpeg4Movie, movie.appendingPathExtension("gone"))
        ], into: model)

        XCTAssertEqual(model.images.count, 1)
        XCTAssertEqual(model.videos.count, 1)
        XCTAssertEqual(model.skippedCount, 2, "a document, and a video that cannot be read")
    }

    func testAnUprightPictureComesOutOfOneStoredOnItsSide() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let wide = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        }
        let turned = UIImage(cgImage: try XCTUnwrap(wide.cgImage), scale: 1, orientation: .right)
        let stored = try XCTUnwrap(turned.jpegData(compressionQuality: 1))

        let sent = try XCTUnwrap(ImagePreparation.jpeg(from: stored).flatMap { UIImage(data: $0) })

        XCTAssertEqual(sent.imageOrientation, .up)
        XCTAssertEqual(sent.cgImage?.width, 20)
        XCTAssertEqual(sent.cgImage?.height, 40)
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

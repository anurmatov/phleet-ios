import XCTest

/// When iOS offers Phleet in the share sheet: the rule of the built extension, evaluated on the
/// shape the system gives it — each shared item's attachments, and the types each registers.
final class ShareActivationRuleTests: XCTestCase {

    private let photo = ["public.heic"]
    private let livePhoto = ["public.heic", "com.apple.quicktime-movie"]
    private let video = ["com.apple.quicktime-movie"]
    private let file = ["com.adobe.pdf", "public.file-url"]

    private func rule() throws -> String {
        let plugIns = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let info = try Data(contentsOf: plugIns.appendingPathComponent("PhleetShare.appex/Info.plist"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any])
        let attributes = (plist["NSExtension"] as? [String: Any])?["NSExtensionAttributes"] as? [String: Any]
        return try XCTUnwrap(attributes?["NSExtensionActivationRule"] as? String)
    }

    /// `items` holds the shared items, each a list of attachments, each a list of type identifiers.
    private func isOffered(_ items: [[[String]]]) throws -> Bool {
        let extensionItems = items.map { attachments in
            ["attachments": attachments.map { ["registeredTypeIdentifiers": $0] }]
        }
        return NSPredicate(format: try rule()).evaluate(with: ["extensionItems": extensionItems])
    }

    func testTheRuleNamesWhatIsTaken() throws {
        XCTAssertFalse(try rule().contains("TRUEPREDICATE"), "App Review refuses it")
    }

    func testPhotosAndVideosAreOfferedUpToFourOfEach() throws {
        for count in 1...4 {
            XCTAssertTrue(try isOffered([Array(repeating: photo, count: count)]), "\(count) photos")
            XCTAssertTrue(try isOffered([Array(repeating: livePhoto, count: count)]), "\(count) Live Photos")
            XCTAssertTrue(try isOffered([Array(repeating: video, count: count)]), "\(count) videos")
            XCTAssertTrue(try isOffered(Array(repeating: [photo], count: count)), "\(count) items of one photo")
        }
        XCTAssertTrue(try isOffered([[["public.mpeg-4"]]]))
        XCTAssertTrue(try isOffered([[photo, livePhoto, video]]), "mixed")

        XCTAssertFalse(try isOffered([Array(repeating: photo, count: 5)]))
        XCTAssertFalse(try isOffered([Array(repeating: video, count: 5)]))
        XCTAssertFalse(try isOffered([Array(repeating: file, count: 5)]))
        XCTAssertFalse(try isOffered([[["public.plain-text"]], Array(repeating: photo, count: 5)]))
    }

    func testAddressesTextAndFilesAreOffered() throws {
        XCTAssertTrue(try isOffered([[["public.url"]]]))
        XCTAssertTrue(try isOffered([[["public.plain-text"]]]))
        XCTAssertTrue(try isOffered([[["public.utf8-plain-text"], ["public.url"]]]))
        XCTAssertTrue(try isOffered([Array(repeating: file, count: 4)]))
        XCTAssertTrue(try isOffered([[photo, ["public.vcard"]]]), "something else shared along does not hide it")
    }

    func testNothingItCanTakeIsNotOffered() throws {
        XCTAssertFalse(try isOffered([]))
        XCTAssertFalse(try isOffered([[]]))
        XCTAssertFalse(try isOffered([[[]]]))
        XCTAssertFalse(try isOffered([[["public.vcard"]]]))
        XCTAssertFalse(try isOffered([[["public.mp3"]]]))
    }
}

import UIKit
import XCTest
@testable import Phleet

@MainActor
final class TranscriptCacheTests: XCTestCase {
    func testScanCachesBothOutcomesAndSeparatesPairedOrigins() throws {
        let origin = try XCTUnwrap(URL(string: "https://example.invalid"))
        let text = "https://example.invalid/#chat/lead/event_1"
        let paired = PreviewLink.scan(text, origin: origin)
        let external = PreviewLink.scan(text, origin: nil)
        XCTAssertNil(paired.url)
        XCTAssertEqual(external.url?.absoluteString, text)
        XCTAssertTrue(PreviewLink.scan(text, origin: origin) === paired)
        XCTAssertTrue(PreviewLink.scan(text, origin: nil) === external)
    }

    func testSynchronousPreviewReadDistinguishesMissingAndNegativeResults() async throws {
        let url = try XCTUnwrap(URL(string: "https://example.invalid/story"))
        let fragment = try XCTUnwrap(URL(string: "https://example.invalid/story#section"))
        let other = try XCTUnwrap(URL(string: "https://example.invalid/other"))
        let preview = LinkPreview(url: url, title: "Example")
        let cache = LinkPreviewCache { $0 == url ? preview : nil }
        XCTAssertNil(cache.cached(url))
        _ = await cache.load(fragment)
        XCTAssertEqual(cache.cached(url)?.preview, preview)
        _ = await cache.load(other)
        let negative = try XCTUnwrap(cache.cached(other))
        XCTAssertNil(negative.preview)
        cache.evict()
        XCTAssertNil(cache.cached(fragment))
        XCTAssertNil(cache.cached(other))
    }

    func testDayTitlesMatchFreshFormattersAcrossRelativeAndAbsoluteDates() throws {
        let now = Date()
        for calendar in [Calendar.current, Calendar(identifier: .buddhist), Calendar.current] {
            for offset in [0, -5, -1, -5] {
                let day = try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: now))
                let expected = DateFormatter()
                expected.calendar = calendar
                expected.dateStyle = .medium
                expected.timeStyle = .none
                expected.doesRelativeDateFormatting = offset >= -1
                XCTAssertEqual(DayHeader.title(for: day, relativeTo: now, calendar: calendar), expected.string(from: day))
            }
        }
    }

    func testThumbnailKeyIncludesSizeAndEvictionLeavesOriginalIntact() {
        let cache = NSCache<NSString, UIImage>()
        let images = AttachmentImages(thumbnails: cache) { _ in Data() }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }
        images.store(Data([1]), for: "a")
        images.storeThumbnail(image, for: "a", pixels: 100)
        XCTAssertTrue(images.thumbnail(for: "a", pixels: 100) === image)
        XCTAssertNil(images.thumbnail(for: "a", pixels: 200))
        XCTAssertNil(images.thumbnail(for: "b", pixels: 100))
        cache.removeAllObjects()
        XCTAssertNil(images.thumbnail(for: "a", pixels: 100))
        XCTAssertEqual(images.data(for: "a"), Data([1]))
    }
}

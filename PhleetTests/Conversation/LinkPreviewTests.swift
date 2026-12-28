import XCTest
@testable import Phleet

final class LinkPreviewTests: XCTestCase {
    func testOnlyTheFirstWebLinkOutsideCodeIsUsed() {
        let message = """
        ````sh
        https://example.invalid/fenced
        ```
        https://example.invalid/still-fenced
        ````
        ~~~
        https://example.invalid/tilde
        ~~~
        Ignore ``https://example.invalid/inline``. See [the story](https://example.invalid/story)
        or https://example.invalid/later.
        """
        XCTAssertEqual(PreviewLink.first(in: message)?.absoluteString, "https://example.invalid/story")
        XCTAssertEqual(PreviewLink.first(in: "See (https://example.invalid/bare).")?.absoluteString,
                       "https://example.invalid/bare")
        XCTAssertNil(PreviewLink.first(in: "`https://example.invalid/inline`"))
        XCTAssertNil(PreviewLink.first(in: "~~~\nhttps://example.invalid/unclosed"))
    }

    func testPairedChatLinksAreSkippedWithoutHidingTheNextWebLink() throws {
        let origin = try XCTUnwrap(URL(string: "https://example.invalid"))
        let chat = "https://example.invalid/#chat/lead/event_1"
        let room = "https://EXAMPLE.invalid:443/#chat/room%3Adesign/item-1"
        let story = "https://other.invalid/story"
        XCTAssertNil(PreviewLink.first(in: chat, origin: origin))
        XCTAssertNil(PreviewLink.first(in: "[message](\(room))", origin: origin))
        XCTAssertEqual(PreviewLink.first(in: "\(chat) then \(story)", origin: origin)?.absoluteString, story)
        XCTAssertEqual(PreviewLink.first(in: "See (\(chat)) then \(story)", origin: origin)?.absoluteString, story)
        XCTAssertEqual(PreviewLink.first(in: "[message](\(room)) [story](\(story))", origin: origin)?.absoluteString, story)
        for url in [story, "https://other.invalid/#chat/lead/event_1", "https://example.invalid/story"] {
            XCTAssertEqual(PreviewLink.first(in: url, origin: origin)?.absoluteString, url)
        }
    }

    @MainActor
    func testConcurrentReadersAndFragmentVariantsShareOneFetch() async throws {
        let first = try XCTUnwrap(URL(string: "https://EXAMPLE.invalid:443/story#one"))
        let second = try XCTUnwrap(URL(string: "https://example.invalid/story#two"))
        let expected = try XCTUnwrap(URL(string: "https://example.invalid/story"))
        var fetched: [URL] = []
        let cache = LinkPreviewCache { url in
            fetched.append(url)
            await Task.yield()
            return LinkPreview(url: url, title: "Example")
        }

        async let a = cache.load(first)
        async let b = cache.load(second)
        let values = await (a, b)
        XCTAssertEqual(values.0, LinkPreview(url: expected, title: "Example"))
        XCTAssertEqual(values.1, values.0)
        XCTAssertEqual(fetched, [expected])
    }

    @MainActor
    func testNegativeResultsAreCachedAndTheOldestEntryIsEvicted() async throws {
        let first = try XCTUnwrap(URL(string: "https://example.invalid/0"))
        var fetches = 0
        let cache = LinkPreviewCache { _ in
            fetches += 1
            return nil
        }
        _ = await cache.load(first)
        _ = await cache.load(first)
        XCTAssertEqual(fetches, 1)
        for index in 1...100 {
            let url = try XCTUnwrap(URL(string: "https://example.invalid/\(index)"))
            _ = await cache.load(url)
        }
        _ = await cache.load(first)
        XCTAssertEqual(fetches, 102)
    }
}

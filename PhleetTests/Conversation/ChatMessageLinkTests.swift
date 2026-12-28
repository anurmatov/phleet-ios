import XCTest
@testable import Phleet

final class ChatMessageLinkTests: XCTestCase {
    private let origin = URL(string: "https://example.invalid")!

    func testFragmentsAndCopiedLinks() throws {
        let dm = ChatMessageLink(target: "lead", eventID: "event_1")
        XCTAssertEqual(ChatMessageLink.parse(URL(string: "#chat/l%65ad/event_1")!), dm)
        XCTAssertEqual(ChatMessageLink.parse(URL(string: "https://EXAMPLE.invalid/#chat/lead/event_1")!, origin: origin), dm)
        let room = ChatMessageLink(target: "room:design", eventID: "item-1")
        XCTAssertEqual(ChatMessageLink.parse(URL(string: "#chat/room:design/item-1")!), room)
        let url = try XCTUnwrap(room.url(origin: origin))
        XCTAssertEqual(url.absoluteString, "https://example.invalid/#chat/room%3Adesign/item-1")
        XCTAssertEqual(ChatMessageLink.parse(url, origin: origin), room)
        XCTAssertEqual(ChatMessageLink.linking("See " + url.absoluteString).runs.compactMap { $0.link }, [url])
    }

    func testMalformedAndForeignLinksAreNotJumps() throws {
        for link in ["#chat/lead", "#chat//a", "#chat/room:/a", "#chat/lead/", "#chat/a/b/c",
                     "#chat/lead%2Fother/a", "#chat/a/b%20c", "#chat/a/%252F", "/#chat/a/b",
                     "https://elsewhere.invalid/#chat/a/b", "http://example.invalid/#chat/a/b",
                     "https://example.invalid:8443/#chat/a/b", "https://example.invalid/path#chat/a/b"] {
            XCTAssertNil(ChatMessageLink.parse(try XCTUnwrap(URL(string: link)), origin: origin), link)
        }
    }

    func testMarkdownOnlyAllowsChatFragmentsAndWebLinks() {
        let rendered = ReplyMarkdown.render(
            "[jump](#chat/lead/msg) [bad](#chat/lead) [path](/page) [script](javascript:alert) " +
            "[custom](custom:open) [web](https://elsewhere.invalid/#chat/a/b)"
        )
        XCTAssertEqual(rendered.runs.compactMap { $0.link?.absoluteString },
                       ["#chat/lead/msg", "https://elsewhere.invalid/#chat/a/b"])
    }
}

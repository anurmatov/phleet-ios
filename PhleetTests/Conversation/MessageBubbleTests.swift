import SwiftUI
import XCTest
@testable import Phleet

/// Which side a message is on, how much of the row it takes, and whose colour it has. The rows are
/// drawn and their pixels measured, so a bubble on the wrong side fails here.
@MainActor
final class MessageBubbleTests: XCTestCase {
    private let me = ConversationActor(kind: "user", id: "p1", name: "Sam")
    private let other = ConversationActor(kind: "user", id: "p2", name: "Alex")
    private let agent = ConversationActor(kind: "agent", id: "p1", name: "Agent A")

    private let width = 390
    private let short = "Hi"
    private let long = String(repeating: "A message long enough to wrap. ", count: 8)

    func testWhoseMessageItIs() {
        XCTAssertEqual(MessageSender(nil, isRoom: false, principalID: "p1"), .me)
        XCTAssertEqual(MessageSender(other, isRoom: false, principalID: "p1"), .me)
        XCTAssertEqual(MessageSender(nil, isRoom: true, principalID: "p1"), .me)
        XCTAssertEqual(MessageSender(me, isRoom: true, principalID: "p1"), .me)
        XCTAssertEqual(MessageSender(other, isRoom: true, principalID: "p1"), .person)
        XCTAssertEqual(MessageSender(me, isRoom: true, principalID: nil), .person)
        // An agent that shares the reader's id is still an agent.
        XCTAssertEqual(MessageSender(agent, isRoom: true, principalID: "p1"), .agent)
    }

    func testTheReadersOwnMessageIsOnTheTrailingSideInItsOwnColour() throws {
        let themes: [(ColorScheme, Int)] = [(.light, 0x0C8F62), (.dark, 0x3ECF8E)]
        for (scheme, ground) in themes {
            let row = try draw(entry(short), in: scheme)
            XCTAssertGreaterThan(row.left, width / 2, "\(scheme)")
            XCTAssertGreaterThanOrEqual(row.right, width - 2, "\(scheme)")
            XCTAssertGreaterThan(row.count(of: ground), 200, "\(scheme)")
        }
    }

    func testALongMessageOfTheReadersStopsShortOfTheLeadingEdge() throws {
        let row = try draw(entry(long))
        XCTAssertGreaterThanOrEqual(row.left, Int(Double(width) * 0.14) - 1)
        XCTAssertLessThan(row.left, width / 4)
    }

    func testAFailedMessageLosesTheReadersColour() throws {
        let failed = SubmissionState.failed(TurnErrorPayload(code: "test", message: "Failed"))
        let row = try draw(entry(short, state: failed))
        XCTAssertGreaterThan(row.left, width / 2)
        XCTAssertEqual(row.count(of: 0x0C8F62), 0)
    }

    func testAnotherPersonInARoomIsOnTheLeadingSide() throws {
        let row = try draw(entry(short, actor: other, isRoom: true))
        XCTAssertLessThanOrEqual(row.left, 2)
        XCTAssertLessThan(row.right, width / 2)
        XCTAssertEqual(row.count(of: 0x0C8F62), 0)

        let own = try draw(entry(short, actor: me, isRoom: true))
        XCTAssertGreaterThan(own.left, width / 2)
        XCTAssertGreaterThan(own.count(of: 0x0C8F62), 200)
    }

    func testAnAgentsReplyIsOnTheLeadingSideAndOnlyAsWideAsItsWords() throws {
        let wide = try draw(AgentReplyView(reply: reply(long)))
        XCTAssertLessThanOrEqual(wide.left, 2)
        XCTAssertGreaterThan(wide.right, width * 3 / 4)
        XCTAssertLessThanOrEqual(wide.right, Int((Double(width) * 0.94).rounded(.up)))
        XCTAssertEqual(wide.count(of: 0x0C8F62), 0)

        let narrow = try draw(AgentReplyView(reply: reply(short)))
        XCTAssertLessThan(narrow.right, width / 2)
    }

    func testForwardedNoteAndInsetShareOneBubble() throws {
        for scheme in [ColorScheme.light, .dark] {
            let text = try forwardedHeight(in: scheme, note: false, file: false)
            let noted = try forwardedHeight(in: scheme, note: true, file: false)
            XCTAssertGreaterThan(noted, text + 15)

            let file = try forwardedHeight(in: scheme, note: false, file: true)
            let notedFile = try forwardedHeight(in: scheme, note: true, file: true)
            XCTAssertGreaterThan(notedFile, file + 15)
        }
    }

    private func forwardedHeight(in scheme: ColorScheme, note: Bool, file: Bool) throws -> Int {
        let metadata = note
            ? #"{"fromKind":"user","fromName":"Alex","note":"FYI"}"#
            : #"{"fromKind":"user","fromName":"Alex"}"#
        let text = [note ? "FYI" : nil, file ? nil : "Original"].compactMap { $0 }.joined(separator: "\n\n")
        var record = SubmissionRecord(id: "s1", text: text, state: .sending)
        record.forwarded = try JSONDecoder().decode(ForwardedMessage.self, from: Data(metadata.utf8))
        if file { record.attachments = [AttachmentDescriptor(attachmentId: "a", kind: "document")] }
        let row = try draw(TranscriptEntryView(record: record, activity: nil, sendAgain: {}), in: scheme)

        // The trailing green rim runs uninterrupted beside both note and card.
        let green = scheme == .dark ? 0x3ECF8E : 0x0C8F62
        let rim = (0..<(row.pixels.count / (4 * width))).filter { y in
            row.matches(green, at: (y * width + width - 7) * 4)
        }
        let first = try XCTUnwrap(rim.first)
        let last = try XCTUnwrap(rim.last)
        XCTAssertEqual(rim.count, last - first + 1)
        // Inside that rim there must be a neutral surface, not another green fill.
        let surface = scheme == .dark ? 0x000000 : 0xFFFFFF
        let inset = rim.filter { y in row.matches(surface, at: (y * width + width - 30) * 4) }
        XCTAssertGreaterThan(inset.count, 20)
        return rim.count
    }

    // MARK: - Drawing

    private func entry(
        _ text: String,
        state: SubmissionState = .sending,
        actor: ConversationActor? = nil,
        isRoom: Bool = false
    ) -> TranscriptEntryView {
        var record = SubmissionRecord(id: "s1", text: text, state: state)
        record.actor = actor
        record.textEventId = "event-1"
        return TranscriptEntryView(
            record: record, activity: nil, sendAgain: {}, onReply: { _ in }, isRoom: isRoom, roomPrincipal: "p1"
        )
    }

    private func reply(_ text: String) -> AgentReply {
        AgentReply(id: "e1", text: text, completion: .completed, isPartial: false, truncated: false, isRecovered: false)
    }

    /// A drawn row: the first and last columns that differ from the background, and its pixels.
    private struct Row {
        let left: Int
        let right: Int
        let pixels: [UInt8]

        func matches(_ rgb: Int, at start: Int) -> Bool {
            let wanted = [(rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF]
            return (0..<3).allSatisfy { abs(Int(pixels[start + $0]) - wanted[$0]) <= 3 }
        }

        func count(of rgb: Int) -> Int {
            stride(from: 0, to: pixels.count, by: 4).filter { matches(rgb, at: $0) }.count
        }
    }

    private func draw(_ view: some View, in scheme: ColorScheme = .light) throws -> Row {
        let renderer = ImageRenderer(
            content: view
                .frame(width: CGFloat(width))
                .background(scheme == .dark ? Color.black : Color.white)
                .environment(\.colorScheme, scheme)
                .environment(\.dynamicTypeSize, .large)
        )
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(image.width, width)

        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }

        let background = scheme == .dark ? 0 : 255
        let columns = (0..<image.width).filter { x in
            (0..<image.height).contains { y in
                let start = (y * image.width + x) * 4
                return (0..<3).contains { abs(Int(pixels[start + $0]) - background) > 8 }
            }
        }
        return Row(left: try XCTUnwrap(columns.first), right: try XCTUnwrap(columns.last), pixels: pixels)
    }
}

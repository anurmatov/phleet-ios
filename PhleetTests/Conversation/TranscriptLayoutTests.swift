import XCTest
@testable import Phleet

/// What the thread works out about its rows without a screen: where days begin, which row an event
/// is on, and whether the reader has left the tail.
@MainActor
final class TranscriptLayoutTests: XCTestCase {

    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private func said(_ id: String, seq: Int, at instant: String?) -> ConversationEvent {
        let event = TestEvent.text(id, seq: seq, text: id)
        return ConversationEvent(
            eventId: event.eventId, seq: event.seq, kind: event.kind,
            identity: event.identity, payload: event.payload, emittedAt: instant
        )
    }

    // MARK: - Days

    func testADayBeginsAtItsFirstTimedMessage() {
        var machine = TurnStateMachine()
        let days = TranscriptDays()
        machine.apply(said("a", seq: 1, at: "2026-11-14T09:30:00Z"))
        machine.apply(said("b", seq: 2, at: nil))
        machine.apply(said("c", seq: 3, at: "2026-11-14T23:30:00Z"))
        XCTAssertEqual(Set(days.headers(for: machine, calendar: calendar).keys), ["submission:a"])

        // The same rows give the same answer, and a row or a time zone that changes it is noticed.
        XCTAssertEqual(Set(days.headers(for: machine, calendar: calendar).keys), ["submission:a"])
        machine.apply(said("d", seq: 4, at: "2026-11-15T00:10:00Z"))
        XCTAssertEqual(Set(days.headers(for: machine, calendar: calendar).keys), ["submission:a", "submission:d"])
        calendar.timeZone = TimeZone(secondsFromGMT: 3600)!
        XCTAssertEqual(Set(days.headers(for: machine, calendar: calendar).keys), ["submission:a", "submission:c"])
    }

    func testATimeThatArrivesAfterItsRowStartsTheDay() {
        // This phone's own message is on screen before the server says when it was sent.
        var machine = TurnStateMachine()
        let days = TranscriptDays()
        machine.apply(TestEvent.started("a", seq: 2))
        XCTAssertTrue(days.headers(for: machine, calendar: calendar).isEmpty)
        machine.apply(said("a", seq: 1, at: "2026-11-14T09:30:00Z"))
        XCTAssertEqual(Set(days.headers(for: machine, calendar: calendar).keys), ["submission:a"])
    }

    // MARK: - The row an event is on

    func testAnEventIsFoundOnTheRowThatShowsIt() {
        var machine = TurnStateMachine()
        let question = said("a", seq: 1, at: nil)
        let answer = TestEvent.final("a", seq: 3)
        machine.apply(question)
        machine.apply(ConversationEvent(
            eventId: "interim", seq: 2, kind: .turnMessage,
            identity: TestEvent.identity(submissionId: "a"),
            payload: .turnMessage(TurnMessagePayload(text: "Looking.", truncated: nil))
        ))
        machine.apply(answer)
        for event in [question.eventId, "interim", answer.eventId] {
            XCTAssertEqual(machine.entryID(containing: event), "submission:a", event)
            XCTAssertTrue(machine.containsSearchEvent(event))
        }
        XCTAssertNil(machine.entryID(containing: "elsewhere"))
        XCTAssertFalse(machine.containsSearchEvent("elsewhere"))
    }

    // MARK: - Following the tail

    private typealias Frame = (top: CGFloat, height: CGFloat)

    /// A 600 point viewport with its tail in view, and a reader dragging 20 points into history. A
    /// row built on the way is as tall as its estimate, taller, or shorter.
    private let atTail: Frame = (-1000, 1600)
    private let drags: [Frame] = [(-980, 1600), (-1060, 1680), (-920, 1540)]

    private func change(
        _ old: Frame, _ new: Frame, resized: Bool = false, asked: Bool = false, scrolling: Bool?
    ) -> ConversationTranscriptView.TailChange? {
        ConversationTranscriptView.tailChange(
            from: CGRect(x: 0, y: old.top, width: 300, height: old.height),
            to: CGRect(x: 0, y: new.top, width: 300, height: new.height),
            viewportHeight: 600, resized: resized, askedForTail: asked, readerIsScrolling: scrolling
        )
    }

    func testADragIntoHistoryLeavesTheTailWhateverTheHeightDoes() {
        for drag in drags {
            XCTAssertEqual(change(atTail, drag, scrolling: nil), .left, "iOS 17, \(drag)")
            XCTAssertEqual(change(atTail, drag, scrolling: true), .left, "iOS 18, \(drag)")
        }
    }

    func testAReplyThatArrivesIsFollowed() {
        for scrolling in [nil, false, true] as [Bool?] {
            XCTAssertEqual(change(atTail, (-1000, 1760), scrolling: scrolling), .fellBehind)
        }
        // The scroll to a long reply lands short: the row was built on the way and is far taller.
        XCTAssertEqual(change(atTail, (-1150, 3100), asked: true, scrolling: nil), .fellBehind)
        XCTAssertEqual(change(atTail, (-1150, 3100), asked: true, scrolling: false), .fellBehind)
    }

    func testAResizedViewportIsNotADrag() {
        for drag in drags {
            XCTAssertEqual(change(atTail, drag, resized: true, scrolling: nil), .fellBehind, "\(drag)")
        }
    }

    func testTheTailIsReachedOnlyWhenItIsOnScreen() {
        XCTAssertEqual(change((-900, 1600), (-990, 1600), scrolling: nil), .reached)
        XCTAssertNil(change((-500, 1600), (-590, 1600), scrolling: nil))
        XCTAssertNil(change((-500, 1600), (-590, 1600), scrolling: true))
    }
}

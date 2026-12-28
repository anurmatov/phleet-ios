import XCTest
@testable import Phleet

final class ActivityRunsTests: XCTestCase {
    private let read = ConversationActivityStep.tool(id: "a", name: "Read", repetitions: 3)
    private let edit = ConversationActivityStep.tool(id: "b", name: "Edit", repetitions: 1)
    private let note = ConversationActivityStep.message(InterimMessage(id: "c", text: "Checking", truncated: false))
    private let update = ConversationActivityStep.message(InterimMessage(id: "d", text: "Ready", truncated: true))

    func testEmpty() {
        XCTAssertTrue(activityRuns([]).isEmpty)
    }

    func testSingleFoldedTool() {
        XCTAssertEqual(activityRuns([read]), [[read]])
    }

    func testConsecutiveToolsKeepTheirOrderAndCounts() {
        XCTAssertEqual(activityRuns([read, edit]), [[read, edit]])
    }

    func testInterimMessagesSeparateToolRuns() {
        let next = ConversationActivityStep.tool(id: "e", name: "Edit", repetitions: 2)
        XCTAssertEqual(activityRuns([read, edit, note, next, update]), [[read, edit], [note], [next], [update]])
    }

    func testAdjacentMessagesStaySeparate() {
        XCTAssertEqual(activityRuns([note, update]), [[note], [update]])
    }
}

import XCTest
@testable import Phleet

final class AgentLogFormattingTests: XCTestCase {
    func testDockerTimesAndAnsiWrappedConsoleLinesFormOneEntry() throws {
        let stamp = "2026-12-25T17:42:31.072001061Z"
        let raw = [
            "\(stamp) \u{1B}[31mfail\u{1B}[0m: Fleet.Agent.ClaudeExecutor[42]",
            "\(stamp)       Could not run \u{1B}[1mthis step\u{1B}[0m",
            "\(stamp) System.InvalidOperationException: unavailable",
            "\(stamp)          at Fleet.Agent.ClaudeExecutor.Run()",
            "\(stamp) --- End of stack trace from previous location ---",
        ].joined(separator: "\n")
        var tail = LogTail()
        tail.append(raw)

        let entries = AgentLogFormatting.entries(in: tail, timeZone: try XCTUnwrap(TimeZone(secondsFromGMT: 5_400)))
        XCTAssertEqual(entries.count, 1)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.timestamp, "19:12:31")
        XCTAssertEqual(entry.level, .error)
        XCTAssertEqual(entry.source, "ClaudeExecutor")
        XCTAssertEqual(entry.messageLines, ["Could not run this step", "System.InvalidOperationException: unavailable"])
        XCTAssertEqual(entry.stackLines, ["at Fleet.Agent.ClaudeExecutor.Run()", "--- End of stack trace from previous location ---"])
        XCTAssertEqual(entry.rawText, raw)
    }

    func testPlainLinesAndAnsiHyperlinksStayReadable() {
        var tail = LogTail()
        tail.append("scripted log line one\n\n2026-12-25T08:07:06+02:00 \u{1B}]8;;\u{7}link\u{1B}]8;;\u{1B}\\")
        let entries = AgentLogFormatting.entries(in: tail, timeZone: TimeZone(secondsFromGMT: 0)!)
        XCTAssertEqual(entries.map(\.messageLines), [["scripted log line one"], [""], ["link"]])
        XCTAssertEqual(entries.map(\.timestamp), [nil, nil, "06:07:06"])
        XCTAssertTrue(entries.allSatisfy { $0.level == nil && $0.source == nil })
    }

    func testLevelFilteringKeepsEntireMatchingGroups() {
        var tail = LogTail()
        tail.append("""
            trce: Fleet.Agent.Counter[0]
                  Trace message
            dbug: Fleet.Agent.Counter[1] Debug message
            info: Fleet.Agent.McpServer[2] Ready
            warn: Fleet.Agent.McpServer[3]
                  Retrying
            crit: Fleet.Agent.McpServer[4]
                  Stopped
                  at Fleet.Agent.McpServer.Run()
            external output
            """)
        let entries = AgentLogFormatting.entries(in: tail)
        XCTAssertEqual(entries.map(\.level), [.debug, .debug, .info, .warn, .error, nil])
        XCTAssertEqual(entries.filter(AgentLogFilter.all.includes), entries)
        XCTAssertEqual(entries.filter(AgentLogFilter.info.includes).map(\.messageLines), [["Ready"]])
        XCTAssertEqual(entries.filter(AgentLogFilter.warn.includes).map(\.messageLines), [["Retrying"]])
        let errors = entries.filter(AgentLogFilter.error.includes)
        XCTAssertEqual(errors.map(\.messageLines), [["Stopped"]])
        XCTAssertEqual(errors.map(\.stackLines), [["at Fleet.Agent.McpServer.Run()"]])
        XCTAssertEqual(errors.first?.source, "McpServer")
    }

    func testGroupIDAndSeveritySurviveAppendsAndHeaderTrimming() {
        var tail = LogTail(capacity: 3)
        tail.append("warn: Fleet.Agent.McpServer[0]\n      First")
        XCTAssertEqual(AgentLogFormatting.entries(in: tail).map(\.id), [1])
        tail.append("      Second\n      at Example.Method()")
        XCTAssertEqual(tail.lines.map(\.id), [2, 3, 4])

        let truncated = AgentLogFormatting.entries(in: tail)
        XCTAssertEqual(truncated.map(\.id), [1])
        XCTAssertEqual(truncated.filter(AgentLogFilter.warn.includes).first?.messageLines, ["First", "Second"])
        XCTAssertEqual(truncated.first?.stackLines, ["at Example.Method()"])
        XCTAssertEqual(truncated.first?.rawText, "      First\n      Second\n      at Example.Method()")

        tail.append("standalone\n  unrelated indentation")
        XCTAssertEqual(AgentLogFormatting.entries(in: tail).map(\.id), [1, 5, 6])
        tail.append("next")
        XCTAssertEqual(AgentLogFormatting.entries(in: tail).map(\.id), [5, 6, 7])

        tail.removeAll()
        tail.append("  standalone")
        XCTAssertNil(AgentLogFormatting.entries(in: tail).first?.level)
    }
}

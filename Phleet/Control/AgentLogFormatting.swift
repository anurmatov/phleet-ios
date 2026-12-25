import Foundation

struct LogEntry: Equatable, Identifiable {
    enum Level: String {
        case error, warn, info, debug
    }

    struct BodyLine: Equatable, Identifiable {
        let id: Int
        let text: String
        let isStack: Bool
    }

    let id: Int
    let timestamp: String?
    let level: Level?
    let source: String?
    var lines: [BodyLine] = []
    /// The retained original lines, before formatting.
    var rawText = ""

    var messageLines: [String] { lines.filter { !$0.isStack }.map(\.text) }
    var stackLines: [String] { lines.filter(\.isStack).map(\.text) }
}

enum AgentLogFilter: String, CaseIterable {
    case all, error, warn, info

    func includes(_ entry: LogEntry) -> Bool {
        self == .all || rawValue == entry.level?.rawValue
    }
}

enum AgentLogFormatting {
    private static let ansi = try! NSRegularExpression(
        pattern: #"\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(?:\x07|\x1b\\)|[@-_])"#
    )
    private static let dockerTime = try! NSRegularExpression(
        pattern: #"^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.\d+)?(Z|[+-]\d{2}:\d{2})(?: |$)"#
    )
    private static let consoleHeader = try! NSRegularExpression(
        pattern: #"^(trce|dbug|info|warn|fail|crit):[ \t]+(\S+?)(?:\[-?\d+\])?(?:[ \t]+(.*))?$"#
    )
    private static let exception = try! NSRegularExpression(pattern: #"^[\w.+]*Exception(?::|$)"#)

    private struct Header {
        let level: LogEntry.Level
        let source: String
        let message: String?
    }

    private struct ParsedLine {
        let timestamp: String?
        let text: String
        let header: Header?

        var trimmed: String { text.trimmingCharacters(in: .whitespaces) }
        var isStack: Bool {
            trimmed.hasPrefix("at ") || trimmed.hasPrefix("--- End of ")
        }

        var continuesEntry: Bool {
            guard header == nil else { return false }
            if text.isEmpty || text.first?.isWhitespace == true || isStack || trimmed.hasPrefix("--->") { return true }
            return exception.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }

        init(_ original: String) {
            let clean = ansi.stringByReplacingMatches(in: original, range: NSRange(original.startIndex..., in: original),
                                                       withTemplate: "")
            let content: String
            if let match = dockerTime.firstMatch(in: clean, range: NSRange(clean.startIndex..., in: clean)),
               let prefix = Range(match.range, in: clean),
               let whole = Range(match.range(at: 1), in: clean),
               let zone = Range(match.range(at: 2), in: clean) {
                timestamp = String(clean[whole]) + clean[zone]
                content = String(clean[prefix.upperBound...])
            } else {
                timestamp = nil
                content = clean
            }
            text = content

            if let match = consoleHeader.firstMatch(in: content, range: NSRange(content.startIndex..., in: content)),
               let name = Range(match.range(at: 1), in: content),
               let source = Range(match.range(at: 2), in: content) {
                let level: LogEntry.Level = switch content[name] {
                case "fail", "crit": .error
                case "warn": .warn
                case "info": .info
                default: .debug
                }
                let leaf = content[source].split(separator: ".").last ?? content[source]
                header = Header(level: level, source: String(leaf),
                                message: Range(match.range(at: 3), in: content).map { String(content[$0]) })
            } else {
                header = nil
            }
        }
    }

    /// Keep just a dropped group's header while its continuation might still be in the tail.
    static func precedingHeader(afterDropping line: LogTail.Line, previous: LogTail.Line?) -> LogTail.Line? {
        let parsed = ParsedLine(line.text)
        if parsed.header != nil { return line }
        return parsed.continuesEntry ? previous : nil
    }

    static func entries(in tail: LogTail, timeZone: TimeZone = .current) -> [LogEntry] {
        let input = ISO8601DateFormatter()
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = timeZone
        clock.dateFormat = "HH:mm:ss"

        func entry(_ line: LogTail.Line, _ parsed: ParsedLine) -> LogEntry {
            LogEntry(id: line.id, timestamp: parsed.timestamp.flatMap(input.date(from:)).map(clock.string(from:)),
                     level: parsed.header?.level, source: parsed.header?.source)
        }

        var result: [LogEntry] = []
        var current: LogEntry?
        if let preceding = tail.precedingHeader, let first = tail.lines.first,
           ParsedLine(first.text).continuesEntry {
            // Use its metadata and identity, but don't bring its dropped text back.
            current = entry(preceding, ParsedLine(preceding.text))
        }

        for line in tail.lines {
            let parsed = ParsedLine(line.text)
            if parsed.continuesEntry, current != nil {
                if current?.rawText.isEmpty == false || current?.lines.isEmpty == false { current?.rawText += "\n" }
                current?.rawText += line.text
                current?.lines.append(.init(id: line.id, text: parsed.trimmed, isStack: parsed.isStack))
                continue
            }
            if let group = current { result.append(group) }
            var next = entry(line, parsed)
            next.rawText = line.text
            if let header = parsed.header {
                if let message = header.message {
                    next.lines.append(.init(id: line.id, text: message, isStack: false))
                }
                current = next
            } else {
                next.lines.append(.init(id: line.id, text: parsed.text, isStack: parsed.isStack))
                result.append(next)
                current = nil
            }
        }
        if let current { result.append(current) }
        return result
    }
}

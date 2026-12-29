import Foundation

/// The event kinds this build renders, plus a tolerant case for everything else.
///
/// Enum values on the wire are append-only: a future minor adds kinds this build has never
/// seen, and a client that throws on one stops rendering a conversation it could otherwise
/// still show. So decoding an unrecognised kind is an ordinary outcome — `.unknown` — and the
/// renderer ignores it and counts it.
enum EventKind: Hashable, Sendable {
    /// The person's own words, as the server stored them when it accepted the submission.
    case submissionText
    case submissionAccepted
    case turnStarted
    case turnProgress
    case turnNotice
    case turnRecoveredAnswer
    /// A whole message the agent wrote mid-turn, before going on to a tool. Never the answer.
    case turnMessage
    case turnFinal
    case turnError
    case turnCanceled
    case turnOutcomeUnknown
    case controlAck
    case protocolRejected
    case conversationReplayGap
    case eventDeleted
    case reactionUpdated

    /// A kind this build does not know. Ignored without error, never rendered.
    case unknown(String)

    /// The kinds this build renders: the issue's allowlist of thirteen, with `submission.text`
    /// first because it takes the seq before everything its turn produces, and `turn.message`,
    /// which the server added later.
    static let rendered: [EventKind] = [
        .submissionText,
        .submissionAccepted,
        .turnStarted,
        .turnProgress,
        .turnNotice,
        .turnRecoveredAnswer,
        .turnMessage,
        .turnFinal,
        .turnError,
        .turnCanceled,
        .turnOutcomeUnknown,
        .controlAck,
        .protocolRejected,
        .conversationReplayGap
    ]

    init(rawValue: String) {
        switch rawValue {
        case "submission.text": self = .submissionText
        case "submission.accepted": self = .submissionAccepted
        case "turn.started": self = .turnStarted
        case "turn.progress": self = .turnProgress
        case "turn.notice": self = .turnNotice
        case "turn.recovered_answer": self = .turnRecoveredAnswer
        case "turn.message": self = .turnMessage
        case "turn.final": self = .turnFinal
        case "turn.error": self = .turnError
        case "turn.canceled": self = .turnCanceled
        case "turn.outcome_unknown": self = .turnOutcomeUnknown
        case "control.ack": self = .controlAck
        case "protocol.rejected": self = .protocolRejected
        case "event.deleted": self = .eventDeleted
        case "reaction.updated": self = .reactionUpdated
        case "conversation.replay_gap": self = .conversationReplayGap
        default: self = .unknown(rawValue)
        }
    }

    var rawValue: String {
        switch self {
        case .submissionText: return "submission.text"
        case .submissionAccepted: return "submission.accepted"
        case .turnStarted: return "turn.started"
        case .turnProgress: return "turn.progress"
        case .turnNotice: return "turn.notice"
        case .turnRecoveredAnswer: return "turn.recovered_answer"
        case .turnMessage: return "turn.message"
        case .turnFinal: return "turn.final"
        case .turnError: return "turn.error"
        case .turnCanceled: return "turn.canceled"
        case .turnOutcomeUnknown: return "turn.outcome_unknown"
        case .controlAck: return "control.ack"
        case .protocolRejected: return "protocol.rejected"
        case .eventDeleted: return "event.deleted"
        case .reactionUpdated: return "reaction.updated"
        case .conversationReplayGap: return "conversation.replay_gap"
        case .unknown(let raw): return raw
        }
    }

    /// Whether this build renders the kind. `false` is not an error — see the type's note.
    var isRendered: Bool {
        if case .unknown = self { return false }
        return true
    }

    /// Whether the kind ends a turn.
    ///
    /// `control.ack` is deliberately absent: a cancel arriving after a terminal answers with
    /// `hadRunningTask: false`, and treating that as a terminal would synthesise a second one.
    var isTerminal: Bool {
        switch self {
        case .turnFinal, .turnError, .turnCanceled, .turnOutcomeUnknown: return true
        default: return false
        }
    }
}

extension EventKind: Codable {
    init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

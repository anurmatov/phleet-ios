import Foundation

struct MessageDeletion: Decodable, Equatable, Sendable {
    let conversationId: String
    let eventId: String
    let seq: Int
}

struct ConversationActor: Decodable, Equatable, Sendable {
    let kind: String
    let id: String
    let name: String
}

/// Who and what an event belongs to.
///
/// Every field is optional. The envelope's identity is opaque to this client — it correlates on
/// `submissionId` and never derives meaning from any other member — and a required field that
/// the server one day omits would turn a renderable event into a decode failure.
struct EventIdentity: Equatable, Sendable, Decodable {
    let principalId: String?
    let channel: String?
    let conversationId: String?
    let submissionId: String?
    let turnId: String?
    /// 1-based.
    let attempt: Int?

    init(
        principalId: String? = nil,
        channel: String? = nil,
        conversationId: String? = nil,
        submissionId: String? = nil,
        turnId: String? = nil,
        attempt: Int? = nil
    ) {
        self.principalId = principalId
        self.channel = channel
        self.conversationId = conversationId
        self.submissionId = submissionId
        self.turnId = turnId
        self.attempt = attempt
    }
}

/// One event, in the shape it arrives in on both transports.
///
/// A stream frame whose `kind` is not a control frame is this envelope, **bare** — byte
/// identical to the same event inside a catch-up response's `events` array. There is no
/// wrapper object, so there is one decoder and one shape.
struct ConversationEvent: Equatable, Sendable {

    /// The envelope's own `protocol` field, verified rather than assumed.
    let protocolVersion: String?

    /// The dedupe key. Deduping on `seq` would not work: `conversation.replay_gap` carries
    /// `seq: null`.
    let eventId: String

    /// Signed and nullable on the wire.
    let seq: Int?

    let emittedAt: String?
    let kind: EventKind
    let identity: EventIdentity
    let actor: ConversationActor?
    private(set) var deletion: MessageDeletion?
    let reactionUpdate: ReactionUpdate?
    let payload: EventPayload

    init(
        eventId: String,
        seq: Int?,
        kind: EventKind,
        identity: EventIdentity = EventIdentity(),
        payload: EventPayload = .none,
        emittedAt: String? = nil,
        protocolVersion: String? = ProtocolVersion.current,
        actor: ConversationActor? = nil,
        reactionUpdate: ReactionUpdate? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.eventId = eventId
        self.seq = seq
        self.emittedAt = emittedAt
        self.kind = kind
        self.identity = identity
        self.actor = actor
        self.reactionUpdate = reactionUpdate
        self.payload = payload
    }
}

extension ConversationEvent: Decodable {

    private enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol"
        case eventId
        case seq
        case emittedAt
        case kind
        case identity
        case actor
        case payload
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        protocolVersion = try container.decodeIfPresent(String.self, forKey: .protocolVersion)
        eventId = try container.decode(String.self, forKey: .eventId)
        seq = try container.decodeIfPresent(Int.self, forKey: .seq)
        emittedAt = try container.decodeIfPresent(String.self, forKey: .emittedAt)

        let decodedKind = EventKind(rawValue: try container.decode(String.self, forKey: .kind))
        kind = decodedKind
        identity = try container.decodeIfPresent(EventIdentity.self, forKey: .identity)
            ?? EventIdentity()

        // An absent or non-object payload decodes to `.none` rather than throwing. Several
        // kinds carry no payload at all, and a kind this build has never seen may carry a shape
        // it has never seen either.
        let payloadContainer = try? container.nestedContainer(
            keyedBy: PayloadKey.self,
            forKey: .payload
        )
        actor = container.lenient(ConversationActor.self, .actor)
        deletion = decodedKind == .eventDeleted
            ? container.lenient(MessageDeletion.self, .payload) : nil
        reactionUpdate = decodedKind == .reactionUpdated
            ? container.lenient(ReactionUpdate.self, .payload) : nil
        payload = EventPayload(kind: decodedKind, container: payloadContainer)
    }

    /// When the event was written, or `nil` when it does not say or says it in a form this
    /// build cannot read. A time is for showing; nothing orders or correlates by it.
    var emittedDate: Date? {
        guard let emittedAt else { return nil }
        return ConversationEvent.parse(instant: emittedAt)
    }

    /// An ISO-8601 instant with an offset, with or without a fraction of a second: the server
    /// writes both.
    static func parse(instant: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: instant) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: instant)
    }

    /// Decodes one envelope from raw bytes.
    static func decode(from data: Data) throws -> ConversationEvent {
        try JSONDecoder().decode(ConversationEvent.self, from: data)
    }
}

// MARK: - Payload decoding

/// A string-keyed `CodingKey` so payload fields can be read by name without a struct per kind
/// that would then need its own tolerant-enum decoding.
private struct PayloadKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

private typealias PayloadContainer = KeyedDecodingContainer<PayloadKey>

extension EventPayload {

    fileprivate init(kind: EventKind, container: PayloadContainer?) {
        switch kind {
        case .submissionText:
            // `text` and the attachment descriptors are read; anything else on the payload is
            // ignored. A `text` that is absent or not a string stays `nil`, and a descriptor
            // that cannot be read costs that one descriptor, never the words beside it.
            self = .submissionText(
                SubmissionTextPayload(
                    text: EventPayload.string(container, "text"),
                    forwarded: PayloadKey(stringValue: "forwarded").flatMap {
                        container?.lenient(ForwardedMessage.self, $0)
                    },
                    attachments: EventPayload.attachments(container, "attachments"),
                    replyToEventId: EventPayload.string(container, "replyToEventId")
                )
            )

        case .submissionAccepted:
            self = .submissionAccepted(
                SubmissionAcceptedPayload(
                    disposition: Disposition(
                        rawValue: EventPayload.string(container, "disposition") ?? ""
                    )
                )
            )

        case .turnStarted:
            self = .turnStarted(TurnStartedPayload())

        case .turnProgress:
            self = .turnProgress(
                TurnProgressPayload(
                    activity: ProgressActivity(
                        rawValue: EventPayload.string(container, "activity") ?? ""
                    ),
                    toolName: EventPayload.string(container, "toolName")
                )
            )

        case .turnNotice:
            self = .turnNotice(
                TurnNoticePayload(
                    text: EventPayload.string(container, "text") ?? "",
                    truncated: EventPayload.bool(container, "truncated")
                )
            )

        case .turnRecoveredAnswer:
            self = .turnRecoveredAnswer(
                TurnRecoveredAnswerPayload(
                    text: EventPayload.string(container, "text") ?? "",
                    truncated: EventPayload.bool(container, "truncated"),
                    attachments: EventPayload.attachments(container, "attachments"),
                    proactive: EventPayload.bool(container, "proactive") ?? false,
                    replyToEventId: EventPayload.string(container, "replyToEventId")
                )
            )

        case .turnMessage:
            self = .turnMessage(
                TurnMessagePayload(
                    text: EventPayload.string(container, "text") ?? "",
                    truncated: EventPayload.bool(container, "truncated")
                )
            )

        case .turnFinal:
            self = .turnFinal(
                TurnFinalPayload(
                    // `completion: "idle"` legitimately carries empty text.
                    text: EventPayload.string(container, "text") ?? "",
                    completion: Completion(
                        rawValue: EventPayload.string(container, "completion") ?? ""
                    ),
                    isPartial: EventPayload.bool(container, "isPartial"),
                    truncated: EventPayload.bool(container, "truncated"),
                    mergedSubmissionIds: EventPayload.strings(container, "mergedSubmissionIds"),
                    attachments: EventPayload.attachments(container, "attachments"),
                    reactionOnly: EventPayload.bool(container, "reactionOnly") ?? false,
                    replyToEventId: EventPayload.string(container, "replyToEventId")
                )
            )

        case .turnError:
            self = .turnError(
                TurnErrorPayload(
                    code: EventPayload.string(container, "code") ?? "",
                    message: EventPayload.string(container, "message") ?? ""
                )
            )

        case .turnCanceled:
            self = .turnCanceled(
                TurnCanceledPayload(
                    reason: CancelReason(rawValue: EventPayload.string(container, "reason") ?? ""),
                    mergedSubmissionIds: EventPayload.strings(container, "mergedSubmissionIds")
                )
            )

        case .turnOutcomeUnknown:
            self = .turnOutcomeUnknown(
                TurnOutcomeUnknownPayload(
                    reason: OutcomeUnknownReason(
                        rawValue: EventPayload.string(container, "reason") ?? ""
                    )
                )
            )

        case .controlAck:
            self = .controlAck(
                ControlAckPayload(
                    target: EventPayload.string(container, "target"),
                    accepted: EventPayload.bool(container, "accepted"),
                    hadRunningTask: EventPayload.bool(container, "hadRunningTask")
                )
            )

        case .protocolRejected:
            self = .protocolRejected(
                ProtocolRejectedPayload(
                    code: EventPayload.string(container, "code") ?? "",
                    message: EventPayload.string(container, "message")
                )
            )

        case .conversationReplayGap:
            self = .replayGap(
                ReplayGapPayload(
                    fromSeq: EventPayload.int(container, "fromSeq"),
                    toSeq: EventPayload.int(container, "toSeq"),
                    retainedFloorSeq: EventPayload.int(container, "retainedFloorSeq")
                )
            )

        case .eventDeleted, .reactionUpdated, .unknown:
            self = .none
        }
    }

    private static func string(_ container: PayloadContainer?, _ name: String) -> String? {
        guard let container, let key = PayloadKey(stringValue: name) else { return nil }
        return try? container.decodeIfPresent(String.self, forKey: key)
    }

    private static func bool(_ container: PayloadContainer?, _ name: String) -> Bool? {
        guard let container, let key = PayloadKey(stringValue: name) else { return nil }
        return try? container.decodeIfPresent(Bool.self, forKey: key)
    }

    private static func int(_ container: PayloadContainer?, _ name: String) -> Int? {
        guard let container, let key = PayloadKey(stringValue: name) else { return nil }
        return try? container.decodeIfPresent(Int.self, forKey: key)
    }

    private static func attachments(
        _ container: PayloadContainer?,
        _ name: String
    ) -> [AttachmentDescriptor] {
        guard let container, let key = PayloadKey(stringValue: name) else { return [] }
        let list = try? container.decodeIfPresent(LossyList<AttachmentDescriptor>.self, forKey: key)
        return list?.items ?? []
    }

    private static func strings(_ container: PayloadContainer?, _ name: String) -> [String] {
        guard let container, let key = PayloadKey(stringValue: name) else { return [] }
        return (try? container.decodeIfPresent([String].self, forKey: key)) ?? []
    }
}

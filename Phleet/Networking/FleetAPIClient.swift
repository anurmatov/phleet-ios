import Foundation

/// Why an HTTPS call failed.
///
/// `unauthorized` is deliberately one case with nothing in it. Every auth failure is
/// indistinguishable by contract — expired code, already-burned code, unknown code, wrong
/// secret — and a richer type here would invite a UI that guesses which.
enum FleetAPIError: Error, Equatable, Sendable {
    /// Any `401`, from any route.
    case unauthorized
    /// A typed refusal the server named.
    case refused(ProtocolErrorCode, status: Int, message: String?)
    /// `429`, with the delay the server asked for.
    case rateLimited(retryAfterSeconds: Int)
    /// A status with no interpretable body.
    case unexpectedStatus(Int)
    /// The response's own `protocol` field was absent or not this version.
    case protocolMismatch(String?)
    /// The request never completed.
    case transport(String)
    /// The response completed and could not be read.
    case decoding(String)

    /// `409 agent_unavailable` — the agent this conversation is with does not accept chat now.
    var isAgentUnavailable: Bool {
        if case .refused(.agentUnavailable, _, _) = self { return true }
        return false
    }

    /// What to do about it.
    var treatment: FailureTreatment {
        switch self {
        case .unauthorized:
            return .reauthenticate
        case .refused(let code, let status, _):
            return ProtocolErrorCode.treatment(code: code, status: status)
        case .rateLimited:
            return .afterRetryAfter
        case .unexpectedStatus(let status):
            return status >= 500 ? .backoff : .clientDefect
        case .protocolMismatch, .decoding:
            return .clientDefect
        case .transport:
            return .backoff
        }
    }
}

/// The unversioned metadata response from Comms. Optional fields may be null or absent.
struct LinkPreview: Decodable, Equatable, Sendable {
    let url: URL
    var canonicalUrl: URL? = nil
    var title: String? = nil
    var description: String? = nil
    var siteName: String? = nil
    var imageUrl: URL? = nil
}

/// The chat service's HTTPS routes this app uses.
///
/// Signing in is not here: the orchestrator owns it (`ControlAPIClient.registerDevice`,
/// `mintToken`), and the token it issues is the one these routes take.
///
/// The access token is a parameter, and it is never placed in a URL on any of these — header
/// only. URLs are retained by intermediaries, access logs and crash reports. The access-proxy
/// service token, when there is one, is the implementation's: it belongs to the address, not to
/// the request.
protocol FleetAPIClient {
    func linkPreview(origin: URL, accessToken: String, url: URL) async -> LinkPreview?

    func deleteMessage(origin: URL, accessToken: String, conversationId: String, eventId: String) async throws

    func setReaction(origin: URL, accessToken: String, conversationId: String,
                     eventId: String, emoji: String, add: Bool) async throws -> ReactionsResponse

    func saveRoom(origin: URL, accessToken: String, id: String?, body: RoomBody) async throws -> RoomResponse
    func closeRoom(origin: URL, accessToken: String, id: String) async throws
    func muteRoom(origin: URL, accessToken: String, id: String, body: MuteRoomBody) async throws


    /// `GET /v1/session`
    func session(
        origin: URL,
        accessToken: String
    ) async throws -> SessionResponse

    func transcribeAudio(
        origin: URL, accessToken: String, data: Data, filename: String, mimeType: String
    ) async throws -> String

    func synthesizeSpeech(origin: URL, accessToken: String, text: String) async throws -> Data

    /// `POST /v1/conversations` — opens, or finds again, the conversation with `agent` that this
    /// person calls `externalRef`.
    func openConversation(
        origin: URL,
        accessToken: String,
        externalRef: String,
        agent: String,
        clientInstanceId: String
    ) async throws -> OpenConversationResponse

    /// `GET /v1/conversations/{id}/events`
    func catchUp(
        origin: URL,
        accessToken: String,
        conversationId: String,
        afterSeq: Int,
        limit: Int
    ) async throws -> CatchUpResponse

    /// Newest retained events strictly below the cursor, in ascending order.
    func history(
        origin: URL,
        accessToken: String,
        conversationId: String,
        beforeSeq: Int,
        limit: Int
    ) async throws -> CatchUpResponse

    func window(
        origin: URL, accessToken: String, conversationId: String, aroundEventId: String, limit: Int
    ) async throws -> CatchUpResponse

    func window(
        origin: URL, accessToken: String, conversationId: String, aroundSeq: Int, limit: Int
    ) async throws -> CatchUpResponse

    func searchConversation(
        origin: URL, accessToken: String, conversationId: String, query: String,
        beforeSeq: Int?, limit: Int
    ) async throws -> ConversationSearchResponse

    /// `POST /v1/conversations/{id}/submissions`
    func forward(origin: URL, accessToken: String, conversationId: String,
                 body: ForwardBody) async throws -> SubmissionAcceptedResponse

    func submit(
        origin: URL,
        accessToken: String,
        conversationId: String,
        body: SubmissionBody
    ) async throws -> SubmissionAcceptedResponse

    /// `POST /v1/conversations/{id}/cursor`
    func advanceCursor(
        origin: URL,
        accessToken: String,
        conversationId: String,
        body: CursorBody
    ) async throws -> CursorAcceptedResponse

    /// `GET /v1/conversations` — the caller's own conversations, most recently active first.
    func conversations(
        origin: URL,
        accessToken: String
    ) async throws -> ConversationListResponse

    /// `POST /v1/conversations/{id}:cancel` — asks the agent to stop. The answer says the request
    /// was taken; what it did arrives as events.
    func cancel(
        origin: URL,
        accessToken: String,
        conversationId: String,
        body: CancelBody
    ) async throws -> CancelAcceptedResponse

    /// `POST /v1/conversations/{id}/attachments` — reserves a slot for one image.
    func reserveAttachment(
        origin: URL,
        accessToken: String,
        conversationId: String,
        body: ReserveAttachmentBody
    ) async throws -> ReserveAttachmentResponse

    /// `PUT /v1/attachments/{attachmentId}/content` — uploads the bytes.
    ///
    /// Takes the reservation's `uploadToken`, **not** the access token: the route never looks at
    /// a sign-in, and a sign-in presented to it is refused.
    func uploadAttachment(
        origin: URL,
        uploadToken: String,
        attachmentId: String,
        contentType: String,
        data: Data
    ) async throws -> SealedAttachmentResponse

    /// `GET /v1/attachments/{attachmentId}/content` — the bytes, with the phone's own sign-in.
    func attachmentContent(
        origin: URL,
        accessToken: String,
        attachmentId: String
    ) async throws -> Data
}

extension FleetAPIClient {
    func forward(origin: URL, accessToken: String, conversationId: String,
                 body: ForwardBody) async throws -> SubmissionAcceptedResponse {
        throw FleetAPIError.unexpectedStatus(501)
    }

    func deleteMessage(origin: URL, accessToken: String, conversationId: String, eventId: String) async throws {
        throw FleetAPIError.unexpectedStatus(501)
    }

    func linkPreview(origin: URL, accessToken: String, url: URL) async -> LinkPreview? { nil }

    func setReaction(origin: URL, accessToken: String, conversationId: String,
                     eventId: String, emoji: String, add: Bool) async throws -> ReactionsResponse {
        throw FleetAPIError.unexpectedStatus(501)
    }

    func saveRoom(origin: URL, accessToken: String, id: String?, body: RoomBody) async throws -> RoomResponse {
        throw FleetAPIError.unexpectedStatus(501)
    }

    func closeRoom(origin: URL, accessToken: String, id: String) async throws {
        throw FleetAPIError.unexpectedStatus(501)
    }

    func muteRoom(origin: URL, accessToken: String, id: String, body: MuteRoomBody) async throws {
        throw FleetAPIError.unexpectedStatus(501)
    }
}

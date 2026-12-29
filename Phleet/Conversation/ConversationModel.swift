import Foundation
import Observation

/// One thread: open it, attach the stream, catch up, send, and keep the connection alive.
///
/// A cold open reads one page below the first open's nextSeq. The page cursor bridges that
/// snapshot to forward catch-up, even if the stream attaches at a newer live floor.
///
/// The attach order is deliberate and is the decision the whole type is built around. The stream
/// is attached **before** forward catch-up is issued, because catch-up-then-attach leaves an interval
/// between the read and the upgrade in which appended events belong to neither, and the client
/// cannot tell a quiet interval from a lossy one. Buffering from `hello` onward means there is
/// no interval at all, and one code path serves first connect, clean resume and post-`4413`
/// recovery alike.
@MainActor
@Observable
final class ConversationModel {

    /// One durable thread per agent. Client-chosen, and what makes open idempotent across
    /// reinstall, signing in again, and the dashboard: a conversation is found again by the
    /// person, the agent and this reference, so the same person opening "main" with the same
    /// agent from the phone or the browser gets the same conversation. Each agent has a single
    /// model context, so more than one thread with it would look separate without being so.
    nonisolated static let externalRef = ChatThread.externalRef

    /// A hard stop on paging, so a server that always reports `hasMore` cannot spin the app.
    nonisolated static let maxCatchUpPages = 200

    /// The initial round plus the one an overflow owes.
    nonisolated static let maxCatchUpRoundsPerAttach = 2

    /// Cursor writes are coalesced to at most one per this interval.
    nonisolated static let cursorCoalescingSeconds: Double = 5

    enum ConnectionState: Equatable, Sendable {
        case idle
        case connecting
        case live
        /// Backing off before the next attempt.
        case waiting(seconds: Int)
        case rateLimited(seconds: Int)
        /// `4409`. Automatic reconnect is switched off, not merely delayed.
        case superseded
        /// `4403`. Terminal, no retry.
        case notPermitted
        /// The thread itself is gone or refused.
        case unavailable
        /// `agent_unavailable`: chat is off for this agent. Someone turns it on in the agent's
        /// settings; asking again until then changes nothing, so nothing is retried.
        case agentUnavailable
        /// The device credential is dead.
        case revoked
        /// Nothing is reachable. The thread stays readable and sending still works, because
        /// sending is HTTPS.
        case offline
    }

    /// Why a send did not land.
    enum SendFailure: Equatable, Sendable {
        /// Over `inboundTextBytes`. Surfaced against the composer, never retried.
        case tooLarge
        /// `409 idempotency_conflict` — a defect in local id generation. Surfaced, and never
        /// worked around by generating a new id.
        case idempotencyConflict
        /// `409 agent_unavailable` — chat was turned off for this agent. Nothing was sent.
        case agentUnavailable
        /// `400 reply_target_not_found` — the message this one answers is no longer in the
        /// thread, and the server refused the reply whole. Nothing was sent.
        case replyTargetGone
        /// Anything else. "Not known to have happened", which is not the same as "did not
        /// happen": a retry reuses the same ids.
        case notKnownToHaveHappened
    }

    /// Why a stop was not sent.
    enum StopFailure: Equatable, Sendable {
        /// `409 agent_unavailable` — chat was turned off for this agent.
        case agentUnavailable
        /// The request did not complete. Nothing is known to have been stopped.
        case notSent
    }

    /// Why an image could not be attached, or could not be sent.
    enum AttachmentFailure: Equatable, Sendable {
        /// Not an image this phone can read, or one that cannot be brought under the size limit.
        case unreadable
        /// More than a message may carry.
        case tooMany
        /// This server has no attachment routes: images are a separate switch on the chat
        /// service, and it is off.
        case unsupportedServer
        /// The server refused the image.
        case refused
        /// The upload did not complete. The message was not sent, and the draft is kept.
        case notSent
        /// A file larger than the server takes. Unlike a photo, a file cannot be made smaller.
        case fileTooLarge
        /// The server takes pictures and no other file: it is older than files in chat.
        case filesUnsupported
    }

    /// Something picked for the message being written, not yet uploaded: a picture, already
    /// prepared as JPEG or GIF, or any other file, with its bytes as they are.
    struct OutgoingImage: Equatable, Sendable, Identifiable {
        let id: String
        /// The bytes that go up: a prepared still, an original GIF, or a file.
        let jpeg: Data
        /// Not a picture: named in the composer rather than drawn, and sent as a file.
        var isFile = false
        /// A label for the server and for whoever saves the file. Never a path.
        var fileName = "image.jpg"
        var imageContentType = "image/jpeg"
    }

    /// A submission this device sent, kept so a retry can reuse its identifiers.
    struct PendingSubmission: Equatable, Sendable {
        let submissionId: String
        let idempotencyKey: String
        let text: String
        /// What was uploaded for it. A retry names the same attachments: they are bound to this
        /// submission and to no other.
        var attachments: [SubmissionAttachmentRef] = []
        /// The `eventId` of the message it answers. A retry answers the same one.
        var replyToEventId: String?
        var transcribed = false
    }

    enum CycleOutcome: Equatable, Sendable {
        case closed(CloseAction)
        /// The cycle could not start; try again after a backoff.
        case retry
        /// The cycle could not start and the server named a delay; try again after exactly that.
        case retryAfter(seconds: Int)
        /// Stop entirely.
        case stop
    }

    /// What opening the conversation produced.
    ///
    /// A typed outcome rather than an optional: `openConversation` sets the connection state on
    /// its way out, so inferring "retryable" from that state afterwards reads whatever it just
    /// wrote and can only ever answer one way.
    private enum OpenOutcome {
        case opened(OpenConversationResponse)
        case retry
        case retryAfter(seconds: Int)
        case stop
    }

    // MARK: - Dependencies

    private let api: FleetAPIClient
    private let stream: ConversationStream
    private let tokens: AccessTokenHolder
    let origin: URL
    let speechAudio: ConversationSpeech

    /// The agent this thread is with. Fixed for the model's life: a conversation is with one
    /// agent, and another agent is another model.
    let agent: ChatAgent
    var room: ConversationSummary?
    private(set) var roomUnavailable = false
    @ObservationIgnored var onRoomUnavailable: (() async -> Void)?
    private(set) var roomStops: Set<String> = []

    private let clientInstanceId: String
    private let clock: MonotonicClock
    private let sleep: (Double) async -> Void
    private let randomFraction: () -> Double
    private let newIdentifier: () -> String

    // MARK: - Observable state

    private(set) var machine = TurnStateMachine()
    private(set) var reactions = ReactionState()
    private(set) var reactionWrites: Set<String> = []
    var reactionFailure: String?
    var deleteFailure: String?
    @ObservationIgnored var onMessageDeleted: (() -> Void)?

    func deleteMessage(_ eventID: String) async {
        guard let conversationId, !machine.deletedEventIDs.contains(eventID) else { return }
        do {
            try await tokens.authorized { token in
                try await api.deleteMessage(origin: origin, accessToken: token,
                                            conversationId: conversationId, eventId: eventID)
            }
            removeMessage(eventID)
        } catch FleetAPIError.refused(_, 403, _) {
            deleteFailure = String(localized: "You don’t have permission to delete this message.")
        } catch {
            if !machine.deletedEventIDs.contains(eventID) {
                deleteFailure = String(localized: "Could not delete this message. Please try again.")
            }
        }
    }

    private func removeMessage(_ eventID: String, deletedSeq: Int? = nil) {
        // A local DELETE can mark the ID before the stream supplies the original sequence.
        if let deletedSeq { machine.retireEcho(deletedSeq: deletedSeq) }
        guard !machine.deletedEventIDs.contains(eventID) else { return }
        machine.deleteMessage(eventID)
        detachedHistory?.transcript.deleteMessage(eventID)
        reactions.snapshot([], for: eventID, asOf: Int.max)
        if replyingTo?.eventId == eventID { cancelReply() }
        if pendingMessageID == eventID { pendingMessageID = nil }
        if searchMatches.contains(where: { $0.eventId == eventID }) {
            closeSearch()
        } else if scrollTargetEventID == eventID {
            focusSearchEvent(nil)
        }
        onMessageDeleted?()
    }

    private(set) var reactionsClosed = false
    private(set) var reactionsAvailable = false

    var canReact: Bool { reactionsAvailable && conversationId != nil && !roomUnavailable && !reactionsClosed }

    func setReaction(eventID: String, emoji: String, add: Bool) async {
        guard canReact, let conversationId, reactionWrites.insert(eventID).inserted else { return }
        defer { reactionWrites.remove(eventID) }
        do {
            let response = try await tokens.authorized { token in
                try await api.setReaction(origin: origin, accessToken: token, conversationId: conversationId,
                                          eventId: eventID, emoji: emoji, add: add)
            }
            guard response.eventId == eventID else { return }
            reactions.snapshot(response.reactions, for: eventID, asOf: response.reactionsAsOfSeq)
        } catch FleetAPIError.refused(let code, _, _) {
            switch code.rawValue {
            case "conversation_closed":
                reactionsClosed = true
                reactionFailure = String(localized: "This conversation is closed.")
            case "reaction_target_not_found":
                reactionFailure = String(localized: "This message is no longer available.")
            case "invalid_emoji":
                reactionFailure = String(localized: "Choose one emoji.")
            case "reaction_limit":
                reactionFailure = String(localized: "This message has reached its reaction limit.")
            default:
                reactionFailure = String(localized: "Could not update the reaction.")
            }
        } catch {
            reactionFailure = String(localized: "Could not update the reaction.")
        }
    }

    private(set) var connectionState: ConnectionState = .idle
    private(set) var limits: SessionLimits
    private(set) var conversationId: String?
    private(set) var sendFailure: SendFailure?

    /// `afterSeq` values this client has processed up to. Starts at the cold-start cursor.
    private(set) var lastAppliedSeq = CatchUpCursor.coldStart
    @ObservationIgnored var onActivity: ((Date) -> Void)?

    private var initialBeforeSeq: Int?
    private var initializedHistory = false
    private var oldestLoadedSeq: Int?
    private(set) var hasOlderHistory = false
    private(set) var isLoadingOlderHistory = false

    private(set) var searchMatches: [ConversationSearchMatch] = []
    private(set) var searchIndex: Int?
    private(set) var hasOlderMatches = false
    private(set) var isSearching = false
    private(set) var searchError = false
    private(set) var submittedQuery: String?
    private(set) var detachedHistory: DetachedHistory?
    var pendingMessageID: String?
    var messageUnavailable = false
    private(set) var highlightedEventID: String?
    private(set) var quoteScrollEventID: String?
    var scrollTargetEventID: String? { quoteScrollEventID ?? highlightedEventID }
    var canFollowLive: Bool { detachedHistory == nil && scrollTargetEventID == nil }
    private(set) var searchScrollRevision = 0
    @ObservationIgnored private(set) var searchTask: Task<Void, Never>?
    @ObservationIgnored private var searchGeneration = 0

    struct DetachedHistory {
        var events: [ConversationEvent]
        var hasOlder: Bool
        var hasNewer: Bool
        var nextAfterSeq: Int
        var transcript: TurnStateMachine

        init(events: [ConversationEvent], hasOlder: Bool, hasNewer: Bool, nextAfterSeq: Int,
             deleted: Set<String> = []) {
            var seen: Set<Int> = []
            self.events = events.sorted { ($0.seq ?? 0) < ($1.seq ?? 0) }.filter { event in
                guard let seq = event.seq else { return false }
                return seen.insert(seq).inserted
            }
            self.hasOlder = hasOlder
            self.hasNewer = hasNewer
            self.nextAfterSeq = nextAfterSeq
            var transcript = TurnStateMachine()
            for event in self.events { transcript.apply(event) }
            for id in deleted { transcript.deleteMessage(id) }
            self.transcript = transcript
        }
    }

    var displayedTranscript: TurnStateMachine { detachedHistory?.transcript ?? machine }

    // MARK: - Stopping

    private(set) var stopFailure: StopFailure?

    /// How many acknowledgements had been seen when a stop was asked for. `nil` when none is
    /// outstanding.
    private var stopAckBaseline: Int?

    /// A stop was asked for and the turn has not ended yet. Over when the turn ends or the
    /// agent acknowledges, whichever comes first — both arrive as events, never as the answer to
    /// the request.
    var isStopping: Bool {
        guard let baseline = stopAckBaseline else { return false }
        return machine.hasRunningTurn && machine.controlAckCount == baseline
    }

    /// Whether there is a running turn to stop and no stop already on its way.
    var canStop: Bool {
        conversationId != nil && machine.hasRunningTurn && !isStopping
    }

    // MARK: - Images

    /// The most a message may carry. The server refuses a fifth.
    nonisolated static let maxImagesPerMessage = 4

    /// Images picked for the message being written.
    private(set) var draftImages: [OutgoingImage] = []
    private(set) var attachmentFailure: AttachmentFailure?

    /// The images of the message being sent are on their way up.
    private(set) var isUploading = false
    private(set) var isPreparingAttachments = false
    private var batchAttachmentTooLarge = false

    /// Learned from a refusal: this server takes no images. The picker is withdrawn and the
    /// composer says why, rather than offering something that cannot work.
    private(set) var attachmentsUnsupported = false

    /// The bytes of the images in this thread.
    let images: AttachmentImages

    var canAddImage: Bool {
        !attachmentsUnsupported && !isUploading && !isPreparingAttachments && draftImages.count < Self.maxImagesPerMessage
    }

    /// Claim the whole picker batch before starting any asynchronous imports.
    func beginAttachmentPreparation() -> Bool {
        guard canAddImage else { return false }
        isPreparingAttachments = true
        batchAttachmentTooLarge = false
        return true
    }

    func finishAttachmentPreparation() {
        if batchAttachmentTooLarge { attachmentFailure = .fileTooLarge }
        batchAttachmentTooLarge = false
        isPreparingAttachments = false
    }

    // MARK: - Replying

    /// The message the one being written answers, when it answers one. Kept with the thread, so
    /// leaving the screen and coming back does not lose what was being answered.
    private(set) var replyingTo: QuotedMessage?

    /// Starts a reply to a message of this thread.
    func startReply(to message: QuotedMessage) {
        guard !machine.deletedEventIDs.contains(message.eventId) else { return }
        replyingTo = message
        if sendFailure == .replyTargetGone {
            sendFailure = nil
        }
    }

    func cancelReply() {
        replyingTo = nil
    }

    // MARK: - Observable history, for assertions and for logging

    /// One entry per stream attach, in order. Every one is a live-tail floor.
    private(set) var attachFloors: [Int] = []
    /// One entry per catch-up request, in order.
    private(set) var catchUpCursors: [Int] = []
    /// One entry per catch-up round (a round is one full paging run).
    private(set) var catchUpRounds = 0
    /// The close action the last connection produced.
    private(set) var lastCloseAction: CloseAction?
    /// Faults this client caused, surfaced rather than retried identically.
    private(set) var clientDefects: [String] = []
    /// How many times a cursor reset to the recovery floor. Logged, never silent.
    private(set) var invalidCursorRecoveries = 0

    /// How many times the live buffer overflowed while catching up.
    ///
    /// Observable rather than private because an overflow is not a silent event: each one owes a
    /// catch-up round, and "it happened and was recovered" has to be distinguishable from "it
    /// never happened".
    private(set) var liveBufferOverflows = 0

    // MARK: - Private state

    private var buffer: BoundedLiveBuffer
    private var policy = ReconnectPolicy()
    private var pending: [String: PendingSubmission] = [:]
    private var retainedFloorSeq = 0
    private var isApplyingLive = false
    private var didSpendFreeReauthentication = false
    private var lastCursorWriteAt: Double?
    private var writtenDeliveredSeq = 0
    private let prepareImage: (Data) -> Data?

    /// Attachment identifiers by picked image, so a send that is tried again does not upload
    /// the same bytes twice.
    private var uploadedAttachmentIds: [String: String] = [:]
    private let onMessageSent: ((ChatAgent) -> Void)?

    init(
        api: FleetAPIClient,
        stream: ConversationStream,
        tokens: AccessTokenHolder,
        origin: URL,
        agent: ChatAgent,
        clientInstanceId: String,
        limits: SessionLimits = .documentedDefaults,
        room: ConversationSummary? = nil,
        onMessageSent: ((ChatAgent) -> Void)? = nil,
        clock: MonotonicClock = SystemMonotonicClock(),
        newIdentifier: @escaping () -> String = ClientIdentifier.random,
        randomFraction: @escaping () -> Double = { Double.random(in: 0...1) },
        prepareImage: @escaping (Data) -> Data? = { ImagePreparation.jpeg(from: $0) },
        sleep: @escaping (Double) async -> Void = { seconds in
            try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
        }
    ) {
        self.api = api
        self.stream = stream
        self.tokens = tokens
        self.origin = origin
        self.agent = agent
        self.room = room
        self.onMessageSent = onMessageSent
        self.clientInstanceId = clientInstanceId
        self.limits = limits
        self.clock = clock
        self.newIdentifier = newIdentifier
        self.randomFraction = randomFraction
        self.sleep = sleep
        self.prepareImage = prepareImage
        self.buffer = BoundedLiveBuffer(capacity: limits.outboundBufferEvents)
        self.speechAudio = ConversationSpeech(
            audio: DeviceConversationAudio(),
            transcribe: { bytes in
                try await tokens.authorized { token in
                    try await api.transcribeAudio(
                        origin: origin, accessToken: token, data: bytes,
                        filename: "dictation.m4a", mimeType: "audio/mp4"
                    )
                }
            },
            synthesize: { text in
                try await tokens.authorized { token in
                    try await api.synthesizeSpeech(origin: origin, accessToken: token, text: text)
                }
            }
        )
        self.images = AttachmentImages { attachmentId in
            try await tokens.authorized { token in
                try await api.attachmentContent(
                    origin: origin,
                    accessToken: token,
                    attachmentId: attachmentId
                )
            }
        }
    }

    // MARK: - Composer

    /// Whether the composer will send this text.
    ///
    /// Measured in **UTF-8 bytes, not characters**: the server's limit is a byte limit, and a
    /// message of emoji reaches it at a quarter of the character count.
    func isWithinInboundLimit(_ text: String) -> Bool {
        text.utf8.count <= limits.inboundTextBytes
    }

    /// Adds a picked image to the message being written.
    ///
    /// Converted here, before anything is sent: the server takes no HEIC, which is what the
    /// camera writes, and a photo straight from the library is larger than it needs to be.
    @discardableResult
    func addImage(_ data: Data) -> Bool {
        attachmentFailure = nil
        guard draftImages.count < Self.maxImagesPerMessage else {
            attachmentFailure = .tooMany
            return false
        }
        if GIFFrames.isGIF(data) {
            guard data.count <= Self.maxFileBytes else {
                reportAttachmentTooLarge()
                return false
            }
            guard GIFFrames(data) != nil else {
                attachmentFailure = .unreadable
                return false
            }
            draftImages.append(OutgoingImage(
                id: newIdentifier(), jpeg: data, fileName: "image.gif", imageContentType: "image/gif"
            ))
            return true
        }
        guard let jpeg = prepareImage(data) else {
            attachmentFailure = .unreadable
            return false
        }
        draftImages.append(OutgoingImage(id: newIdentifier(), jpeg: jpeg))
        return true
    }

    /// The largest file the server takes.
    nonisolated static let maxFileBytes = 8 * 1024 * 1024

    /// Adds a file that is not a picture to the message being written, as it is.
    ///
    /// Nothing is converted and nothing is read: the agent opens it with its own tools. The name
    /// is kept as a label only, reduced to its last component.
    @discardableResult
    func addFile(_ data: Data, named name: String) -> Bool {
        attachmentFailure = nil
        guard draftImages.count < Self.maxImagesPerMessage else {
            attachmentFailure = .tooMany
            return false
        }
        guard !data.isEmpty else {
            attachmentFailure = .unreadable
            return false
        }
        guard data.count <= Self.maxFileBytes else {
            reportAttachmentTooLarge()
            return false
        }
        draftImages.append(
            OutgoingImage(
                id: newIdentifier(),
                jpeg: data,
                isFile: true,
                fileName: Self.label(forFileNamed: name)
            )
        )
        return true
    }

    func reportAttachmentTooLarge() {
        if isPreparingAttachments { batchAttachmentTooLarge = true }
        attachmentFailure = .fileTooLarge
    }

    /// A file's name as a label: its last path component, at most 120 characters, and `file`
    /// when nothing is left.
    nonisolated static func label(forFileNamed name: String) -> String {
        let last = name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let cleaned = last.filter { !$0.isNewline && $0 != "\u{0}" }
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "file" : String(cleaned.prefix(120))
    }

    func removeImage(id: String) {
        draftImages.removeAll { $0.id == id }
        uploadedAttachmentIds[id] = nil
        attachmentFailure = nil
    }

    /// Sends a new message, with whatever images were picked for it.
    ///
    /// The images go up first, each to a slot reserved for it, and the message names them. An
    /// upload that fails sends nothing: the words and the images stay in the composer, and
    /// `nil` comes back with `attachmentFailure` saying why.
    @discardableResult
    func send(_ text: String, transcribed: Bool = false) async -> PendingSubmission? {
        guard !roomUnavailable, !isPreparingAttachments, !isUploading else { return nil }
        sendFailure = nil
        attachmentFailure = nil

        guard isWithinInboundLimit(text) else {
            // Blocked locally, and the `413` path below still exists: the server's limit is the
            // authority and can change.
            sendFailure = .tooLarge
            return nil
        }

        var references: [SubmissionAttachmentRef] = []
        var descriptors: [AttachmentDescriptor] = []
        if !draftImages.isEmpty {
            guard let conversationId else {
                attachmentFailure = .notSent
                return nil
            }
            isUploading = true
            defer { isUploading = false }

            for image in draftImages {
                do {
                    let attachmentId = try await upload(image, to: conversationId)
                    references.append(
                        SubmissionAttachmentRef(
                            attachmentId: attachmentId,
                            kind: image.isFile ? Self.fileKind : "image"
                        )
                    )
                    descriptors.append(
                        image.isFile
                            ? AttachmentDescriptor(
                                attachmentId: attachmentId,
                                kind: "other",
                                contentType: Self.fileContentType,
                                byteSize: image.jpeg.count,
                                fileName: image.fileName
                            )
                            : AttachmentDescriptor(
                                attachmentId: attachmentId,
                                contentType: image.imageContentType,
                                byteSize: image.jpeg.count
                            )
                    )
                } catch {
                    var failure = Self.attachmentFailure(for: error)
                    // A server from before files answers a file with the refusal it gives a
                    // picture type it does not take. Said as what it is, and the draft is kept
                    // so the pictures in it can still go.
                    if image.isFile, case .refused(_, let status, _)? = error as? FleetAPIError,
                       status == 415 {
                        failure = .filesUnsupported
                    }
                    if failure == .unsupportedServer {
                        attachmentsUnsupported = true
                        draftImages = []
                        uploadedAttachmentIds = [:]
                    }
                    attachmentFailure = failure
                    return nil
                }
            }
            draftImages = []
            uploadedAttachmentIds = [:]
        }

        let submission = PendingSubmission(
            submissionId: newIdentifier(),
            idempotencyKey: newIdentifier(),
            text: text,
            attachments: references,
            replyToEventId: replyingTo?.eventId,
            transcribed: transcribed
        )
        pending[submission.submissionId] = submission
        machine.registerLocalSubmission(
            id: submission.submissionId,
            text: text,
            attachments: descriptors,
            replyToEventId: submission.replyToEventId
        )
        // The reply is on its way with this message; the next one answers nothing.
        replyingTo = nil
        await post(submission)
        return submission
    }

    /// What a file is declared as. The server records its own choice and never this one.
    private nonisolated static let fileContentType = "application/octet-stream"
    private nonisolated static let fileKind = "file"

    /// Reserves a slot, uploads the bytes into it, and keeps them for the row that shows them.
    private func upload(_ image: OutgoingImage, to conversationId: String) async throws -> String {
        if let uploaded = uploadedAttachmentIds[image.id] {
            return uploaded
        }
        let contentType = image.isFile ? Self.fileContentType : image.imageContentType
        let body = ReserveAttachmentBody(
            kind: image.isFile ? Self.fileKind : "image",
            contentType: contentType,
            byteSize: image.jpeg.count,
            sha256: ImagePreparation.sha256Hex(image.jpeg),
            fileName: image.fileName
        )
        let reservation = try await tokens.authorized { token in
            try await api.reserveAttachment(
                origin: origin,
                accessToken: token,
                conversationId: conversationId,
                body: body
            )
        }
        // The upload route takes the reservation's token and no sign-in. The token is used here,
        // once, and kept nowhere.
        _ = try await api.uploadAttachment(
            origin: origin,
            uploadToken: reservation.uploadToken,
            attachmentId: reservation.attachmentId,
            contentType: contentType,
            data: image.jpeg
        )
        uploadedAttachmentIds[image.id] = reservation.attachmentId
        // Kept for the row that draws it. A file is named there, not drawn, and is not kept.
        if !image.isFile {
            images.store(image.jpeg, for: reservation.attachmentId)
        }
        return reservation.attachmentId
    }

    /// A route that is not there answers with a bare `404` or `405`, which is how a server
    /// without attachments says so: its attachment routes are not mapped at all. A `404` the
    /// server *named* is about the conversation or the attachment, and is a refusal.
    private static func attachmentFailure(for error: Error) -> AttachmentFailure {
        switch error as? FleetAPIError {
        case .unexpectedStatus(let status)? where status == 404 || status == 405:
            return .unsupportedServer
        case .refused(.unsupportedAttachments, _, _)?:
            return .unsupportedServer
        case .refused?, .unexpectedStatus?, .protocolMismatch?, .decoding?, .unauthorized?:
            return .refused
        case .rateLimited?, .transport?, nil:
            return .notSent
        }
    }

    // MARK: - Stopping the running turn

    /// Asks the agent to stop the turn that is running in this thread.
    ///
    /// The answer only says the request was taken. What it did arrives as events: the turn's own
    /// cancelled terminal, or an acknowledgement that nothing was running. So nothing here marks
    /// anything as stopped.
    func stopRoomTurn(_ submissionId: String, owner: Bool) async {
        // Room events identify the agent, but do not prove who authored all merged inputs.
        // Until the server exposes that decision, never guess member cancellability.
        guard owner, room != nil, !roomUnavailable, let conversationId,
              let record = machine.record(submissionId), record.state == .working,
              let actor = record.actor, actor.kind == "agent",
              roomStops.insert(submissionId).inserted else { return }
        stopFailure = nil
        do {
            _ = try await tokens.authorized { token in
                try await api.cancel(
                    origin: origin, accessToken: token, conversationId: conversationId,
                    body: CancelBody(scope: .current, agent: actor.id, targetSubmissionId: submissionId)
                )
            }
        } catch {
            stopFailure = .notSent
        }
        roomStops.remove(submissionId)
    }

    func stop() async {
        guard room == nil, let conversationId, canStop else { return }
        stopFailure = nil
        stopAckBaseline = machine.controlAckCount

        do {
            _ = try await tokens.authorized { token in
                try await api.cancel(
                    origin: origin,
                    accessToken: token,
                    conversationId: conversationId,
                    body: CancelBody(scope: .current)
                )
            }
        } catch FleetAPIError.refused(.agentUnavailable, _, _) {
            stopAckBaseline = nil
            stopFailure = .agentUnavailable
        } catch {
            stopAckBaseline = nil
            stopFailure = .notSent
        }
    }

    /// Retries a send that did not land.
    ///
    /// **Reuses the same `submissionId` and `idempotencyKey`. Always.** A non-2xx response never
    /// means "did not happen"; it means "not known to have happened", and minting a fresh id on
    /// retry is how one message becomes two turns.
    func retrySend(submissionId: String) async {
        guard let submission = pending[machine.localSubmissionId(for: submissionId)] else {
            return
        }
        await post(submission)
    }

    /// The explicit "Send again" on a `turn.outcome_unknown`.
    ///
    /// The single exception to the reuse rule, and it exists only behind this tap: the person is
    /// deliberately submitting a second time, so this is a **new** submission with new
    /// identifiers. There is no automatic retry anywhere — the server never auto-reruns and
    /// neither does the client.
    ///
    /// Only for a message this device sent. A row restored from history, with no send of this
    /// device's behind it, offers nothing to send: reading history never submits.
    @discardableResult
    func sendAgain(after submissionId: String) async -> PendingSubmission? {
        guard !isPreparingAttachments, !isUploading, let previous = pending[machine.localSubmissionId(for: submissionId)] else {
            return nil
        }
        // An attachment is bound to the submission it went with, so a second submission needs
        // its own. The bytes are still here from the first upload; they go up again.
        if draftImages.isEmpty {
            draftImages = previous.attachments.compactMap { reference in
                images.data(for: reference.attachmentId).map {
                    let gif = GIFFrames.isGIF($0)
                    return OutgoingImage(
                        id: newIdentifier(), jpeg: $0,
                        fileName: gif ? "image.gif" : "image.jpg",
                        imageContentType: gif ? "image/gif" : "image/jpeg"
                    )
                }
            }
        }
        return await send(previous.text, transcribed: previous.transcribed)
    }

    private func post(_ submission: PendingSubmission) async {
        guard let conversationId else {
            sendFailure = .notKnownToHaveHappened
            return
        }

        let body = SubmissionBody(
            type: .create,
            submissionId: submission.submissionId,
            idempotencyKey: submission.idempotencyKey,
            text: submission.text,
            attachments: submission.attachments.isEmpty ? nil : submission.attachments,
            replyToEventId: submission.replyToEventId,
            transcribed: submission.transcribed
        )

        do {
            let receipt = try await tokens.authorized { token in
                try await api.submit(
                    origin: origin,
                    accessToken: token,
                    conversationId: conversationId,
                    body: body
                )
            }
            sendFailure = nil
            if room == nil { onMessageSent?(agent) }
            // The receipt is what joins this device's echo to the row the server wrote: its
            // `acceptedSeq` is the seq of that submission's `submission.text`. A send that ended
            // without one stays unconfirmed until a retry's receipt resolves it.
            machine.reconcileReceipt(
                localSubmissionId: submission.submissionId,
                acceptedSeq: receipt.acceptedSeq
            )
            // A receipt can beat its event. An already applied receipt is only a replay.
            if let accepted = receipt.acceptedSeq, accepted > lastAppliedSeq {
                onActivity?(.now)
            }
        } catch FleetAPIError.refused(.payloadTooLarge, _, _) {
            sendFailure = .tooLarge
        } catch FleetAPIError.refused(.idempotencyConflict, _, _) {
            clientDefects.append("submission.idempotencyKey")
            sendFailure = .idempotencyConflict
        } catch FleetAPIError.refused(.agentUnavailable, _, _) {
            sendFailure = .agentUnavailable
        } catch FleetAPIError.refused(.unknown(Self.replyTargetNotFound), _, _) {
            // A code this build knows by name only: the server added it with replies.
            sendFailure = .replyTargetGone
        } catch {
            sendFailure = .notKnownToHaveHappened
        }
    }

    private nonisolated static let replyTargetNotFound = "reply_target_not_found"

    // MARK: - Cursor

    /// Writes the delivered/read cursor, coalesced.
    ///
    /// Best effort in every direction: a failure never blocks rendering or sending, and never
    /// rolls back applied local state. Cursor advance is HTTPS only — the socket is
    /// receive-mostly.
    func advanceCursor(force: Bool = false) async {
        guard let conversationId, lastAppliedSeq > writtenDeliveredSeq else { return }

        let now = clock.uptimeSeconds
        if !force, let last = lastCursorWriteAt, now - last < Self.cursorCoalescingSeconds {
            return
        }
        lastCursorWriteAt = now

        let delivered = lastAppliedSeq
        // `readSeq` never exceeds `deliveredSeq`: the server refuses that with `invalid_cursor`
        // and writes nothing.
        let body = CursorBody(
            clientInstanceId: clientInstanceId,
            deliveredSeq: delivered,
            readSeq: delivered
        )

        do {
            _ = try await tokens.authorized { token in
                try await api.advanceCursor(
                    origin: origin,
                    accessToken: token,
                    conversationId: conversationId,
                    body: body
                )
            }
            writtenDeliveredSeq = delivered
        } catch FleetAPIError.refused(.invalidCursor, _, _) {
            // Here this is a *client* defect — a malformed body, or a `readSeq` above
            // `deliveredSeq`. Surfaced as such, not retried identically until it succeeds.
            clientDefects.append("cursor.body")
        } catch {
            // Retried on the next coalescing window.
        }
    }

    // MARK: - Connection

    /// Runs attach cycles until the connection is disarmed or terminal.
    func run() async {
        while !Task.isCancelled && !roomUnavailable {
            switch await runOnce() {
            case .stop:
                return

            case .retry:
                guard let delay = policy.nextDelay(randomFraction: randomFraction()) else {
                    return
                }
                connectionState = .waiting(seconds: Int(delay.rounded()))
                await sleep(delay)

            case .retryAfter(let seconds):
                connectionState = .rateLimited(seconds: seconds)
                await sleep(Double(seconds))

            case .closed(let action):
                switch action {
                case .disarm:
                    // Scoped to this connection: it performs zero further attempts, ever, and a
                    // person has to resume it.
                    policy.disarm()
                    connectionState = .superseded
                    return

                case .terminal:
                    if room != nil { await loseRoom() }
                    else { connectionState = .notPermitted }
                    return

                case .reauthenticateAndReconnect:
                    tokens.invalidateToken()
                    if !didSpendFreeReauthentication {
                        // The first token expiry mid-stream is ordinary and does not count
                        // against backoff.
                        didSpendFreeReauthentication = true
                        continue
                    }
                    guard let delay = policy.nextDelay(randomFraction: randomFraction()) else {
                        return
                    }
                    connectionState = .waiting(seconds: Int(delay.rounded()))
                    await sleep(delay)

                case .reconnectAfter(let seconds):
                    connectionState = .rateLimited(seconds: seconds)
                    await sleep(Double(seconds))

                case .reconnectWithBackoff, .reconnectAndCatchUp, .reattachFromFreshOpen:
                    guard let delay = policy.nextDelay(randomFraction: randomFraction()) else {
                        return
                    }
                    connectionState = .waiting(seconds: Int(delay.rounded()))
                    await sleep(delay)
                }
            }
        }
    }

    /// Re-arms after a `4409` and connects again, as a fresh connection.
    func resumeManually() async {
        policy.resumeManually()
        await run()
    }

    /// One attach cycle: open, attach, wait for `hello`, catch up, drain, then apply live frames
    /// until the connection ends.
    @discardableResult
    func runOnce() async -> CycleOutcome {
        connectionState = .connecting

        let open: OpenConversationResponse
        switch await openConversation() {
        case .opened(let response):
            open = response
        case .retry:
            return .retry
        case .retryAfter(let seconds):
            return .retryAfter(seconds: seconds)
        case .stop:
            return .stop
        }

        retainedFloorSeq = open.retainedFloorSeq
        if !initializedHistory {
            if let beforeSeq = initialBeforeSeq ?? (open.nextSeq > 1 ? open.nextSeq : nil) {
                initialBeforeSeq = beforeSeq
                do {
                    let page = try await history(conversationId: open.conversationId, beforeSeq: beforeSeq)
                    guard !Task.isCancelled else { return .retry }
                    let events = backwardEvents(page, beforeSeq: beforeSeq)
                    for event in events { applyThreadEvent(event) }
                    applyPageUpdates(page, in: open.conversationId)
                    oldestLoadedSeq = events.first?.seq
                    hasOlderHistory = page.hasMore && oldestLoadedSeq != nil
                    lastAppliedSeq = page.nextAfterSeq
                } catch AccessTokenHolder.Failure.deviceRevoked {
                    connectionState = .revoked
                    return .stop
                } catch FleetAPIError.refused(.conversationNotFound, _, _) where room != nil {
                    await loseRoom()
                    return .stop
                } catch FleetAPIError.refused(.invalidCursor, _, _) {
                    // The server's sequence was reset. Only an explicit cursor refusal can
                    // invalidate this snapshot; a failed or cancelled read must retry it.
                    initialBeforeSeq = nil
                    connectionState = .offline
                    return .retry
                } catch FleetAPIError.rateLimited(let seconds) {
                    connectionState = .rateLimited(seconds: seconds)
                    return .retryAfter(seconds: seconds)
                } catch {
                    connectionState = .offline
                    return .retry
                }
            }
            initializedHistory = true
        }
        conversationId = open.conversationId

        // The floor is derived here, from this response, and nowhere else. Every attach — cold
        // start, resume, and recovery — uses the same value from the same source.
        let floor = StreamAttachFloor.liveTailFloor(nextSeq: open.nextSeq)
        attachFloors.append(floor)

        let token: String
        do {
            token = try await tokens.accessToken()
        } catch AccessTokenHolder.Failure.deviceRevoked {
            connectionState = .revoked
            return .stop
        } catch {
            connectionState = .offline
            return .retry
        }

        buffer = BoundedLiveBuffer(capacity: limits.outboundBufferEvents)
        isApplyingLive = false
        lastCloseAction = nil

        let frames = stream.frames(
            origin: origin,
            accessToken: token,
            conversationId: open.conversationId,
            clientInstanceId: clientInstanceId,
            afterSeq: floor
        )

        let (ready, hello) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let outcome: CycleOutcome = await withTaskGroup(of: AttachResult.self) { group in
            group.addTask {
                .stream(await self.consumeFrames(frames, hello: hello))
            }
            group.addTask {
                for await _ in ready {
                    return .catchUp(await self.catchUpAndGoLive())
                }
                return .catchUp(true) // No hello: use the stream's close outcome.
            }
            var outcome: CycleOutcome = .retry
            for await result in group {
                switch result {
                case .stream(let closed):
                    outcome = closed
                case .catchUp(false):
                    group.cancelAll()
                    if let action = lastCloseAction, action == .disarm || action == .terminal {
                        return .closed(action)
                    }
                    return connectionState == .revoked ? .stop : .retry
                case .catchUp(true):
                    break
                }
            }
            return outcome
        }
        if outcome != .closed(.terminal) { await advanceCursor(force: true) }
        return outcome
    }

    private enum AttachResult: Sendable {
        case stream(CycleOutcome)
        case catchUp(Bool)
    }

    private func consumeFrames(
        _ frames: AsyncStream<ConversationStreamEvent>,
        hello: AsyncStream<Void>.Continuation
    ) async -> CycleOutcome {
        defer { hello.finish() }
        var framesSinceHello = 0
        var connectedAt: Double?
        var outcome: CycleOutcome = .retry

        for await item in frames {
            switch item {
            case .hello:
                connectedAt = clock.uptimeSeconds
                connectionState = .live
                hello.yield(())

            case .event(let event):
                framesSinceHello += 1
                if isApplyingLive {
                    applyLive(event)
                } else {
                    buffer.append(event)
                    liveBufferOverflows = buffer.overflowCount
                }

            case .undecodableFrame:
                // Dropped, and a catch-up owed. Never a teardown.
                buffer.markNeedsCatchUp()

            case .closed(let code, let reason):
                let action = CloseCode.action(
                    for: code,
                    reason: reason,
                    framesAppliedSinceHello: framesSinceHello
                )
                lastCloseAction = action
                outcome = .closed(action)

            case .failed:
                lastCloseAction = nil
                outcome = .retry
            }
        }

        policy.recordConnectionEnded(
            connectedForSeconds: connectedAt.map { clock.uptimeSeconds - $0 } ?? 0
        )
        return outcome
    }

    private func loseRoom() async {
        roomUnavailable = true
        connectionState = .notPermitted
        await onRoomUnavailable?()
    }

    private func openConversation() async -> OpenOutcome {
        if let id = room?.id {
            do {
                let list = try await tokens.authorized { token in
                    try await api.conversations(origin: origin, accessToken: token)
                }
                guard let summary = list.conversations.first(where: { $0.isRoom && $0.id == id }) else {
                    await loseRoom()
                    return .stop
                }
                room = summary
                return .opened(OpenConversationResponse(
                    conversationId: id, nextSeq: summary.nextSeq, retainedFloorSeq: summary.retainedFloorSeq
                ))
            } catch AccessTokenHolder.Failure.deviceRevoked {
                connectionState = .revoked
                return .stop
            } catch FleetAPIError.rateLimited(let seconds) {
                return .retryAfter(seconds: seconds)
            } catch {
                connectionState = .offline
                return .retry
            }
        }
        do {
            let response = try await tokens.authorized { token in
                try await api.openConversation(
                    origin: origin,
                    accessToken: token,
                    externalRef: Self.externalRef,
                    agent: agent.agentName,
                    clientInstanceId: clientInstanceId
                )
            }
            return .opened(response)

        } catch AccessTokenHolder.Failure.deviceRevoked {
            connectionState = .revoked
            return .stop

        } catch FleetAPIError.refused(.agentUnavailable, _, _) {
            // Said as itself rather than as "unavailable": the fix is a switch in the agent's
            // settings, and the person should be told which one.
            connectionState = .agentUnavailable
            return .stop

        } catch FleetAPIError.rateLimited(let seconds) {
            // The server named a delay. Honouring it is not the same as giving up: the thread is
            // still there, and the reconnect loop stays alive.
            connectionState = .rateLimited(seconds: seconds)
            return .retryAfter(seconds: seconds)

        } catch let error as FleetAPIError {
            switch error.treatment {
            case .terminal, .clientDefect:
                // Never fabricate a conversation id, and never loop on a refusal that asking
                // again cannot change.
                connectionState = .unavailable
                return .stop
            default:
                // A transport failure, a `503`, or a `500` says nothing durable about the thread.
                // Ending the reconnect loop here would leave the app permanently disconnected
                // after one bad moment, with no path back but relaunching.
                connectionState = .offline
                return .retry
            }

        } catch {
            connectionState = .offline
            return .retry
        }
    }

    // MARK: - Backward history

    private func history(conversationId: String, beforeSeq: Int) async throws -> CatchUpResponse {
        try await tokens.authorized { token in
            try await api.history(
                origin: origin, accessToken: token, conversationId: conversationId,
                beforeSeq: beforeSeq, limit: min(100, max(1, limits.catchUpLimitMax))
            )
        }
    }

    private func backwardEvents(_ page: CatchUpResponse, beforeSeq: Int) -> [ConversationEvent] {
        var seen: Set<Int> = []
        return page.events.filter { event in
            guard let seq = event.seq, seq > 0, seq < beforeSeq else { return false }
            return seen.insert(seq).inserted
        }
    }

    func loadOlderHistory() async {
        guard hasOlderHistory, !isLoadingOlderHistory,
              let conversationId, let beforeSeq = oldestLoadedSeq else { return }
        isLoadingOlderHistory = true
        defer { isLoadingOlderHistory = false }
        do {
            let page = try await history(conversationId: conversationId, beforeSeq: beforeSeq)
            guard !Task.isCancelled, oldestLoadedSeq == beforeSeq else { return }
            applyPageUpdates(page, in: conversationId)
            let events = backwardEvents(page, beforeSeq: beforeSeq)
            if let oldest = events.first?.seq {
                machine.prependHistory(events)
                oldestLoadedSeq = oldest
            }
            hasOlderHistory = page.hasMore && !events.isEmpty
        } catch AccessTokenHolder.Failure.deviceRevoked {
            connectionState = .revoked
        } catch {
            // Keep the same boundary and the button available for a retry.
        }
    }

    // MARK: - Catch-up

    private func catchUpAndGoLive() async -> Bool {
        for round in 1...Self.maxCatchUpRoundsPerAttach {
            guard await catchUpPages() else { return false }
            if !buffer.consumeOverflow() { break }
            if round == Self.maxCatchUpRoundsPerAttach { return false }
        }

        // Drain and flip in one synchronous step: no `await` between them, so a frame cannot
        // arrive after the drain and before live application begins.
        for event in buffer.drain() {
            applyLive(event)
        }
        isApplyingLive = true
        await advanceCursor()
        return true
    }

    /// One catch-up round: pages from the current cursor until `hasMore` is false.
    private func catchUpPages() async -> Bool {
        guard let conversationId else { return false }

        catchUpRounds += 1
        var cursor = lastAppliedSeq
        var didRecoverCursor = false

        for _ in 0..<Self.maxCatchUpPages {
            // Read the maximum from the session rather than hardcoding it, and never send a
            // value above it: the server answers an over-maximum limit with `unsupported_kind`
            // and, by design, does **not** clamp.
            let limit = max(1, min(limits.catchUpLimitDefault, limits.catchUpLimitMax))
            catchUpCursors.append(cursor)

            do {
                let page = try await tokens.authorized { token in
                    try await api.catchUp(
                        origin: origin,
                        accessToken: token,
                        conversationId: conversationId,
                        afterSeq: cursor,
                        limit: limit
                    )
                }
                guard !Task.isCancelled else { return false }
                apply(page)
                cursor = page.nextAfterSeq
                lastAppliedSeq = max(lastAppliedSeq, page.nextAfterSeq)
                guard page.hasMore else { return true }

            } catch FleetAPIError.refused(.invalidCursor, _, _) {
                // The local cursor is ahead of the server: local corruption, or a restored
                // backup. Never clamped server-side, and never silently continued from. One
                // recovery per round — a second `invalid_cursor` against the recovery floor is a
                // server-side condition this client cannot fix by asking again.
                guard !didRecoverCursor else {
                    clientDefects.append("catchUp.cursor")
                    return false
                }
                didRecoverCursor = true
                invalidCursorRecoveries += 1
                let recovery = CatchUpCursor.recoveryFloor(retainedFloorSeq: retainedFloorSeq)
                lastAppliedSeq = recovery
                cursor = recovery

            } catch FleetAPIError.refused(.unsupportedKind, _, _) {
                clientDefects.append("catchUp.limit")
                return false

            } catch AccessTokenHolder.Failure.deviceRevoked {
                connectionState = .revoked
                return false

            } catch {
                return false
            }
        }
        return false
    }

    private func applyPageUpdates(_ page: CatchUpResponse, in conversationID: String) {
        if page.reactionsAsOfSeq != nil { reactionsAvailable = true }
        reactions.apply(page)
        for event in page.events {
            if let deletion = event.deletion, deletion.conversationId == conversationID {
                removeMessage(deletion.eventId, deletedSeq: deletion.seq)
            }
        }
    }

    private func apply(_ page: CatchUpResponse) {
        if page.gap != nil {
            // Comes first in the response and is rendered first: history expired beneath the
            // cursor, and the separator is how the person finds out.
            machine.appendHistoryGap(id: "gap:" + String(page.nextAfterSeq))
        }
        for event in page.events {
            applyThreadEvent(event)
        }
        if let conversationId { applyPageUpdates(page, in: conversationId) }
    }

    @discardableResult
    private func applyThreadEvent(_ event: ConversationEvent) -> Bool {
        guard machine.apply(event) else { return false }
        if event.seq != nil, let date = event.emittedDate {
            onActivity?(date)
        }
        return true
    }

    private func applyLive(_ event: ConversationEvent) {
        if let deletion = event.deletion {
            guard deletion.conversationId == conversationId else { return }
            removeMessage(deletion.eventId, deletedSeq: deletion.seq)
        }
        if let update = event.reactionUpdate, let seq = event.seq {
            reactionsAvailable = true
            reactions.apply(update, seq: seq)
        }
        guard applyThreadEvent(event) else { return }
        if let seq = event.seq {
            lastAppliedSeq = max(lastAppliedSeq, seq)
        }
    }
}


extension ConversationModel {
    func closeSearch() {
        jumpToLatest()
        submittedQuery = nil
        searchMatches = []
        searchIndex = nil
        hasOlderMatches = false
    }

    var messageTarget: String { room?.seenKey ?? agent.agentName }

    func openPendingMessage() {
        guard let eventID = pendingMessageID, let conversationId else { return }
        pendingMessageID = nil
        messageUnavailable = false
        requestSearch { generation in
            do {
                try await self.showEvent(eventID, seq: nil, generation: generation, conversationId: conversationId)
            } catch {
                if self.isCurrentSearch(generation) { self.messageUnavailable = true }
            }
        }
    }

    func jumpToQuote(_ eventID: String) {
        if !displayedTranscript.containsSearchEvent(eventID) {
            guard machine.containsSearchEvent(eventID) else { return }
            detachedHistory = nil
        }
        if submittedQuery != nil {
            focusSearchEvent(eventID)
        } else {
            quoteScrollEventID = eventID
            searchScrollRevision += 1
        }
    }

    /// A quote is a one-shot scroll, not a search highlight that locks scrolling in history.
    func finishQuoteScroll(revision: Int) {
        guard revision == searchScrollRevision else { return }
        quoteScrollEventID = nil
    }

    func jumpToLatest() {
        invalidateSearchRequest()
        detachedHistory = nil
        focusSearchEvent(nil)
    }

    func searchMessages(_ text: String) {
        closeSearch()
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        submittedQuery = query
        guard query.utf16.count <= 200, let conversationId else {
            searchError = true
            return
        }
        requestSearch { generation in
            let page = try await self.fetchMatches(query, conversationId: conversationId, beforeSeq: nil)
            guard self.isCurrentSearch(generation) else { return }
            self.searchMatches = page.matches.filter { !self.machine.deletedEventIDs.contains($0.eventId) }
            self.hasOlderMatches = page.hasMore && !page.matches.isEmpty
            if !self.searchMatches.isEmpty {
                try await self.showMatch(at: 0, generation: generation, conversationId: conversationId)
            }
        }
    }

    func moveSearchMatch(by offset: Int) {
        guard let conversationId else { return }
        let index = (searchIndex ?? -1) + offset
        if searchMatches.indices.contains(index) {
            requestSearch { generation in
                try await self.showMatch(at: index, generation: generation, conversationId: conversationId)
            }
        } else if offset > 0, !isSearching, hasOlderMatches,
                  let query = submittedQuery, let before = searchMatches.last?.seq {
            requestSearch { generation in
                let page = try await self.fetchMatches(query, conversationId: conversationId, beforeSeq: before)
                guard self.isCurrentSearch(generation) else { return }
                let older = page.matches.filter { $0.seq < before && !self.machine.deletedEventIDs.contains($0.eventId) }
                self.hasOlderMatches = page.hasMore && !older.isEmpty
                self.searchMatches += older
                if self.searchMatches.indices.contains(index) {
                    try await self.showMatch(at: index, generation: generation, conversationId: conversationId)
                }
            }
        }
    }

    func pageDetachedHistory(older: Bool) {
        guard !isSearching, let history = detachedHistory, let conversationId,
              older ? history.hasOlder : history.hasNewer else { return }
        requestSearch { generation in
            let page: CatchUpResponse
            if older, let before = history.events.first?.seq {
                page = try await self.history(conversationId: conversationId, beforeSeq: before)
            } else {
                page = try await self.tokens.authorized { token in
                    try await self.api.catchUp(
                        origin: self.origin, accessToken: token, conversationId: conversationId,
                        afterSeq: history.nextAfterSeq, limit: min(100, max(1, self.limits.catchUpLimitMax))
                    )
                }
            }
            guard self.isCurrentSearch(generation) else { return }
            if !older && page.gap != nil {
                // Retention removed the bridge. Do not present disjoint history as continuous.
                self.searchError = true
                return
            }
            self.applyPageUpdates(page, in: conversationId)
            let updated = DetachedHistory(
                events: older ? page.events + history.events : history.events + page.events,
                hasOlder: older ? page.hasMore && !page.events.isEmpty : history.hasOlder,
                hasNewer: older ? history.hasNewer : page.hasMore && !page.events.isEmpty,
                nextAfterSeq: older ? history.nextAfterSeq : page.nextAfterSeq, deleted: self.machine.deletedEventIDs
            )
            if !older, let liveFirst = self.machine.firstEventSeq, updated.nextAfterSeq >= liveFirst {
                let prefix = updated.events.filter { ($0.seq ?? liveFirst) < liveFirst }
                if let oldest = prefix.first?.seq {
                    self.machine.prependHistory(prefix)
                    self.oldestLoadedSeq = oldest
                    self.hasOlderHistory = updated.hasOlder
                }
                self.detachedHistory = nil
            } else {
                self.detachedHistory = updated
            }
            if !older, let event = page.events.first(where: {
                self.displayedTranscript.containsSearchEvent($0.eventId)
            }) {
                self.focusSearchEvent(event.eventId)
            }
        }
    }

    private func showMatch(at index: Int, generation: Int, conversationId: String) async throws {
        guard isCurrentSearch(generation), searchMatches.indices.contains(index) else { return }
        searchIndex = index
        let match = searchMatches[index]
        try await showEvent(match.eventId, seq: match.seq, generation: generation, conversationId: conversationId)
    }

    private func showEvent(_ eventID: String, seq: Int?, generation: Int, conversationId: String) async throws {
        if machine.containsSearchEvent(eventID) {
            detachedHistory = nil
        } else if detachedHistory?.transcript.containsSearchEvent(eventID) != true {
            let page: CatchUpResponse = try await tokens.authorized { token in
                let limit = min(100, max(1, limits.catchUpLimitMax))
                guard let seq else {
                    return try await api.window(
                        origin: origin, accessToken: token, conversationId: conversationId,
                        aroundEventId: eventID, limit: limit
                    )
                }
                return try await api.window(
                    origin: origin, accessToken: token, conversationId: conversationId,
                    aroundSeq: seq, limit: limit
                )
            }
            guard isCurrentSearch(generation) else { return }
            applyPageUpdates(page, in: conversationId)
            let window = DetachedHistory(
                events: page.events, hasOlder: page.hasOlder == true, hasNewer: page.hasNewer == true,
                nextAfterSeq: page.nextAfterSeq, deleted: machine.deletedEventIDs
            )
            guard window.transcript.containsSearchEvent(eventID) else {
                throw FleetAPIError.unexpectedStatus(404)
            }
            detachedHistory = window
        }
        focusSearchEvent(eventID)
        if seq == nil {
            let revision = searchScrollRevision
            Task {
                try? await Task.sleep(for: .seconds(2))
                if searchScrollRevision == revision { highlightedEventID = nil }
            }
        }
    }

    private func fetchMatches(_ query: String, conversationId: String, beforeSeq: Int?) async throws
        -> ConversationSearchResponse {
        try await tokens.authorized { token in
            try await api.searchConversation(
                origin: origin, accessToken: token, conversationId: conversationId,
                query: query, beforeSeq: beforeSeq, limit: 20
            )
        }
    }

    private func focusSearchEvent(_ eventID: String?) {
        quoteScrollEventID = nil
        highlightedEventID = eventID
        searchScrollRevision += 1
    }

    private func invalidateSearchRequest() {
        searchGeneration += 1
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
        searchError = false
    }

    private func isCurrentSearch(_ generation: Int) -> Bool {
        generation == searchGeneration && !Task.isCancelled
    }

    private func requestSearch(_ operation: @escaping @MainActor (Int) async throws -> Void) {
        invalidateSearchRequest()
        let generation = searchGeneration
        isSearching = true
        searchTask = Task {
            guard isCurrentSearch(generation) else { return }
            do {
                try await operation(generation)
            } catch {
                guard isCurrentSearch(generation) else { return }
                searchError = true
            }
            guard isCurrentSearch(generation) else { return }
            searchTask = nil
            isSearching = false
        }
    }
}

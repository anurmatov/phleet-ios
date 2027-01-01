import SwiftUI

/// What has happened in the thread, oldest first, opened at its newest entry.
///
/// Rows are built as they come near the screen, so the height of the whole is an estimate that is
/// corrected while the reader scrolls. Nothing here may read a change of height as a movement.
struct ConversationTranscriptView: View {

    @Environment(AppEnvironment.self) private var appEnvironment
    @Environment(\.avatarStore) private var avatarStore

    let model: ConversationModel
    let speech: SessionSpeech
    let roomPrincipal: String?
    let isRoomOwner: Bool
    /// Raised by each send, which takes a reader at the tail to the new message.
    let scrollRequest: Int
    @FocusState.Binding var composerFocused: Bool

    @State private var forwarding = MessageForwarding()
    @State private var deletionTarget: String?

    private func requestDeletion(_ eventID: String) {
        // Let the footer menu dismiss before presenting the alert.
        Task { @MainActor in
            await Task.yield()
            deletionTarget = eventID
        }
    }

    private func canDeleteSubmission(_ record: SubmissionRecord) -> Bool {
        guard let id = record.textEventId else { return false }
        return QuotedMessage(eventId: id, author: .you, text: "", actor: record.actor)
            .canDelete(owner: appEnvironment.isOwner, inRoom: model.room != nil, principalID: roomPrincipal)
    }

    @State private var followsBottom = true
    // Geometry samples are inputs to the next scroll decision, not to rendering.
    private final class ScrollMetrics {
        var readerIsScrolling = false
        var transcriptFrame: CGRect?
        var measuredViewportHeight: CGFloat?
        var askedForTail = false
    }
    @State private var metrics = ScrollMetrics()
    @State private var days = TranscriptDays()
    private static let bottomAnchor = "transcript-bottom"

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                transcriptScroll(viewportHeight: viewport.size.height, proxy: proxy)
                    .onChange(of: [scrollRequest, model.machine.entries.count, model.lastAppliedSeq]) { _, _ in
                        if followsBottom { showTail(proxy) }
                    }
                    .onChange(of: viewport.size.height) { _, _ in
                        if followsBottom && composerFocused {
                            showTail(proxy)
                        }
                    }
                    .onChange(of: model.searchScrollRevision) { _, revision in
                        setFollowing(model.scrollTargetEventID == nil)
                        if let eventID = model.scrollTargetEventID {
                            Task { @MainActor in
                                // The target may have been inside a closed disclosure.
                                await Task.yield()
                                guard model.searchScrollRevision == revision else { return }
                                // A row off-screen is not built, and nor is the anchor inside it.
                                // Bring the row in, then go to the event.
                                if let row = model.displayedTranscript.entryID(containing: eventID) {
                                    proxy.scrollTo(row, anchor: .top)
                                    try? await Task.sleep(for: .milliseconds(50))
                                    guard model.searchScrollRevision == revision else { return }
                                }
                                proxy.scrollTo(TranscriptEventAnchor(eventID: eventID), anchor: .top)
                                model.finishQuoteScroll(revision: revision)
                            }
                        } else {
                            showTail(proxy)
                        }
                    }
                    .onChange(of: model.displayedTranscript.entries.first?.id) { old, _ in
                        guard !followsBottom, let old,
                              model.displayedTranscript.entries.contains(where: { $0.id == old }) else { return }
                        proxy.scrollTo(old, anchor: .top)
                    }
            }
        }
        .environment(forwarding)
        .sheet(item: Binding(get: { forwarding.source }, set: { forwarding.source = $0 })) { _ in
            if let chat = appEnvironment.chat, let credential = appEnvironment.credential {
                ForwardMessageSheet(forwarding: forwarding, model: model, chat: chat,
                                    clientInstanceId: credential.clientInstanceId)
            }
        }
        .onChange(of: forwarding.source.map { model.machine.deletedEventIDs.contains($0.id) }) { _, deleted in
            if deleted == true { forwarding.clear() }
        }
        .onDisappear { forwarding.clear() }
        .overlay(alignment: .top) {
            if forwarding.confirmed {
                Text("Message forwarded")
                    .padding(10)
                    .background(.regularMaterial, in: Capsule())
                    .task {
                        try? await Task.sleep(for: .seconds(2))
                        forwarding.confirmed = false
                    }
            }
        }
        .alert("Delete message?", isPresented: Binding(
            get: { deletionTarget != nil },
            set: { if !$0 { deletionTarget = nil } }
        ), presenting: deletionTarget) { id in
            Button("Delete", role: .destructive) {
                guard let message = model.displayedTranscript.message(eventId: id),
                      message.canDelete(owner: appEnvironment.isOwner, inRoom: model.room != nil,
                                        principalID: roomPrincipal) else { return }
                Task { await model.deleteMessage(id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This message and its attachments will be permanently removed from chat. Anything an agent already read stays in its active session until that session is reset.")
        }
        .alert("Message not deleted", isPresented: Binding(
            get: { model.deleteFailure != nil },
            set: { if !$0 { model.deleteFailure = nil } }
        )) {
            Button("OK", role: .cancel) { model.deleteFailure = nil }
        } message: {
            Text(verbatim: model.deleteFailure ?? "")
        }
    }

    @ViewBuilder
    private func transcriptScroll(viewportHeight: CGFloat, proxy: ScrollViewProxy) -> some View {
        let scroll = ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if model.detachedHistory?.hasOlder ?? model.hasOlderHistory {
                    Button {
                        if model.detachedHistory != nil { model.pageDetachedHistory(older: true) }
                        else { Task { await model.loadOlderHistory() } }
                    } label: {
                        if model.isLoadingOlderHistory {
                            ProgressView()
                        } else {
                            Text("conversation.history.loadOlder")
                        }
                    }
                    .font(.caption)
                    .disabled(model.isLoadingOlderHistory || model.isSearching)
                }
                let machine = model.displayedTranscript
                let headers = days.headers(for: machine)
                let today = Calendar.current.startOfDay(for: Date())
                ForEach(machine.entries) { entry in
                    VStack(alignment: .leading, spacing: 16) {
                        if let day = headers[entry.id] {
                            DayHeader(day: day, today: today)
                        }
                        switch entry {
                        case .submission(let submissionId):
                            if let record = machine.record(submissionId),
                               !record.isEmptyReactionTurn, !record.isEmptyAfterDeletion {
                                TranscriptEntryView(
                                    record: record,
                                    activity: model.room == nil ? machine.activity : record.roomActivity,
                                    images: model.images,
                                    sendAgain: { Task { await model.sendAgain(after: submissionId) } },
                                    quoted: machine.quoted(for: record),
                                    replyQuote: record.reply.flatMap { machine.quoted(for: $0) },
                                    agentName: model.agent.displayName,
                                    onOpenQuote: { model.jumpToQuote($0) },
                                    onReply: { message in
                                        model.startReply(to: message)
                                        composerFocused = true
                                    },
                                    deleteSubmission: canDeleteSubmission(record) ? requestDeletion : nil,
                                    deleteReply: appEnvironment.isOwner ? requestDeletion : nil,
                                    speech: speech.tts ? model.speechAudio : nil,
                                    highlightedEventID: model.highlightedEventID,
                                    quoteScrollEventID: model.quoteScrollEventID,
                                    isRoom: model.room != nil,
                                    roomPrincipal: roomPrincipal,
                                    stopRoomTurn: isRoomOwner && record.actor?.kind == "agent" ? {
                                        Task { await model.stopRoomTurn(submissionId, owner: isRoomOwner) }
                                    } : nil,
                                    stoppingRoomTurn: model.roomStops.contains(submissionId),
                                    reactionRow: model.reactionsAvailable ? {
                                        MessageReactionsView(model: model, eventID: $0, principalID: roomPrincipal)
                                    } : nil,
                                    addReaction: model.reactionsAvailable ? {
                                        AddReactionButton(model: model, eventID: $0)
                                    } : nil,
                                    senderAvatar: senderAvatar
                                )
                            }

                        case .systemLine(let line):
                            systemLineView(line)

                        case .recoveredAnswer(let reply):
                            AgentReplyView(
                                reply: reply,
                                quoted: machine.quoted(for: reply),
                                onOpenQuote: { model.jumpToQuote($0) },
                                agentName: model.agent.displayName,
                                roomPrincipal: roomPrincipal,
                                images: model.images,
                                speech: speech.tts ? model.speechAudio : nil,
                                avatar: senderAvatar(reply.actor, true),
                                reactions: model.reactionsAvailable
                                    ? MessageReactionsView(model: model, eventID: reply.id, principalID: roomPrincipal)
                                    : nil,
                                addReaction: model.reactionsAvailable
                                    ? AddReactionButton(model: model, eventID: reply.id)
                                    : nil,
                                onReply: { message in
                                    model.startReply(to: message)
                                    composerFocused = true
                                },
                                onDelete: appEnvironment.isOwner ? requestDeletion : nil
                            )
                            .modifier(TranscriptEventTarget(eventID: reply.id, highlighted: model.highlightedEventID))
                        }
                    }
                }
                if model.detachedHistory?.hasNewer == true {
                    Button("Load newer messages") { model.pageDetachedHistory(older: false) }
                        .font(.caption)
                        .disabled(model.isSearching)
                }
                Color.clear.frame(height: 1)
                    .accessibilityHidden(true)
                    .id(Self.bottomAnchor)
            }
            .padding()
            // Observe the whole content, not a marker in it that may be off-screen. Resizing
            // the composer or appending a reply is not a gesture away from the live tail.
            .onGeometryChange(for: CGRect.self) { geometry in
                geometry.frame(in: .named(LinkPreviewViewport.space))
            } action: { new in
                guard model.canFollowLive else { return }
                let old = metrics.transcriptFrame ?? new
                let resized = metrics.measuredViewportHeight != viewportHeight
                metrics.transcriptFrame = new
                metrics.measuredViewportHeight = viewportHeight
                let asked = metrics.askedForTail
                metrics.askedForTail = false
                let scrolling: Bool?
                if #available(iOS 18, *) { scrolling = metrics.readerIsScrolling } else { scrolling = nil }
                switch Self.tailChange(from: old, to: new, viewportHeight: viewportHeight,
                                       resized: resized, askedForTail: asked, readerIsScrolling: scrolling) {
                case .reached:
                    setFollowing(true)
                case .left:
                    setFollowing(false)
                case .fellBehind where followsBottom:
                    // The reply (or resized viewport) is now laid out. A change to the
                    // transcript model can precede layout, when the tail is still too high.
                    showTail(proxy)
                case .fellBehind, nil:
                    break
                }
                if #unavailable(iOS 18) {
                    if !resized && !followsBottom && new.minY >= -60 && old.minY < -60 {
                        Task { await model.loadOlderHistory() }
                    }
                }
            }
        }
        .coordinateSpace(name: LinkPreviewViewport.space)
        .environment(\.linkPreviewViewport, appEnvironment.linkPreviews.map {
            LinkPreviewViewport(cache: $0, origin: model.origin, height: viewportHeight)
        })
        .scrollDismissesKeyboard(.interactively)
        // Covers the area below short content, so an early thread with two messages in it
        // dismisses on a tap in the empty space the same way a full one does.
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { composerFocused = false })
        .accessibilityIdentifier(AccessibilityIdentifier.conversationTranscript.identifier)
        .accessibilityLabel(AccessibilityIdentifier.conversationTranscript.localizedLabel)
        if #available(iOS 18, *) {
            scroll
                // A prepend is a size change, not a request to reapply the initial anchor.
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .onScrollPhaseChange { oldPhase, phase, context in
                    metrics.readerIsScrolling = phase == .interacting || phase == .decelerating
                    // Do not fight momentum by restoring an anchor while the drag is settling.
                    if phase == .idle, oldPhase == .interacting || oldPhase == .decelerating,
                       !followsBottom, model.detachedHistory == nil, model.highlightedEventID == nil,
                       context.geometry.visibleRect.minY <= 60 {
                        Task { await model.loadOlderHistory() }
                    }
                }
        } else {
            scroll.defaultScrollAnchor(.bottom)
        }
    }

    private func setFollowing(_ next: Bool) {
        if followsBottom != next { followsBottom = next }
    }

    private func showTail(_ proxy: ScrollViewProxy) {
        metrics.askedForTail = true
        proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
    }

    enum TailChange {
        case reached, left, fellBehind
    }

    /// What a change of the content's frame says about the tail.
    ///
    /// A drag may change the height as well, since rows are measured as they are built. A reply
    /// that arrives also pushes the tail down, but it leaves the top where it was.
    ///
    /// `readerIsScrolling` is `nil` before iOS 18, which does not say. A movement is then the
    /// reader's unless the viewport was resized or this view had asked for the tail, which lands
    /// short when the last row turns out taller than its estimate.
    static func tailChange(from old: CGRect, to new: CGRect, viewportHeight: CGFloat, resized: Bool,
                           askedForTail: Bool, readerIsScrolling: Bool?) -> TailChange? {
        if new.maxY <= viewportHeight + 16 { return .reached }
        if readerIsScrolling ?? !(resized || askedForTail),
           new.maxY > old.maxY + 1, abs(new.minY - old.minY) > 1 { return .left }
        return resized || abs(new.height - old.height) >= 1 ? .fellBehind : nil
    }

    private func senderAvatar(_ actor: ConversationActor?, _ isAgent: Bool) -> AvatarView {
        if let room = model.room, let actor {
            let kind = actor.kind == "agent" ? "agent" : "user"
            let participant = room.participants?.first { $0.kind == kind && $0.id == actor.id }
            return AvatarView(name: actor.name, locator: AvatarLocator(
                id: actor.id, kind: kind, version: participant?.avatarVersion, roomID: room.id
            ), size: 22)
        }
        if isAgent {
            return AvatarView(name: model.agent.displayName, locator: AvatarLocator(
                id: model.agent.id, kind: "agent", version: model.agent.avatarVersion
            ), size: 22)
        }
        let profile = avatarStore?.currentProfile
        return AvatarView(name: profile?.displayName ?? String(localized: "You"), locator: AvatarLocator(
            id: profile?.userId ?? roomPrincipal ?? "", kind: "user", version: profile?.avatarVersion
        ), size: 22)
    }

    @ViewBuilder
    private func systemLineView(_ line: SystemLine) -> some View {
        if line.kind == .nothingToStop {
            // This app's own words for an acknowledgement that carries none: a stop was asked
            // for, and there was nothing running to stop.
            HStack(spacing: 8) {
                Image(systemName: "stop.circle")
                    .imageScale(.small)
                Text("conversation.stop.nothing")
                    .font(.footnote)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(AccessibilityIdentifier.conversationStopNotice.identifier)
        } else {
            notedLine(line)
        }
    }

    private func notedLine(_ line: SystemLine) -> some View {
        let isGap = line.kind == .replayGap
        return HStack(spacing: 8) {
            Image(systemName: isGap ? "clock.arrow.circlepath" : "info.circle")
                .imageScale(.small)
            // The gap separator is this app's own copy; a notice carries text the server wrote,
            // which is rendered verbatim rather than looked up as a localization key.
            if isGap {
                Text("conversation.gap")
                    .font(.footnote)
            } else {
                Text(verbatim: line.text)
                    .font(.footnote)
            }
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier(
            isGap
                ? AccessibilityIdentifier.conversationReplayGap.identifier
                : AccessibilityIdentifier.conversationSystemLine.identifier
        )
        .accessibilityLabel(
            isGap
                ? AccessibilityIdentifier.conversationReplayGap.localizedLabel
                : AccessibilityIdentifier.conversationSystemLine.localizedLabel
        )
    }
}

/// Where a new day begins in the thread: the first message of each day, by the row it is on.
///
/// Only a message's own time counts, and only where it is known: a row with no time (a
/// message this phone has just sent, a notice) belongs to the day of the row before it.
///
/// Kept between redraws. A running turn redraws the thread far more often than it adds a message.
final class TranscriptDays {
    private struct Row: Equatable {
        let id: String
        let sentAt: Date
    }

    private var rows: [Row] = []
    private var calendar: Calendar?
    private var headers: [String: Date] = [:]

    func headers(for transcript: TurnStateMachine, calendar: Calendar = .current) -> [String: Date] {
        let rows = transcript.entries.compactMap { entry -> Row? in
            guard case .submission(let submissionId) = entry,
                  let sentAt = transcript.record(submissionId)?.sentAt else { return nil }
            return Row(id: entry.id, sentAt: sentAt)
        }
        guard rows != self.rows || calendar != self.calendar else { return headers }
        self.rows = rows
        self.calendar = calendar
        headers = [:]
        var current: DateComponents?
        for row in rows {
            let day = calendar.dateComponents([.year, .month, .day], from: row.sentAt)
            if day != current {
                current = day
                headers[row.id] = row.sentAt
            }
        }
        return headers
    }
}

struct DayHeader: View {
    let day: Date
    /// The start of today. An input so that the title is written again when the day turns over.
    let today: Date

    var body: some View {
        Text(Self.title(for: day, relativeTo: today))
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(AccessibilityIdentifier.conversationDay.identifier)
    }

    @MainActor private static var formatters: [Bool: (calendar: Calendar, formatter: DateFormatter)] = [:]

    /// Today, Yesterday, or the date, as the system writes them in the person's own language.
    @MainActor
    static func title(for day: Date, relativeTo now: Date, calendar: Calendar = .current) -> String {
        let relative = calendar.isDate(day, inSameDayAs: now)
            || calendar.isDate(day, inSameDayAs: calendar.date(byAdding: .day, value: -1, to: now) ?? now)
        if let cached = formatters[relative], cached.calendar == calendar {
            return cached.formatter.string(from: day)
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        formatter.doesRelativeDateFormatting = relative
        formatters[relative] = (calendar, formatter)
        return formatter.string(from: day)
    }
}

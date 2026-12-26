import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The thread: what has happened, and one place to say something.
///
/// Keyboard behaviour is the platform's, not this app's. Scrolling dismisses through
/// `scrollDismissesKeyboard(.interactively)` rather than a gesture recogniser watching the
/// content offset, so the keyboard tracks the finger and comes back if the drag is reversed —
/// which is the part a hand-rolled version never gets right. A tap outside the composer also
/// dismisses, attached as a *simultaneous* gesture so it cannot swallow the long press and
/// double tap that selecting message text depends on.
struct ConversationView: View {

    @Environment(AppEnvironment.self) private var appEnvironment
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.avatarStore) private var avatarStore

    let model: ConversationModel
    var speech: SessionSpeech = .disabled

    /// Told how far the thread has been shown, while it is on screen, so the list it was opened
    /// from does not announce what was just read as new.
    var onSeen: ((Int) -> Void)?

    /// Opens this agent's own screen. `nil` where the fleet does not list it.
    var openAgent: (() -> Void)?
    var roomPrincipal: String?
    var isRoomOwner = false

    @State private var announcedCount = 0
    @State private var showsSearch = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var followsBottom = true
    @State private var readerIsScrolling = false
    @State private var transcriptFrame: CGRect?
    @State private var measuredViewportHeight: CGFloat?
    @State private var scrollRequest = 0
    private static let bottomAnchor = "transcript-bottom"
    @State private var pickedItems: [PhotosPickerItem] = []
    @State private var showsPhotoLibrary = false
    @State private var showsCamera = false
    @State private var showsFileImporter = false
    @State private var showsExpandedDraft = false
    @State private var draftIsTall = false
    @State private var pickerTask: Task<Void, Never>?
    @ScaledMetric(relativeTo: .body) private var tallDraftHeight: CGFloat = 50

    @FocusState private var composerFocused: Bool

    @ScaledMetric(relativeTo: .body) private var draftImageSide: CGFloat = 56

    var body: some View {
        VStack(spacing: 0) {
            ConnectionBanner(state: model.connectionState) {
                Task { await model.resumeManually() }
            }

            if showsSearch { searchBar }
            if model.detachedHistory != nil {
                Button("Jump to latest") { model.jumpToLatest() }
                    .accessibilityIdentifier("conversation.search.latest")
                    .padding(.vertical, 6)
            }
            if model.roomUnavailable {
                ContentUnavailableView("Room unavailable", systemImage: "person.2.slash",
                                       description: Text("The room was closed or you no longer have access."))
            } else {
                transcript
                composer(draft: draft)
            }
        }
        .navigationTitle(Text(verbatim: model.room?.title ?? model.agent.displayName))
        .navigationBarTitleDisplayMode(.inline)
        .alert("Reaction not updated", isPresented: Binding(
            get: { model.reactionFailure != nil },
            set: { if !$0 { model.reactionFailure = nil } }
        )) {
            Button("OK", role: .cancel) { model.reactionFailure = nil }
        } message: {
            Text(verbatim: model.reactionFailure ?? "")
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack {
                    if let room = model.room {
                        AvatarView(name: room.title ?? "", locator: AvatarLocator(id: room.id, kind: "room"), size: 24)
                    } else {
                        senderAvatar(nil, true)
                    }
                    Text(verbatim: model.room?.title ?? model.agent.displayName)
                        .font(.headline)
                        .lineLimit(1)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showsSearch = true
                    searchFocused = true
                } label: {
                    Label("Search in conversation", systemImage: "magnifyingglass")
                }
                .accessibilityIdentifier("conversation.search.open")
                .disabled(model.conversationId == nil || showsSearch)
            }
            if let openAgent {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        openAgent()
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .accessibilityIdentifier(AccessibilityIdentifier.conversationAgentInfo.identifier)
                    .accessibilityLabel(AccessibilityIdentifier.conversationAgentInfo.localizedLabel)
                }
            }
        }
        .task {
            await model.run()
        }
        .onChange(of: model.machine.pendingAnnouncements.count) { _, newValue in
            announce(upTo: newValue)
        }
        .onChange(of: model.lastAppliedSeq, initial: true) { _, position in
            if scenePhase == .active { onSeen?(position) }
        }
        .onChange(of: pickedItems) { _, items in
            addPicked(items)
        }
        .onDisappear {
            if showsSearch { model.closeSearch() }
            model.speechAudio.cancel()
            pickerTask?.cancel()
        }
        .sheet(isPresented: $showsExpandedDraft) { expandedDraft(draft: draft) }
        .onChange(of: scenePhase) { _, newPhase in
            // One coalesced write on the way out, so a cursor is not left behind by a session
            // that ended between windows.
            if newPhase == .background { model.speechAudio.cancel() }
            if newPhase == .active {
                onSeen?(model.lastAppliedSeq)
            } else {
                Task { await model.advanceCursor(force: true) }
            }
        }
    }

    /// This agent's draft. Held on the environment, one per agent, so a message typed to one
    /// agent is never offered for sending to another — and so signing out does not discard it.
    private var draft: Binding<String> {
        let environment = appEnvironment
        let agentName = model.agent.agentName
        return Binding(
            get: { environment.draft(for: agentName) },
            set: { environment.setDraft($0, for: agentName) }
        )
    }

    private var searchBar: some View {
        VStack(spacing: 4) {
            HStack {
                TextField("Search messages", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.search)
                    .focused($searchFocused)
                    .accessibilityIdentifier("conversation.search.query")
                    .onSubmit { submitSearch() }
                Button("Search", action: submitSearch)
                    .accessibilityIdentifier("conversation.search.submit")
                Button("Close") {
                    searchFocused = false
                    showsSearch = false
                    query = ""
                    model.closeSearch()
                }
            }
            HStack {
                Button {
                    model.moveSearchMatch(by: -1)
                } label: {
                    Label("Newer match", systemImage: "chevron.down").labelStyle(.iconOnly)
                }
                .disabled((model.searchIndex ?? 0) == 0)
                if model.searchError {
                    Text("Search unavailable")
                } else if let index = model.searchIndex {
                    let count = model.searchMatches.count
                    if model.searchMatches.indices.contains(index),
                       let actor = model.searchMatches[index].actor {
                        Text(verbatim: actor.senderLabel(for: roomPrincipal)).lineLimit(1)
                    }
                    if model.hasOlderMatches { Text("\(index + 1) of \(count)+") }
                    else { Text("\(index + 1) of \(count)") }
                } else if model.submittedQuery != nil && !model.isSearching {
                    Text("No matches")
                }
                if model.isSearching { ProgressView().controlSize(.small) }
                Button {
                    model.moveSearchMatch(by: 1)
                } label: {
                    Label("Older match", systemImage: "chevron.up").labelStyle(.iconOnly)
                }
                .disabled((model.searchIndex ?? 0) + 1 >= model.searchMatches.count
                          && (!model.hasOlderMatches || model.isSearching))
            }
            .font(.caption)
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    private func submitSearch() {
        searchFocused = false
        model.searchMessages(query)
    }

    private var transcript: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                transcriptScroll(viewportHeight: viewport.size.height, proxy: proxy)
                    .onChange(of: [scrollRequest, model.machine.entries.count, model.lastAppliedSeq]) { _, _ in
                        if followsBottom { proxy.scrollTo(Self.bottomAnchor, anchor: .bottom) }
                    }
                    .onChange(of: viewport.size.height) { _, _ in
                        if followsBottom && composerFocused {
                            proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                        }
                    }
                    .onChange(of: model.searchScrollRevision) { _, revision in
                        followsBottom = model.scrollTargetEventID == nil
                        if let eventID = model.scrollTargetEventID {
                            Task { @MainActor in
                                // The target may have been inside a closed disclosure.
                                await Task.yield()
                                guard model.searchScrollRevision == revision else { return }
                                proxy.scrollTo(TranscriptEventAnchor(eventID: eventID), anchor: .top)
                                model.finishQuoteScroll(revision: revision)
                            }
                        } else {
                            proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                        }
                    }
                    .onChange(of: model.displayedTranscript.entries.first?.id) { old, _ in
                        guard !followsBottom, let old,
                              model.displayedTranscript.entries.contains(where: { $0.id == old }) else { return }
                        proxy.scrollTo(old, anchor: .top)
                    }
            }
        }
    }

    @ViewBuilder
    private func transcriptScroll(viewportHeight: CGFloat, proxy: ScrollViewProxy) -> some View {
        let scroll = ScrollView {
            VStack(alignment: .leading, spacing: 16) {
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
                let days = dayHeaders
                ForEach(machine.entries) { entry in
                    VStack(alignment: .leading, spacing: 16) {
                        if let day = days[entry.id] {
                            dayHeader(day)
                        }
                        switch entry {
                        case .submission(let submissionId):
                            if let record = machine.record(submissionId), !record.isEmptyReactionTurn {
                                TranscriptEntryView(
                                    record: record,
                                    activity: model.room == nil ? machine.activity : record.roomActivity,
                                    images: model.images,
                                    sendAgain: { Task { await model.sendAgain(after: submissionId) } },
                                    quoted: machine.quoted(for: record),
                                    agentName: model.agent.displayName,
                                    onOpenQuote: { model.jumpToQuote($0) },
                                    onReply: { message in
                                        model.startReply(to: message)
                                        composerFocused = true
                                    },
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
                                    senderAvatar: senderAvatar
                                )
                            }

                        case .systemLine(let line):
                            systemLineView(line)

                        case .recoveredAnswer(let reply):
                            // Labelled when it is recovered from an earlier turn: it arrives with no
                            // visible question attached and reads as a duplicate otherwise. A
                            // message the agent sent first has no label.
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    senderAvatar(reply.actor, true)
                                    if let actor = reply.actor {
                                        Text(verbatim: actor.senderLabel(for: roomPrincipal)).font(.caption.weight(.semibold))
                                    }
                                }
                                if reply.isRecovered {
                                    Text("conversation.recovered")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                // Its own elements, for the same reason as every other body: text
                                // merged into an opaque parent cannot be long-pressed, so it cannot
                                // be selected. An agent's words, so rendered as Markdown.
                                if !reply.text.isEmpty || reply.attachments.isEmpty {
                                    MarkdownBlocksView(
                                        text: reply.text,
                                        identifier: .conversationReplyBody,
                                        spokenPrefix: reply.isRecovered
                                            ? String(localized: "conversation.recovered")
                                            : (reply.actor?.senderLabel(for: roomPrincipal)
                                               ?? String(localized: "conversation.speaker.agent")),
                                        copyActionKey: "conversation.copy.reply"
                                    )
                                    .modifier(LinkPreviewMessage(text: reply.text))
                                }
                                ForEach(reply.attachments) { attachment in
                                    SentAttachmentView(attachment: attachment, images: model.images)
                                }
                                SpeechPlaybackButton(reply: reply, speech: speech.tts ? model.speechAudio : nil)
                                if model.reactionsAvailable {
                                    MessageReactionsView(model: model, eventID: reply.id, principalID: roomPrincipal)
                                }
                                if model.room != nil {
                                    Button("Reply", systemImage: "arrowshape.turn.up.left") {
                                        model.startReply(to: QuotedMessage(
                                            eventId: reply.id, author: .agent,
                                            text: QuotedMessage.excerpt(reply.text), actor: reply.actor
                                        ))
                                        composerFocused = true
                                    }
                                    .font(.caption)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier(
                                AccessibilityIdentifier.conversationAgentReply.identifier
                            )
                            .modifier(TranscriptEventTarget(eventID: reply.id, highlighted: model.highlightedEventID))
                        }
                    }
                    .id(entry.id)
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
            // Observe the whole content, not a lazy marker that may be off-screen. Resizing
            // the composer or appending a reply is not a gesture away from the live tail.
            .onGeometryChange(for: CGRect.self) { geometry in
                geometry.frame(in: .named(LinkPreviewViewport.space))
            } action: { new in
                guard model.canFollowLive else { return }
                let old = transcriptFrame ?? new
                let resized = measuredViewportHeight != viewportHeight
                transcriptFrame = new
                measuredViewportHeight = viewportHeight
                let movedIntoHistory: Bool
                if #available(iOS 18, *) {
                    movedIntoHistory = readerIsScrolling
                } else {
                    movedIntoHistory = !resized
                }
                if new.maxY <= viewportHeight + 16 {
                    followsBottom = true
                } else if movedIntoHistory, abs(new.height - old.height) < 1,
                          new.minY > old.minY + 1 {
                    followsBottom = false
                } else if followsBottom, abs(new.height - old.height) >= 1 || resized {
                    // The reply (or resized viewport) is now laid out. A change to the
                    // transcript model can precede layout, when the tail is still too high.
                    proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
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
            LinkPreviewViewport(cache: $0, height: viewportHeight)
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
                    readerIsScrolling = phase == .interacting || phase == .decelerating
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

    /// Where a new day begins in the thread: the first message of each day, by the row it is on.
    ///
    /// Only a message's own time counts, and only where it is known: a row with no time (a
    /// message this phone has just sent, a notice) belongs to the day of the row before it.
    private var dayHeaders: [String: Date] {
        var headers: [String: Date] = [:]
        var current: DateComponents?
        let calendar = Calendar.current
        for entry in model.displayedTranscript.entries {
            guard case .submission(let submissionId) = entry,
                  let sentAt = model.displayedTranscript.record(submissionId)?.sentAt else { continue }
            let day = calendar.dateComponents([.year, .month, .day], from: sentAt)
            if day != current {
                current = day
                headers[entry.id] = sentAt
            }
        }
        return headers
    }

    private func dayHeader(_ day: Date) -> some View {
        Text(Self.dayTitle(for: day))
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(AccessibilityIdentifier.conversationDay.identifier)
    }

    /// Today, Yesterday, or the date, as the system writes them in the person's own language.
    static func dayTitle(for day: Date, relativeTo now: Date = Date(), calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        // "Today" and "Yesterday" for those two days; the date for every other.
        formatter.doesRelativeDateFormatting = calendar.isDate(day, inSameDayAs: now)
            || calendar.isDate(day, inSameDayAs: calendar.date(byAdding: .day, value: -1, to: now) ?? now)
        return formatter.string(from: day)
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

    private func composer(draft: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            stopNotice

            replyingRow

            if let failure = model.sendFailure {
                Text(failureKey(failure))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !model.isWithinInboundLimit(draft.wrappedValue) {
                Text("conversation.composer.limit")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(
                        AccessibilityIdentifier.conversationComposerLimit.identifier
                    )
                    .accessibilityLabel(
                        AccessibilityIdentifier.conversationComposerLimit.localizedLabel
                    )
            }

            draftImagesRow

            if let failure = model.attachmentFailure {
                Text(attachmentFailureKey(failure))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(
                        AccessibilityIdentifier.conversationAttachmentNotice.identifier
                    )
            }

            if let failure = model.speechAudio.failure {
                Text(String(localized: failure.message))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if model.speechAudio.state == .recording {
                Label("conversation.speech.recording", systemImage: "waveform")
                    .font(.caption)
            }

            if model.room == nil { stopButton }
            if let room = model.room,
               let mention = RoomMention(draft.wrappedValue, agents: room.agents ?? []),
               !mention.matches.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(mention.matches, id: \.self) { agent in
                            Button("@" + agent) { draft.wrappedValue = mention.replacing(with: agent) }
                                .buttonStyle(.bordered)
                        }
                    }
                }
            }
            composerControls(draft: draft)

            if model.attachmentsUnsupported {
                // Said plainly rather than implied by a button that went away: this server has
                // images switched off, and someone looking for the picker should find out why
                // instead of concluding the app is broken.
                Text("conversation.media.unsupported")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(
                        AccessibilityIdentifier.conversationMediaUnsupported.identifier
                    )
                    .accessibilityLabel(
                        AccessibilityIdentifier.conversationMediaUnsupported.localizedLabel
                    )
            }
        }
        .padding()
        .background(.thinMaterial)
    }

    /// Stop, while a turn of this thread is running. One tap: stopping costs the answer that was
    /// on its way and nothing else, and the moment it is wanted is the moment a second tap is
    /// one too many. It sits beside Send, where the thumb already is, and Send stays: a message
    /// written while the agent works joins the turn or waits behind it.
    @ViewBuilder
    private var stopButton: some View {
        if model.canStop || model.isStopping {
            Button(role: .destructive) {
                Task { await model.stop() }
            } label: {
                Label {
                    Text(model.isStopping ? "conversation.stop.stopping" : "conversation.stop")
                } icon: {
                    Image(systemName: "stop.circle")
                }
                .labelStyle(.iconOnly)
                .imageScale(.large)
            }
            .buttonStyle(.bordered)
            .disabled(model.isStopping)
            .accessibilityIdentifier(AccessibilityIdentifier.conversationStop.identifier)
            .accessibilityLabel(AccessibilityIdentifier.conversationStop.localizedLabel)
        }
    }

    /// What the message being written answers, with a way to take that back.
    @ViewBuilder
    private var replyingRow: some View {
        if let replyingTo = model.replyingTo {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "arrowshape.turn.up.left")
                    .imageScale(.small)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                QuotedMessageView(quoted: replyingTo, agentName: model.agent.displayName, roomPrincipal: roomPrincipal)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    model.cancelReply()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .imageScale(.large)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(AccessibilityIdentifier.conversationReplyCancel.identifier)
                .accessibilityLabel(AccessibilityIdentifier.conversationReplyCancel.localizedLabel)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityIdentifier.conversationReplyingTo.identifier)
        }
    }

    @ViewBuilder
    private var stopNotice: some View {
        if let failure = model.stopFailure {
            Text(stopFailureKey(failure))
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(AccessibilityIdentifier.conversationStopNotice.identifier)
        }
    }

    /// The images picked for this message, each with a way to take it back out.
    @ViewBuilder
    private var draftImagesRow: some View {
        if !model.draftImages.isEmpty || model.isPreparingAttachments {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.draftImages) { image in
                        draftImage(image)
                    }
                    if model.isPreparingAttachments || model.isUploading {
                        ProgressView()
                    }
                }
            }
        }
    }

    private func draftImage(_ image: ConversationModel.OutgoingImage) -> some View {
        ZStack(alignment: .topTrailing) {
            if image.isFile {
                // A file is named, never drawn.
                VStack(spacing: 4) {
                    Image(systemName: UTType(filenameExtension: (image.fileName as NSString).pathExtension)?
                        .conforms(to: .movie) == true ? "video" : "doc")
                    Text(verbatim: image.fileName)
                        .font(.caption2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .foregroundStyle(.secondary)
                .padding(6)
                .frame(width: draftImageSide * 1.6, height: draftImageSide)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier(AccessibilityIdentifier.conversationAttachment.identifier)
                .accessibilityLabel(
                    AccessibilityIdentifier.conversationAttachment.localizedLabel + ". " + image.fileName
                )
            } else if let picture = UIImage(data: image.jpeg) {
                Image(uiImage: picture)
                    .resizable()
                    .scaledToFill()
                    .frame(width: draftImageSide, height: draftImageSide)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityIdentifier(
                        AccessibilityIdentifier.conversationAttachment.identifier
                    )
                    .accessibilityLabel(
                        AccessibilityIdentifier.conversationAttachment.localizedLabel
                    )
            }

            Button {
                model.removeImage(id: image.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
            }
            .disabled(model.isUploading)
            .accessibilityIdentifier(
                AccessibilityIdentifier.conversationAttachmentRemove.identifier
            )
            .accessibilityLabel(
                AccessibilityIdentifier.conversationAttachmentRemove.localizedLabel
            )
        }
    }

    private func composerControls(draft: Binding<String>) -> some View {
        let heightThreshold = tallDraftHeight
        return HStack(alignment: .bottom, spacing: 6) {
            imagePicker
            VStack(alignment: .trailing, spacing: 2) {
                if draftIsTall || draft.wrappedValue.contains(where: \.isNewline) {
                    Button {
                        composerFocused = false
                        showsExpandedDraft = true
                    } label: {
                        Label("conversation.composer.expand", systemImage: "arrow.up.left.and.arrow.down.right")
                            .labelStyle(.iconOnly)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
                composerField(draft: draft)
                    .onGeometryChange(for: Bool.self) { geometry in
                        geometry.size.height >= heightThreshold
                    } action: { isTall in
                        draftIsTall = isTall
                    }
            }
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            trailingAction(draft: draft)
        }
        .padding(4)
        .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 20))
        .animation(.easeInOut(duration: 0.15), value: draftIsTall)
        .overlay {
            RoundedRectangle(cornerRadius: 20).strokeBorder(.quaternary)
                .allowsHitTesting(false)
        }
    }

    private func expandedDraft(draft: Binding<String>) -> some View {
        NavigationStack {
            TextEditor(text: draft)
                .padding(.horizontal)
                .accessibilityLabel(AccessibilityIdentifier.conversationComposer.localizedLabel)
                .navigationTitle(Text("conversation.composer.expandedTitle"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("conversation.composer.expandedDone") { showsExpandedDraft = false }
                    }
                }
        }
        .presentationDetents([.large])
    }

    @ViewBuilder
    private func trailingAction(draft: Binding<String>) -> some View {
        let action = ComposerAction.select(text: draft.wrappedValue, hasAttachments: !model.draftImages.isEmpty,
                                            stt: speech.stt, state: model.speechAudio.state)
        if action == .send {
            sendButton(draft: draft)
        } else {
            let title: LocalizedStringKey = action == .mic ? "conversation.speech.dictate"
                : action == .stopRecording ? "conversation.speech.stopDictation" : "conversation.speech.cancelDictation"
            Button {
                let environment = appEnvironment
                let name = model.agent.agentName
                model.speechAudio.toggleDictation { words in
                    environment.appendDictation(words, for: name)
                }
            } label: {
                if action == .cancelDictation {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 36, height: 36)
                } else {
                    Image(systemName: action == .mic ? "mic" : "stop.circle.fill")
                        .foregroundStyle(action == .mic ? Color.accentColor : .red)
                        .frame(width: 36, height: 36)
                }
            }
            .accessibilityLabel(Text(title))
            .buttonStyle(.borderless)
        }
    }

    /// The system's photo picker. It runs outside this app and hands over only what was picked,
    /// so nothing here asks for access to the photo library.
    @ViewBuilder
    private var imagePicker: some View {
        if !model.attachmentsUnsupported {
            // One button, three places a thing to send can come from. Each is the system's own
            // screen and hands over only what was picked, so nothing here asks for access to
            // the photo library or to files.
            Menu {
                Button {
                    showsPhotoLibrary = true
                } label: {
                    Label("conversation.attach.photos", systemImage: "photo.on.rectangle")
                }
                .accessibilityIdentifier(AccessibilityIdentifier.conversationAttachPhotos.identifier)

                if CameraPicker.isAvailable {
                    Button {
                        showsCamera = true
                    } label: {
                        Label("conversation.attach.camera", systemImage: "camera")
                    }
                    .accessibilityIdentifier(AccessibilityIdentifier.conversationAttachCamera.identifier)
                }

                Button {
                    showsFileImporter = true
                } label: {
                    Label("conversation.attach.file", systemImage: "doc")
                }
                .accessibilityIdentifier(AccessibilityIdentifier.conversationAttachFile.identifier)
            } label: {
                Image(systemName: "paperclip")
                    .imageScale(.large)
                    .frame(minWidth: 36, minHeight: 36)
            }
            .disabled(!model.canAddImage)
            .accessibilityIdentifier(AccessibilityIdentifier.conversationAttach.identifier)
            .accessibilityLabel(AccessibilityIdentifier.conversationAttach.localizedLabel)
            .photosPicker(
                isPresented: $showsPhotoLibrary,
                selection: $pickedItems,
                maxSelectionCount: max(
                    1,
                    ConversationModel.maxImagesPerMessage - model.draftImages.count
                ),
                matching: .any(of: [.images, .videos]),
                preferredItemEncoding: .current
            )
            .fullScreenCover(isPresented: $showsCamera) {
                CameraPicker { photo in
                    showsCamera = false
                    if let photo {
                        model.addImage(photo)
                    }
                }
                .ignoresSafeArea()
            }
            .fileImporter(
                isPresented: $showsFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                addFiles(result)
            }
        }
    }

    /// Takes what the file picker returned. A picture goes the way a picked photo does, so the
    /// agent is shown it; anything else goes as the file it is.
    private func addFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, model.beginAttachmentPreparation() else { return }
        defer { model.finishAttachmentPreparation() }
        for url in urls {
            // A picked file is outside this app's own storage: access is asked for, used for
            // the one read, and given back.
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            guard let data = try? Data(contentsOf: url) else {
                model.addFile(Data(), named: url.lastPathComponent)
                continue
            }
            if GIFFrames.isGIF(data) || (UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
                && UIImage(data: data) != nil) {
                model.addImage(data)
            } else {
                model.addFile(data, named: url.lastPathComponent)
            }
        }
    }

    /// Takes the picker selection in order. Videos are imported from a file, not a Data transfer.
    private func addPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        pickedItems = []
        guard model.beginAttachmentPreparation() else { return }
        pickerTask = Task {
            defer { model.finishAttachmentPreparation() }
            for item in items {
                guard !Task.isCancelled else { return }
                if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                    let video = try? await item.loadTransferable(type: LibraryVideo.self)
                    guard !Task.isCancelled else { return }
                    switch video {
                    case .ready(let data)?: model.addFile(data, named: "video.mp4")
                    case .tooLarge?: model.reportAttachmentTooLarge()
                    case nil: model.addFile(Data(), named: "video.mp4")
                    }
                } else {
                    let data = (try? await item.loadTransferable(type: Data.self)) ?? Data()
                    guard !Task.isCancelled else { return }
                    model.addImage(data)
                }
            }
        }
    }

    private func composerField(draft: Binding<String>) -> some View {
        TextField("conversation.composer.prompt", text: draft, axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...8)
            .focused($composerFocused)
            .accessibilityIdentifier(AccessibilityIdentifier.conversationComposer.identifier)
            .accessibilityLabel(AccessibilityIdentifier.conversationComposer.localizedLabel)
    }

    private func sendButton(draft: Binding<String>) -> some View {
        Button {
            guard canSend(draft.wrappedValue) else { return }
            // Captured before anything else touches the field, and restored only if it was
            // already focused. A burst of messages should not cost a tap on the field between
            // each one — but sending from a dismissed keyboard must not re-open it, which is
            // what an unconditional set would do to someone who had just tapped outside.
            let wasFocused = composerFocused
            let agentName = model.agent.agentName
            scrollRequest += 1
            let outgoing = appEnvironment.takeDraft(for: agentName)
            if wasFocused {
                composerFocused = true
            }
            Task {
                let sent = await model.send(outgoing.text, transcribed: outgoing.transcribed)
                // If nothing was sent, keep the draft unless another was typed meanwhile.
                if sent == nil {
                    appEnvironment.restoreDraft(outgoing, for: agentName)
                }
            }
        } label: {
            Image(systemName: "arrow.up")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(canSend(draft.wrappedValue) ? Color.accentColor : Color.secondary, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!canSend(draft.wrappedValue))
        .accessibilityIdentifier(AccessibilityIdentifier.conversationSend.identifier)
        .accessibilityLabel(AccessibilityIdentifier.conversationSend.localizedLabel)
        .accessibilityHint(Text("conversation.send.hint"))
    }

    /// Words, or at least one image, within the size limit, and no preparation or upload already under way.
    private func canSend(_ text: String) -> Bool {
        let hasWords = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasWords || !model.draftImages.isEmpty else { return false }
        return model.isWithinInboundLimit(text) && !model.isPreparingAttachments && !model.isUploading
    }

    private func stopFailureKey(_ failure: ConversationModel.StopFailure) -> LocalizedStringKey {
        switch failure {
        case .agentUnavailable: return "conversation.send.failure.agentUnavailable"
        case .notSent: return "conversation.stop.failure.notSent"
        }
    }

    private func attachmentFailureKey(
        _ failure: ConversationModel.AttachmentFailure
    ) -> LocalizedStringKey {
        switch failure {
        case .unreadable: return "conversation.attachment.failure.unreadable"
        case .tooMany: return "conversation.attachment.failure.tooMany"
        case .unsupportedServer: return "conversation.attachment.failure.unsupported"
        case .refused: return "conversation.attachment.failure.refused"
        case .notSent: return "conversation.attachment.failure.notSent"
        case .fileTooLarge: return "conversation.attachment.failure.fileTooLarge"
        case .filesUnsupported: return "conversation.attachment.failure.filesUnsupported"
        }
    }

    private func failureKey(_ failure: ConversationModel.SendFailure) -> LocalizedStringKey {
        switch failure {
        case .tooLarge: return "conversation.send.failure.tooLarge"
        case .idempotencyConflict: return "conversation.send.failure.idempotencyConflict"
        case .agentUnavailable: return "conversation.send.failure.agentUnavailable"
        case .replyTargetGone: return "conversation.send.failure.replyTargetGone"
        case .notKnownToHaveHappened: return "conversation.send.failure.notKnown"
        }
    }

    /// Posts an announcement for each terminal that has arrived since the last one.
    ///
    /// `turn.outcome_unknown` must announce: a spinner that quietly stops is unreadable to
    /// VoiceOver, and someone re-running work that already ran is exactly the misread this
    /// state exists to prevent.
    private func announce(upTo newCount: Int) {
        let announcements = model.machine.pendingAnnouncements
        guard newCount > announcedCount else {
            announcedCount = newCount
            return
        }
        for announcement in announcements.suffix(newCount - announcedCount) {
            AccessibilityNotification.Announcement(
                String(localized: announcementResource(for: announcement.kind))
            ).post()
        }
        // A tap in the hand when the turn ends, while the thread is on screen: an answer is felt
        // as well as seen, and a failure feels different from one.
        if scenePhase == .active, let last = announcements.suffix(newCount - announcedCount).last {
            let feedback = UINotificationFeedbackGenerator()
            switch last.kind {
            case .turnFinal: feedback.notificationOccurred(.success)
            case .turnError, .turnOutcomeUnknown: feedback.notificationOccurred(.error)
            default: feedback.notificationOccurred(.warning)
            }
        }
        announcedCount = newCount
    }

    private func announcementResource(for kind: EventKind) -> String.LocalizationValue {
        switch kind {
        case .turnFinal: return "conversation.announcement.final"
        case .turnError: return "conversation.announcement.error"
        case .turnCanceled: return "conversation.announcement.canceled"
        case .turnOutcomeUnknown: return "conversation.announcement.outcomeUnknown"
        default: return "conversation.announcement.final"
        }
    }
}

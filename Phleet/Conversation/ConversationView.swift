import SwiftUI
import UIKit

/// The thread: what has happened, and one place to say something.
///
/// Keyboard behaviour is the platform's, not this app's. Scrolling dismisses through
/// `scrollDismissesKeyboard(.interactively)` rather than a gesture recogniser watching the
/// content offset, so the keyboard tracks the finger and comes back if the drag is reversed —
/// which is the part a hand-rolled version never gets right. A tap outside the composer also
/// dismisses, attached as a *simultaneous* gesture so it cannot swallow the long press and
/// double tap that selecting message text depends on.
///
/// The thread and the composer are views of their own, and this one never reads the draft. A
/// keystroke therefore redraws the composer and leaves the thread alone.
struct ConversationView: View {

    @Environment(\.scenePhase) private var scenePhase

    let model: ConversationModel
    var speech: SessionSpeech = .disabled

    /// Told how far the thread has been shown, while it is on screen, so the list it was opened
    /// from does not announce what was just read as new.
    var onSeen: ((Int) -> Void)?

    /// Opens this agent's own screen. `nil` where the fleet does not list it.
    var agentProfile: AgentRoute?
    var roomPrincipal: String?
    var isRoomOwner = false
    var openThread: (ChatMessageLink) -> Bool = { _ in false }

    @State private var announcedCount = 0
    @State private var showsSearch = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var scrollRequest = 0
    @FocusState private var composerFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ConnectionBanner(state: model.connectionState) {
                Task { await model.resumeManually() }
            }

            if model.messageUnavailable {
                Text("Message unavailable")
                    .font(.caption)
                    .task {
                        try? await Task.sleep(for: .seconds(3))
                        if !Task.isCancelled { model.messageUnavailable = false }
                    }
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
                ConversationTranscriptView(
                    model: model,
                    speech: speech,
                    roomPrincipal: roomPrincipal,
                    isRoomOwner: isRoomOwner,
                    scrollRequest: scrollRequest,
                    composerFocused: $composerFocused
                )
                .environment(model)
                .environment(\.openURL, OpenURLAction { url in
                    guard let link = ChatMessageLink.parse(url, origin: model.origin) else {
                        return ReplyMarkdown.isOpenable(url) ? .systemAction : .discarded
                    }
                    if link.target == model.messageTarget {
                        model.pendingMessageID = link.eventID
                        model.openPendingMessage()
                    } else if !openThread(link) {
                        model.messageUnavailable = true
                    }
                    return .handled
                })
                .onChange(of: model.conversationId, initial: true) { _, _ in
                    model.openPendingMessage()
                }
                ConversationComposerView(
                    model: model,
                    speech: speech,
                    roomPrincipal: roomPrincipal,
                    scrollRequest: $scrollRequest,
                    composerFocused: $composerFocused
                )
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
                        AvatarView(name: model.agent.displayName, locator: AvatarLocator(
                            id: model.agent.id, kind: "agent", version: model.agent.avatarVersion
                        ), size: 22)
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
            if let agentProfile {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(value: agentProfile) {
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
        .onDisappear {
            model.pendingMessageID = nil
            if showsSearch { model.closeSearch() }
            model.speechAudio.cancel()
        }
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

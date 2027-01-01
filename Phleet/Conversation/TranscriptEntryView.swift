import SwiftUI
import UIKit

struct TranscriptEventAnchor: Hashable {
    let eventID: String
}

struct TranscriptEventTarget: ViewModifier {
    let eventID: String?
    let highlighted: String?

    func body(content: Content) -> some View {
        if let eventID {
            content
                .background {
                    if highlighted == eventID {
                        RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.18))
                    }
                }
                .id(TranscriptEventAnchor(eventID: eventID))
        } else {
            content
        }
    }
}

/// Keep folded tools together, but give each interim message its own scroll target.
func activityRuns(_ steps: [ConversationActivityStep]) -> [ArraySlice<ConversationActivityStep>] {
    var runs: [ArraySlice<ConversationActivityStep>] = []
    var start = steps.startIndex
    for index in steps.indices {
        guard case .message = steps[index] else { continue }
        if start < index { runs.append(steps[start..<index]) }
        runs.append(steps[index...index])
        start = index + 1
    }
    if start < steps.endIndex { runs.append(steps[start...]) }
    return runs
}

private struct ToolChipFlow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width == .infinity ? nil : proposal.width)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = arrange(subviews, width: bounds.width, origin: bounds.origin)
    }

    private func arrange(_ subviews: Subviews, width: CGFloat?, origin: CGPoint? = nil) -> CGSize {
        let gap: CGFloat = 6
        let offer = ProposedViewSize(width: width, height: nil)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var size = CGSize.zero
        for chip in subviews {
            let measured = chip.sizeThatFits(offer)
            if let width, x > 0, x + measured.width > width {
                x = 0
                y = size.height + gap
            }
            if let origin {
                chip.place(at: CGPoint(x: origin.x + x, y: origin.y + y), anchor: .topLeading, proposal: offer)
            }
            size.width = max(size.width, x + measured.width)
            size.height = max(size.height, y + measured.height)
            x += measured.width + gap
        }
        return CGSize(width: width ?? size.width, height: size.height)
    }
}

/// One submission and its answer: an accessibility **container** holding addressable parts.
///
/// It was one merged element until #9. `.accessibilityElement(children: .ignore)` collapses the
/// subtree into a single opaque element, and a body that is not its own element cannot be
/// long-pressed — not by a person using VoiceOver, and not by a UI test, which is why #7's
/// `.textSelection(.enabled)` shipped with nothing able to observe that it did nothing. The
/// container is now `.contain`, so each body keeps its own element and its own selection.
///
/// What that costs: VoiceOver reads the entry as speaker-and-text, then state, rather than one
/// sentence. What it buys is the ability to reach a single body — which is the whole point of
/// selection, and the same thing a sighted person gets from a long press.
///
/// Keep message actions in the footer so a long press selects text.
///
/// The `outcome_unknown` panel is a sibling rather than a child: it carries an action.
struct TranscriptEntryView: View {

    let record: SubmissionRecord
    let activity: TurnActivity?
    /// Where this thread's attachments are read from. Without it, rows only show metadata.
    var images: AttachmentImages?
    let sendAgain: () -> Void

    /// The earlier message this one answers, when it answers one.
    var quoted: QuotedMessage?
    var replyQuote: QuotedMessage?
    /// What the agent is called, for naming whose message a reply answers.
    var agentName: String = ""
    var onOpenQuote: ((String) -> Void)?
    /// Starts a reply to one of this row's messages. `nil` where replying is not offered.
    var onReply: ((QuotedMessage) -> Void)?
    var deleteSubmission: ((String) -> Void)?
    var deleteReply: ((String) -> Void)?
    var speech: ConversationSpeech?
    var highlightedEventID: String?
    var quoteScrollEventID: String?
    var isRoom = false
    var roomPrincipal: String?
    var stopRoomTurn: (() -> Void)?
    var stoppingRoomTurn = false
    var reactionRow: ((String) -> MessageReactionsView)?
    var addReaction: ((String) -> AddReactionButton)?
    var senderAvatar: ((ConversationActor?, Bool) -> AvatarView)?

    @State private var activityExpanded: Bool?

    private var sender: MessageSender {
        MessageSender(record.actor, isRoom: isRoom, principalID: roomPrincipal)
    }

    /// The person's own message, and it failed.
    private var failed: Bool {
        if case .failed = record.state { return sender == .me }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content

            if !record.textDeleted, case .outcomeUnknown(let reason) = record.state {
                OutcomeUnknownView(reason: reason, sendAgain: sendAgain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityIdentifier.conversationEntry.identifier)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            if sender != .agent && !record.textDeleted {
                ShareOfWidth(share: sender.widthShare) {
                    VStack(alignment: sender.side, spacing: 6) {
                        // The reader's own message needs no name: its side and its colour say whose it is.
                        if sender == .person, let actor = record.actor {
                            MessageSenderHeader(
                                actor: actor,
                                roomPrincipal: roomPrincipal,
                                avatar: senderAvatar?(actor, false)
                            )
                        }
                        quote
                        humanBody
                        if let id = record.textEventId { reactionRow?(id) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: sender.edge)
                .modifier(TranscriptEventTarget(eventID: record.textEventId, highlighted: highlightedEventID))
            }

            if !record.textDeleted && (!isRoom || record.actor == nil || record.textEventId != nil
                || (!record.state.ownsProgressIndicator && record.reply == nil)) {
                stateRow
            }

            if record.state.ownsProgressIndicator || !record.activitySteps.isEmpty {
                activityCard
                    .onChange(of: quoteScrollEventID, initial: true) { _, target in
                        if let target, record.interim.contains(where: { $0.id == target }) {
                            activityExpanded = true
                        }
                    }
                    .onChange(of: record.state.isTerminal) { _, ended in
                        if ended { activityExpanded = nil }
                    }
                if let stopRoomTurn, record.state.ownsProgressIndicator {
                    Button(role: .destructive, action: stopRoomTurn) {
                        Label("Stop turn", systemImage: "stop.circle")
                    }
                    .font(.caption)
                    .disabled(stoppingRoomTurn)
                }
            }

            if let reply = record.reply {
                replyView(reply)
                    .modifier(TranscriptEventTarget(eventID: reply.id, highlighted: highlightedEventID))
            }
        }
    }

    @ViewBuilder
    private var quote: some View {
        if let quoted {
            QuotedMessageView(
                quoted: quoted, agentName: agentName, roomPrincipal: roomPrincipal, onOpenQuote: onOpenQuote
            )
        }
    }

    /// The person's own words, or a plain statement of why they are not here.
    ///
    /// A reply with no question above it reads as the agent talking to itself, so a missing
    /// message is said rather than left blank — without guessing at it, without claiming it was
    /// deleted, and without offering to send anything. A message sent with no text is a
    /// different fact from one whose text is unavailable, and is said differently.
    @ViewBuilder
    private var humanBody: some View {
        if let forwarded = record.forwarded {
            VStack(alignment: .leading, spacing: 6) {
                if let note = forwarded.note {
                    Text(verbatim: note).textSelection(.enabled)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Label("Forwarded from \(forwarded.fromName)", systemImage: "arrowshape.turn.up.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    attachments
                    if let text = record.text.map(forwarded.body), !text.isEmpty {
                        messageText(text, onOwnBubble: false)
                    }
                }
                .foregroundStyle(Color.primary)
                .tint(Color.accentColor)
                .padding(.vertical, 8)
                .padding(.horizontal, 10)
                .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 10))
            }
            .modifier(MessageBubble(sender: sender, failed: failed))
        } else {
            attachments
            plainBody
        }
    }

    private var attachments: some View {
        ForEach(record.attachments) { attachment in
            SentAttachmentView(attachment: attachment, images: images)
        }
    }

    private func messageText(_ text: String, onOwnBubble: Bool) -> some View {
        selectableBody(
            text,
            speaker: "conversation.speaker.you",
            identifier: .conversationMessageBody,
            copyActionKey: "conversation.copy.message"
        )
        .modifier(LinkPreviewMessage(text: text, onOwnBubble: onOwnBubble))
    }

    @ViewBuilder
    private var plainBody: some View {
        if let text = record.text, !text.isEmpty {
            messageText(text, onOwnBubble: sender == .me && !failed)
                .modifier(MessageBubble(sender: sender, failed: failed))
        } else if record.text == nil {
            statedBody(
                "conversation.message.unavailable",
                identifier: .conversationMessageUnavailable
            )
        } else if record.attachments.isEmpty {
            statedBody("conversation.message.empty", identifier: .conversationMessageEmpty)
        }
    }

    /// This app's own copy in the body's place: not selectable and not copyable, because it is
    /// not something anyone wrote.
    private func statedBody(
        _ key: String.LocalizationValue,
        identifier: AccessibilityIdentifier
    ) -> some View {
        let said = String(localized: key)
        return Text(verbatim: said)
            .font(.body.italic())
            .accessibilityIdentifier(identifier.identifier)
            .accessibilityLabel(String(localized: "conversation.speaker.you") + ". " + said)
            .modifier(MessageBubble(sender: sender, failed: failed))
    }

    /// The row under the person's message, or under an agent's turn that has no message to show.
    private var stateRow: some View {
        VStack(alignment: sender.side, spacing: 4) {
            if sender == .person, let eventId = record.textEventId {
                IncomingMessageFooter(
                    at: record.sentAt, eventID: eventId, text: record.text ?? "",
                    attachmentCount: record.attachments.count,
                    onReply: replyToMessage,
                    addReaction: addReaction?(eventId),
                    onDelete: deleteSubmission
                )
            } else {
                MessageFooterRow(side: sender.side) {
                    stateLine
                    if let replyToMessage { ReplyButton(action: replyToMessage) }
                    if let eventId = record.textEventId { addReaction?(eventId) }
                    if record.textEventId != nil || record.text?.isEmpty == false {
                        MessageActions(eventID: record.textEventId, text: record.text ?? "",
                                       attachmentCount: record.attachments.count, onDelete: deleteSubmission)
                    }
                }
            }

            if record.isAnsweredTogether {
                Text("conversation.state.answeredTogether")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    // `stateLine` says it.
                    .accessibilityHidden(sender != .person)
            }
        }
        .frame(maxWidth: .infinity, alignment: sender.edge)
    }

    /// State, time and the answered-together marker as one spoken element: none is worth stopping
    /// on separately, and all are chrome rather than content. The buttons beside it stay their own
    /// elements: merged into this one, neither could be reached.
    private var stateLine: some View {
        HStack(spacing: 6) {
            if !isRoom || record.textEventId == nil || failed {
                Image(systemName: stateSymbol)
                    .imageScale(.small)
                Text(stateKey)
                    .font(.caption)
            }
            if let sentAt = record.sentAt {
                Text(sentAt, style: .time)
                    .font(.caption)
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(stateSpokenLabel)
    }

    private var replyToMessage: (() -> Void)? {
        guard let onReply, let eventId = record.textEventId else { return nil }
        return {
            onReply(QuotedMessage(
                eventId: eventId,
                author: .you,
                text: QuotedMessage.excerpt(record.text ?? ""),
                actor: record.actor
            ))
        }
    }

    /// A selectable message body.
    ///
    /// The identifier is what makes a long press reachable — to a UI test, and to anyone
    /// navigating by element. The copy action is the VoiceOver equivalent of Select All followed
    /// by Copy, which is the path a long press opens for everyone else.
    private func selectableBody(
        _ text: String,
        speaker: String.LocalizationValue,
        identifier: AccessibilityIdentifier,
        copyActionKey: LocalizedStringKey
    ) -> some View {
        Text(ChatMessageLink.linking(text))
            .font(.body)
            .textSelection(.enabled)
            .accessibilityIdentifier(identifier.identifier)
            .accessibilityLabel((record.actor?.senderLabel(for: roomPrincipal) ?? String(localized: speaker)) + ". " + text)
            .accessibilityAction(named: Text(copyActionKey)) { putOnPasteboard(text) }
    }

    private func replyView(_ reply: AgentReply) -> some View {
        AgentReplyView(
            reply: reply,
            quoted: replyQuote,
            onOpenQuote: onOpenQuote,
            agentName: agentName,
            roomPrincipal: roomPrincipal,
            images: images,
            speech: speech,
            avatar: senderAvatar?(reply.actor, true),
            reactions: reactionRow?(reply.id),
            addReaction: addReaction?(reply.id),
            onReply: onReply,
            onDelete: deleteReply
        )
    }

    private var activityCard: some View {
        ActivityDisclosure(expanded: Binding(
            get: { record.activityIsExpanded(manual: activityExpanded, target: quoteScrollEventID ?? highlightedEventID) },
            set: { activityExpanded = $0 }
        )) {
            HStack(spacing: 6) {
                if isRoom, let actor = record.actor {
                    Text(verbatim: actor.senderLabel(for: roomPrincipal)).fontWeight(.semibold)
                }
                if record.state.ownsProgressIndicator {
                    Image(systemName: "hourglass").accessibilityHidden(true)
                    Text(activity?.activity == .tool ? "conversation.progress.tool" : "conversation.progress.working")
                }
                if record.activityStepCount == 1 {
                    Text("activity.oneStep")
                } else if record.activityStepCount > 1 {
                    Text("activity.steps \(record.activityStepCount)")
                }
                if let start = record.activityStartedAt {
                    if record.state.ownsProgressIndicator {
                        Text(start, style: .timer).monospacedDigit().accessibilityHidden(true)
                    } else if let end = record.activityEndedAt, end >= start {
                        Text(verbatim: ActivityElapsed.text(from: start, to: end))
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier(record.state.ownsProgressIndicator
                ? AccessibilityIdentifier.conversationProgress.identifier
                : AccessibilityIdentifier.conversationTrail.identifier)
        } detail: {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(activityRuns(record.activitySteps), id: \.startIndex) { run in
                    if case .message(let said) = run.first {
                        interimView(said)
                            .modifier(TranscriptEventTarget(eventID: said.id, highlighted: highlightedEventID))
                    } else {
                        ToolChipFlow {
                            ForEach(run) { step in
                                if case .tool(_, let name, let count) = step {
                                    Label(count == 1 ? name : "\(name) ×\(count)", systemImage: "wrench")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(.quaternary, in: Capsule())
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Something the agent wrote mid-turn, before going on to a tool. Set apart from an answer by
    /// a rule down its leading edge and a quieter colour: it is part of the thread, not the reply.
    private func interimView(_ said: InterimMessage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            MarkdownBlocksView(
                text: said.text,
                identifier: .conversationInterim,
                spokenPrefix: String(localized: "conversation.speaker.agent"),
                copyActionKey: "conversation.copy.reply"
            )
            .foregroundStyle(.secondary)
            .modifier(LinkPreviewMessage(text: said.text))
            if said.truncated {
                Text("conversation.interim.truncated")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            reactionRow?(said.id)
            IncomingMessageFooter(
                at: said.at, eventID: said.id, text: said.text, onReply: replyAction(to: said),
                addReaction: addReaction?(said.id), onDelete: deleteReply
            )
        }
        .padding(.leading, 10)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(.quaternary)
                .frame(width: 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func replyAction(to said: InterimMessage) -> (() -> Void)? {
        guard let onReply, !said.text.isEmpty else { return nil }
        return {
            onReply(QuotedMessage(
                eventId: said.id,
                author: .agent,
                text: QuotedMessage.excerpt(said.text),
                actor: record.actor
            ))
        }
    }

    // MARK: - Pasteboard

    private func putOnPasteboard(_ text: String) {
        UIPasteboard.general.string = text
    }

    // MARK: - Copy

    private var stateKey: LocalizedStringKey {
        switch record.state {
        case .sending: return "conversation.state.sending"
        case .waiting: return "conversation.state.waiting"
        case .working: return "conversation.state.working"
        case .attached: return "conversation.state.attached"
        case .notRun: return "conversation.state.notRun"
        case .completed: return "conversation.state.completed"
        case .failed: return "conversation.state.failed"
        case .canceled(let payload):
            return payload.reason.wasInitiatedHere
                ? "conversation.state.canceled"
                : "conversation.state.canceledElsewhere"
        case .outcomeUnknown: return "conversation.state.outcomeUnknown"
        }
    }

    /// Success, failure and `outcome_unknown` are distinguishable without hue: the three-way
    /// distinction is the safety-critical one.
    private var stateSymbol: String {
        switch record.state {
        case .sending: return "arrow.up.circle"
        case .waiting: return "clock"
        case .working: return "ellipsis.circle"
        case .attached: return "arrow.turn.up.right"
        case .notRun: return "tray.slash"
        case .completed: return "checkmark.circle"
        case .failed: return "exclamationmark.triangle"
        case .canceled: return "xmark.circle"
        case .outcomeUnknown: return "questionmark.circle"
        }
    }

    /// The chrome element's spoken text. The bodies carry their own speaker and content now, so
    /// this is state and the answered-together marker and nothing else.
    private var stateSpokenLabel: String {
        var parts = [String(localized: stateLabelResource)]

        if record.isAnsweredTogether {
            parts.append(String(localized: "conversation.state.answeredTogether"))
        }
        return parts.joined(separator: ". ")
    }

    private var stateLabelResource: String.LocalizationValue {
        switch record.state {
        case .sending: return "conversation.state.sending"
        case .waiting: return "conversation.state.waiting"
        case .working: return "conversation.state.working"
        case .attached: return "conversation.state.attached"
        case .notRun: return "conversation.state.notRun"
        case .completed: return "conversation.state.completed"
        case .failed: return "conversation.state.failed"
        case .canceled(let payload):
            return payload.reason.wasInitiatedHere
                ? "conversation.state.canceled"
                : "conversation.state.canceledElsewhere"
        case .outcomeUnknown: return "conversation.state.outcomeUnknown"
        }
    }
}

/// What a message answers, above it: who wrote the earlier message and how it starts.
///
/// A message that is no longer among those this phone holds is still said to be a reply, with
/// nothing quoted: the thread keeps messages for a while, not for ever.
struct QuotedMessageView: View {

    let quoted: QuotedMessage
    var agentName: String = ""
    var roomPrincipal: String?
    var onOpenQuote: ((String) -> Void)?

    var body: some View {
        if quoted.isDeleted {
            Text("Deleted message").font(.caption.italic()).foregroundStyle(.secondary)
        } else if let onOpenQuote, !quoted.text.isEmpty {
            Button { onOpenQuote(quoted.eventId) } label: { card }
                .buttonStyle(.plain)
        } else {
            card
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: author)
                .font(.caption2.weight(.semibold))
            if quoted.text.isEmpty {
                Text("conversation.quote.gone")
                    .font(.caption.italic())
            } else {
                Text(verbatim: quoted.text)
                    .font(.caption)
                    .lineLimit(2)
            }
        }
        .foregroundStyle(.secondary)
        .padding(.vertical, 6)
        .padding(.leading, 11)
        .padding(.trailing, 10)
        .background(Color(uiColor: .secondarySystemBackground))
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(.tertiary)
                .frame(width: 3)
        }
        .clipShape(UnevenRoundedRectangle(
            topLeadingRadius: 4, bottomLeadingRadius: 4, bottomTrailingRadius: 8, topTrailingRadius: 8
        ))
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier(AccessibilityIdentifier.conversationQuote.identifier)
        .accessibilityLabel(
            AccessibilityIdentifier.conversationQuote.localizedLabel + ". " + author
                + (quoted.text.isEmpty ? "" : ". " + quoted.text)
        )
    }

    private var author: String {
        if let actor = quoted.actor { return actor.senderLabel(for: roomPrincipal) }
        switch quoted.author {
        case .you: return String(localized: "conversation.speaker.you")
        case .agent: return agentName.isEmpty ? String(localized: "conversation.speaker.agent") : agentName
        }
    }
}


/// A completed reply can be read aloud; interim output never goes to synthesis.
struct SpeechPlaybackButton: View {
    let reply: AgentReply
    let speech: ConversationSpeech?

    var isActive: Bool { speech?.isListening(to: reply.id) == true }

    var body: some View {
        if let speech, reply.completion == .completed, !reply.text.isEmpty {
            let playing = speech.isListening(to: reply.id)
            let title: LocalizedStringKey = playing ? "conversation.speech.stopPlayback" : "conversation.speech.listen"
            Button {
                speech.togglePlayback(id: reply.id, text: reply.text)
            } label: {
                Label(title, systemImage: playing ? "stop.circle" : "speaker.wave.2")
                    .font(.caption)
                    .foregroundStyle(playing ? Color.accentColor : Color.secondary)
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
